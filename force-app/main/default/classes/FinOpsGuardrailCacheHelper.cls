/**
 * @description Internal cache and counter-state helper for FinOpsGuardrailService.
 *              Delegates namespace partition resolution and partition writes to
 *              FinOpsCachePartitionResolver and reports truthful counter origins
 *              (DURABLE_COUNTER_LOCKED, PLATFORM_CACHE_HINT, CUSTOM_SETTING_FALLBACK,
 *              or CACHE_UNAVAILABLE).
 */
public with sharing class FinOpsGuardrailCacheHelper {

    public static final String SOURCE_DURABLE_LOCKED = 'DURABLE_COUNTER_LOCKED';
    public static final String SOURCE_DURABLE_WRITE_FAILED = 'DURABLE_WRITE_FAILED';
    public static final String SOURCE_CACHE_HINT = 'PLATFORM_CACHE_HINT';
    public static final String SOURCE_CUSTOM_SETTING = 'CUSTOM_SETTING_FALLBACK';
    public static final String SOURCE_CACHE_UNAVAILABLE = 'CACHE_UNAVAILABLE';

    @TestVisible
    private static String testNamespaceOverride {
        get { return FinOpsCachePartitionResolver.testNamespaceOverride; }
        set { FinOpsCachePartitionResolver.testNamespaceOverride = value; }
    }
    @TestVisible
    private static Boolean testSimulateCacheReadFailure = false;
    @TestVisible
    private static Boolean testSimulateCacheWriteFailure = false;

    /**
     * @description Runtime test hooks passed from FinOpsGuardrailService without duplicating static state.
     */
    public class CacheRuntime {
        public Boolean forceFallback = false;
        public Map<String, FinOpsGuardrailService.CounterState> testCache;
        public String environmentType = 'PRODUCTION';
    }

    /**
     * @description Parameter object encapsulating counter read inputs.
     */
    public class CounterReadInput {
        public String botApiName;
        public String dayBucket;
        public String hourBucket;
        public Cache.OrgPartition partition;
        public FinOps_Circuit_State__c orgFallbackState;
        public CacheRuntime runtime;
    }

    /**
     * @description Parameter object encapsulating counter write inputs.
     */
    public class CounterWriteInput {
        public String botApiName;
        public FinOpsGuardrailService.CounterState state;
        public Cache.OrgPartition partition;
        public CacheRuntime runtime;
    }

    private class CacheLookupOutcome {
        public FinOpsGuardrailService.CounterState state;
        public Boolean readFailed = false;
        public Boolean cacheReachable = false;
    }

    /**
     * @description Resolves the namespace-qualified Platform Cache partition name dynamically.
     * @return Namespace-qualified partition name.
     */
    public static String resolvePartitionName() {
        return FinOpsCachePartitionResolver.resolvePartitionName();
    }

    /**
     * @description Generates a Platform Cache compliant alphanumeric SHA-256 key for a bot name.
     * @param botApiName Target Bot API Name.
     * @return Alphanumeric cache key prefixed with 'fgd'.
     */
    public static String buildAlphanumericCacheKey(String botApiName) {
        return FinOpsCachePartitionResolver.buildAlphanumericCacheKey(botApiName);
    }

    /**
     * @description Checks whether a Hierarchy Custom Setting record strictly matches the target bot.
     * @param orgState   Org default FinOps_Circuit_State__c record.
     * @param botApiName Target Bot API Name.
     * @return True only when orgState explicitly identifies this bot.
     */
    public static Boolean hasBotScopedFallback(FinOps_Circuit_State__c orgState, String botApiName) {
        return FinOpsCachePartitionResolver.hasBotScopedFallback(orgState, botApiName);
    }

    /**
     * @description Resolves the namespace-safe FinOpsGuard Platform Cache OrgPartition cleanly.
     * @param runtime Active CacheRuntime context.
     * @return Cache.OrgPartition handle, or null when unavailable.
     */
    public static Cache.OrgPartition resolveCachePartition(CacheRuntime runtime) {
        return FinOpsCachePartitionResolver.resolvePartition(runtime);
    }

    /**
     * @description Inspects current live counter state for a bot without mutating counters.
     * @param botApiName Target Bot API Name.
     * @param runtime    Active CacheRuntime context.
     * @return CacheReadResult containing current CounterState and truthful origin label.
     */
    public static FinOpsGuardrailService.CacheReadResult inspectCounter(String botApiName, CacheRuntime runtime) {
        Datetime nowUtc = Datetime.now();
        String dayBucket = nowUtc.formatGmt('yyyyMMdd');
        String hourBucket = nowUtc.formatGmt('yyyyMMddHH');
        String envType = (runtime == null || String.isBlank(runtime.environmentType))
            ? 'PRODUCTION'
            : runtime.environmentType;

        FinOps_Budget_Counter__c durableRec = FinOpsBudgetCounterHelper.inspectDurableCounter(botApiName, envType);
        if (durableRec != null) {
            FinOpsGuardrailService.CacheReadResult durableOut = new FinOpsGuardrailService.CacheReadResult();
            durableOut.state = FinOpsBudgetCounterHelper.toCounterState(durableRec, dayBucket, hourBucket);
            durableOut.source = SOURCE_DURABLE_LOCKED;
            return durableOut;
        }

        CounterReadInput input = new CounterReadInput();
        input.botApiName = botApiName;
        input.dayBucket = dayBucket;
        input.hourBucket = hourBucket;
        input.partition = resolveCachePartition(runtime);
        input.orgFallbackState = FinOps_Circuit_State__c.getOrgDefaults();
        input.runtime = runtime;
        return readCounterState(input);
    }

    /**
     * @description Reads rolling hourly/daily counters from Platform Cache or bot-scoped Custom Setting fallback.
     * @param input CounterReadInput parameter object.
     * @return CacheReadResult populated with rolled CounterState and truthful source label.
     */
    public static FinOpsGuardrailService.CacheReadResult readCounterState(CounterReadInput input) {
        FinOpsGuardrailService.CacheReadResult output = new FinOpsGuardrailService.CacheReadResult();
        CacheLookupOutcome lookup = tryLoadCachedCounter(buildAlphanumericCacheKey(input.botApiName), input);

        if (lookup.state != null && !lookup.readFailed) {
            output.state = lookup.state;
            output.source = SOURCE_CACHE_HINT;
        } else {
            resolveFallbackOutcome(input, lookup, output);
        }

        FinOpsCachePartitionResolver.rollBucketsIfExpired(output.state, input.dayBucket, input.hourBucket);
        return output;
    }

    /**
     * @description Writes updated rolling counter state to test memory cache and Org Platform Cache.
     * @param input CounterWriteInput parameter object.
     * @return True when cache write succeeded; false when unavailable or put threw an exception.
     */
    public static Boolean writeCounterState(CounterWriteInput input) {
        Boolean skipWrite = (input == null
            || input.state == null
            || (Test.isRunningTest() && testSimulateCacheWriteFailure == true));
        if (skipWrite) {
            return false;
        }
        String cacheKey = buildAlphanumericCacheKey(input.botApiName);
        Boolean testCacheActive = isTestCacheActive(input.runtime);
        if (testCacheActive) {
            input.runtime.testCache.put(cacheKey, input.state);
        }
        return FinOpsCachePartitionResolver.putCounterToPartition(input.partition, cacheKey, input.state)
            || testCacheActive;
    }

    private static void resolveFallbackOutcome(
        CounterReadInput input,
        CacheLookupOutcome lookup,
        FinOpsGuardrailService.CacheReadResult output
    ) {
        if (hasBotScopedFallback(input.orgFallbackState, input.botApiName)) {
            output.state = FinOpsCachePartitionResolver.buildBotScopedFallbackCounter(
                input.orgFallbackState,
                input.dayBucket,
                input.hourBucket
            );
            output.source = SOURCE_CUSTOM_SETTING;
            return;
        }
        output.state = new FinOpsGuardrailService.CounterState(input.dayBucket, input.hourBucket);
        output.source = (lookup.cacheReachable && !lookup.readFailed)
            ? SOURCE_CACHE_HINT
            : SOURCE_CACHE_UNAVAILABLE;
    }

    private static Boolean isTestCacheActive(CacheRuntime runtime) {
        return Test.isRunningTest() && runtime != null && runtime.forceFallback != true && runtime.testCache != null;
    }

    private static CacheLookupOutcome tryLoadCachedCounter(String cacheKey, CounterReadInput input) {
        CacheLookupOutcome outcome = new CacheLookupOutcome();
        if (Test.isRunningTest() && testSimulateCacheReadFailure == true) {
            outcome.readFailed = true;
            return outcome;
        }
        if (isTestCacheActive(input.runtime)) {
            outcome.cacheReachable = true;
            outcome.state = input.runtime.testCache.get(cacheKey);
            return outcome;
        }
        readFromPartition(cacheKey, input.partition, outcome);
        return outcome;
    }

    private static void readFromPartition(
        String cacheKey,
        Cache.OrgPartition partition,
        CacheLookupOutcome outcome
    ) {
        if (partition == null) {
            return;
        }
        try {
            Object raw = partition.get(cacheKey);
            outcome.cacheReachable = true;
            if (raw instanceof String && String.isNotBlank((String) raw)) {
                outcome.state = (FinOpsGuardrailService.CounterState) JSON.deserialize(
                    (String) raw,
                    FinOpsGuardrailService.CounterState.class
                );
            }
        } catch (Exception ex) {
            outcome.readFailed = true;
            outcome.cacheReachable = false;
        }
    }
}

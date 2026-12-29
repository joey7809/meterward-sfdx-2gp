/**
 * @description Internal cache and counter-state helper for FinOpsGuardrailService.
 *              Handles Provider Free Platform Cache (local.FinOpsGuard), Hierarchy Custom Setting
 *              fallback hydration, UTC bucket rollovers, and deterministic SHA-256 cache keys.
 */
public with sharing class FinOpsGuardrailCacheHelper {

    /**
     * @description Runtime test hooks passed from FinOpsGuardrailService without duplicating static state.
     */
    public class CacheRuntime {
        public Boolean forceFallback = false;
        public Map<String, FinOpsGuardrailService.CounterState> testCache;
    }

    /**
     * @description Parameter object encapsulating counter read inputs (avoids ExcessiveParameterList).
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

    /**
     * @description Inspects current live counter state for a bot without mutating counters.
     * @param botApiName Target Bot API Name.
     * @param runtime    Active CacheRuntime context.
     * @return CacheReadResult containing current CounterState and origin label.
     */
    public static FinOpsGuardrailService.CacheReadResult inspectCounter(String botApiName, CacheRuntime runtime) {
        Datetime nowUtc = Datetime.now();
        CounterReadInput input = new CounterReadInput();
        input.botApiName = botApiName;
        input.dayBucket = nowUtc.formatGmt('yyyyMMdd');
        input.hourBucket = nowUtc.formatGmt('yyyyMMddHH');
        input.partition = resolveCachePartition(runtime);
        input.orgFallbackState = FinOps_Circuit_State__c.getOrgDefaults();
        input.runtime = runtime;
        return readCounterState(input);
    }

    /**
     * @description Resolves the local.FinOpsGuard Platform Cache OrgPartition safely.
     * @param runtime Active CacheRuntime context.
     * @return Cache.OrgPartition handle, or null when fallback mode is active or partition is unavailable.
     */
    public static Cache.OrgPartition resolveCachePartition(CacheRuntime runtime) {
        Boolean skipCache = (Test.isRunningTest() && runtime != null && runtime.forceFallback == true);
        if (skipCache) {
            return null;
        }
        try {
            return Cache.Org.getPartition(FinOpsGuardrailService.CACHE_PARTITION_NAME);
        } catch (Exception ex) {
            return null;
        }
    }

    /**
     * @description Generates a Platform Cache compliant alphanumeric SHA-256 key for a bot name.
     * @param botApiName Target Bot API Name.
     * @return Alphanumeric cache key prefixed with 'fgd'.
     */
    public static String buildAlphanumericCacheKey(String botApiName) {
        Blob digest = Crypto.generateDigest('SHA-256', Blob.valueOf('fgd|' + String.valueOf(botApiName).toLowerCase()));
        return 'fgd' + EncodingUtil.convertToHex(digest).substring(0, 32);
    }

    /**
     * @description Reads rolling hourly/daily counters from Platform Cache or Custom Setting fallback.
     * @param input CounterReadInput parameter object.
     * @return CacheReadResult populated with rolled CounterState and source label.
     */
    public static FinOpsGuardrailService.CacheReadResult readCounterState(CounterReadInput input) {
        FinOpsGuardrailService.CacheReadResult output = new FinOpsGuardrailService.CacheReadResult();
        String cacheKey = buildAlphanumericCacheKey(input.botApiName);
        FinOpsGuardrailService.CounterState loaded = tryLoadCachedCounter(cacheKey, input);

        if (loaded != null) {
            output.source = 'PLATFORM_CACHE';
        } else {
            loaded = buildFallbackCounter(input);
            output.source = (input.partition == null) ? 'CUSTOM_SETTING_FALLBACK' : 'PLATFORM_CACHE';
        }

        rollBucketsIfExpired(loaded, input);
        output.state = loaded;
        return output;
    }

    /**
     * @description Writes updated rolling counter state to test memory cache and Org Platform Cache.
     * @param input CounterWriteInput parameter object.
     */
    public static void writeCounterState(CounterWriteInput input) {
        Boolean missingState = (input == null || input.state == null);
        if (missingState) {
            return;
        }
        String cacheKey = buildAlphanumericCacheKey(input.botApiName);
        if (isTestCacheActive(input.runtime)) {
            input.runtime.testCache.put(cacheKey, input.state);
        }
        writeToOrgPartition(input.partition, cacheKey, input.state);
    }

    private static Boolean isTestCacheActive(CacheRuntime runtime) {
        return Test.isRunningTest() && runtime != null && runtime.forceFallback != true && runtime.testCache != null;
    }

    private static FinOpsGuardrailService.CounterState tryLoadCachedCounter(
        String cacheKey,
        CounterReadInput input
    ) {
        Boolean hasCachedEntry = (isTestCacheActive(input.runtime) && input.runtime.testCache.containsKey(cacheKey));
        if (hasCachedEntry) {
            return input.runtime.testCache.get(cacheKey);
        }
        if (input.partition == null) {
            return null;
        }
        try {
            Object raw = input.partition.get(cacheKey);
            Boolean validJson = (raw instanceof String && String.isNotBlank((String) raw));
            if (validJson) {
                return (FinOpsGuardrailService.CounterState) JSON.deserialize(
                    (String) raw,
                    FinOpsGuardrailService.CounterState.class
                );
            }
            return null;
        } catch (Exception ex) {
            return null;
        }
    }

    private static FinOpsGuardrailService.CounterState buildFallbackCounter(CounterReadInput input) {
        FinOpsGuardrailService.CounterState fallback =
            new FinOpsGuardrailService.CounterState(input.dayBucket, input.hourBucket);
        FinOps_Circuit_State__c orgState = input.orgFallbackState;
        if (orgState == null) {
            return fallback;
        }
        Boolean appliesToBot = String.isBlank(orgState.Active_Bot_Api_Name__c)
            || orgState.Active_Bot_Api_Name__c.equalsIgnoreCase(input.botApiName);
        if (!appliesToBot) {
            return fallback;
        }
        fallback.isTripped = (orgState.Is_Tripped__c == true);
        fallback.trippedReason = orgState.Tripped_Reason__c;
        fallback.trippedAt = orgState.Tripped_At__c;
        if (input.partition == null) {
            fallback.hourlyActions = (orgState.Hourly_Counter_Snapshot__c == null)
                ? 0
                : orgState.Hourly_Counter_Snapshot__c.intValue();
            fallback.dailyCredits = (orgState.Daily_Credits_Snapshot__c == null)
                ? 0
                : orgState.Daily_Credits_Snapshot__c;
        }
        return fallback;
    }

    private static void rollBucketsIfExpired(
        FinOpsGuardrailService.CounterState state,
        CounterReadInput input
    ) {
        if (state.utcDayBucket != input.dayBucket) {
            state.utcDayBucket = input.dayBucket;
            state.dailyCredits = 0;
        }
        if (state.utcHourBucket != input.hourBucket) {
            state.utcHourBucket = input.hourBucket;
            state.hourlyActions = 0;
        }
    }

    private static Boolean writeToOrgPartition(
        Cache.OrgPartition partition,
        String cacheKey,
        FinOpsGuardrailService.CounterState state
    ) {
        if (partition == null) {
            return false;
        }
        try {
            partition.put(
                cacheKey,
                JSON.serialize(state),
                FinOpsGuardrailService.CACHE_TTL_SECONDS,
                Cache.Visibility.ALL,
                false
            );
            return true;
        } catch (Exception ex) {
            return false;
        }
    }
}

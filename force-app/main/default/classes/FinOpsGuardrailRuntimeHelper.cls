/**
 * @description Runtime configuration, environment detection, permission checks, and Platform Event
 *              publishing helper extracted from FinOpsGuardrailService to keep every class well
 *              within PMD cyclomatic and cognitive complexity thresholds.
 */
public with sharing class FinOpsGuardrailRuntimeHelper {

    private static Boolean cachedIsSandbox;

    /**
     * @description Test-injectable runtime configuration passed from FinOpsGuardrailService without Boolean parameters.
     */
    public class RuntimeConfig {
        public Boolean forceCacheFallback;
        public Map<String, FinOpsGuardrailService.CounterState> testCache;
        public Map<String, FinOps_Budget_Policy__mdt> testPolicies;
        public Map<String, Flex_Credit_Rate_Card__mdt> testRates;
        public Boolean testSandboxOverride;
        public Boolean testEmergencyKillOverride;
    }

    /**
     * @description Builds a CacheRuntime parameter object from the service runtime configuration.
     * @param config Service RuntimeConfig snapshot.
     * @return Configured FinOpsGuardrailCacheHelper.CacheRuntime instance.
     */
    public static FinOpsGuardrailCacheHelper.CacheRuntime buildCacheRuntime(RuntimeConfig config) {
        FinOpsGuardrailCacheHelper.CacheRuntime runtime = new FinOpsGuardrailCacheHelper.CacheRuntime();
        runtime.forceFallback = (config != null && config.forceCacheFallback == true);
        runtime.testCache = (config == null) ? null : config.testCache;
        return runtime;
    }

    /**
     * @description Initializes a transaction-scoped BulkContext using zero-SOQL metadata and cache handles.
     * @param config     Service RuntimeConfig snapshot.
     * @param runtimeEnv Resolved environment label ('SANDBOX' or 'PRODUCTION').
     * @return Populated FinOpsGuardrailEvaluator.BulkContext ready for evaluateBulk.
     */
    public static FinOpsGuardrailEvaluator.BulkContext buildBulkContext(RuntimeConfig config, String runtimeEnv) {
        FinOpsGuardrailEvaluator.BulkContext ctx = new FinOpsGuardrailEvaluator.BulkContext();
        ctx.cacheRuntime = buildCacheRuntime(config);
        Map<String, FinOps_Budget_Policy__mdt> policyOverride =
            (Test.isRunningTest() && config != null) ? config.testPolicies : null;
        Map<String, Flex_Credit_Rate_Card__mdt> rateOverride =
            (Test.isRunningTest() && config != null) ? config.testRates : null;
        ctx.policiesByBot = FinOpsGuardrailPolicyHelper.loadPoliciesByBot(policyOverride);
        ctx.ratesByType = FinOpsGuardrailPolicyHelper.loadRateCardsByType(rateOverride);
        ctx.orgFallbackState = FinOps_Circuit_State__c.getOrgDefaults();
        ctx.partition = FinOpsGuardrailCacheHelper.resolveCachePartition(ctx.cacheRuntime);
        ctx.nowUtc = Datetime.now();
        ctx.dayBucket = ctx.nowUtc.formatGmt('yyyyMMdd');
        ctx.hourBucket = ctx.nowUtc.formatGmt('yyyyMMddHH');
        ctx.runtimeEnv = runtimeEnv;
        return ctx;
    }

    /**
     * @description Evaluates a single GuardrailRequest with fail-closed null protection.
     * @param request    Single GuardrailRequest payload.
     * @param config     Service RuntimeConfig snapshot.
     * @param runtimeEnv Resolved environment label ('SANDBOX' or 'PRODUCTION').
     * @return GuardrailDecision indicating whether execution is permitted.
     */
    public static FinOpsGuardrailService.GuardrailDecision evaluateSingle(
        FinOpsGuardrailService.GuardrailRequest request,
        RuntimeConfig config,
        String runtimeEnv
    ) {
        if (request == null) {
            FinOpsGuardrailService.GuardrailDecision emptyDecision = new FinOpsGuardrailService.GuardrailDecision();
            emptyDecision.allowed = false;
            emptyDecision.decision = 'BLOCKED';
            emptyDecision.reason = 'Null GuardrailRequest rejected (fail-closed).';
            emptyDecision.fallbackMessage = 'This automated action is temporarily unavailable.';
            return emptyDecision;
        }
        List<FinOpsGuardrailService.GuardrailDecision> results = FinOpsGuardrailEvaluator.evaluateBulk(
            new List<FinOpsGuardrailService.GuardrailRequest>{ request },
            buildBulkContext(config, runtimeEnv)
        );
        return results[0];
    }

    /**
     * @description Resolves sandbox environment flag with test override and cached DomainParser lookup.
     * @param config Service RuntimeConfig snapshot.
     * @return True when running inside a Sandbox org.
     */
    public static Boolean resolveSandboxFlag(RuntimeConfig config) {
        Boolean hasOverride = (Test.isRunningTest() && config != null && config.testSandboxOverride != null);
        if (hasOverride) {
            return config.testSandboxOverride;
        }
        if (cachedIsSandbox == null) {
            cachedIsSandbox = FinOpsGuardrailEvaluator.detectSandboxOrg();
        }
        return cachedIsSandbox;
    }

    /**
     * @description Resolves normalized runtime environment label ('SANDBOX' or 'PRODUCTION').
     * @param config Service RuntimeConfig snapshot.
     * @return 'SANDBOX' when running in a Sandbox org, otherwise 'PRODUCTION'.
     */
    public static String resolveEnvironmentLabel(RuntimeConfig config) {
        return resolveSandboxFlag(config) ? 'SANDBOX' : 'PRODUCTION';
    }

    /**
     * @description Checks whether the running user holds the package emergency kill custom permission.
     * @param config Service RuntimeConfig snapshot honoring test permission overrides.
     * @return True if FinOps_Guard_Emergency_Kill is enabled for the running user.
     */
    public static Boolean hasEmergencyKillPermission(RuntimeConfig config) {
        Boolean hasOverride = (Test.isRunningTest() && config != null && config.testEmergencyKillOverride != null);
        if (hasOverride) {
            return config.testEmergencyKillOverride;
        }
        return FeatureManagement.checkPermission('FinOps_Guard_Emergency_Kill');
    }

    /**
     * @description Publishes MeterWard Platform Events in bulk and counts failed SaveResult entries.
     * @param eventsToPublish List of Platform Event SObjects to publish.
     * @return Count of failed EventBus.publish SaveResult items.
     */
    public static Integer publishEventsSafely(List<SObject> eventsToPublish) {
        Boolean emptyBatch = (eventsToPublish == null || eventsToPublish.isEmpty());
        if (emptyBatch) {
            return 0;
        }
        Integer failures = 0;
        for (Database.SaveResult sr : EventBus.publish(eventsToPublish)) {
            if (!sr.isSuccess()) {
                failures += 1;
            }
        }
        return failures;
    }
}

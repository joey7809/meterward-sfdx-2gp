/**
 * @description Runtime configuration, environment detection, permission checks, and Platform Event
 *              publishing helper extracted from FinOpsGuardrailService to keep every class well
 *              within PMD cyclomatic and cognitive complexity thresholds.
 */
public with sharing class FinOpsGuardrailRuntimeHelper {

    private static Boolean cachedIsSandbox;

    @TestVisible
    public static Integer lastEventPublishFailureCount = 0;
    @TestVisible
    private static Integer testSimulatedPublishFailures = 0;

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
     * @description Initializes a transaction-scoped BulkContext using metadata, cache, and runtime state.
     * @param config     Service RuntimeConfig snapshot.
     * @param runtimeEnv Resolved environment label ('SANDBOX' or 'PRODUCTION').
     * @return Populated FinOpsGuardrailEvaluator.BulkContext ready for evaluateBulk.
     */
    public static FinOpsGuardrailEvaluator.BulkContext buildBulkContext(RuntimeConfig config, String runtimeEnv) {
        FinOpsGuardrailEvaluator.BulkContext ctx = new FinOpsGuardrailEvaluator.BulkContext();
        ctx.cacheRuntime = buildCacheRuntime(config);
        ctx.cacheRuntime.environmentType = runtimeEnv;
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
     * @description Evaluates a single GuardrailRequest with safe Observe-Only default handling for null input.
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
            FinOpsGuardrailService.GuardrailDecision observeBypass = new FinOpsGuardrailService.GuardrailDecision();
            observeBypass.allowed = true;
            observeBypass.decision = 'OBSERVE_ERROR_BYPASS';
            observeBypass.circuitTripped = false;
            observeBypass.environmentType = String.isBlank(runtimeEnv) ? 'PRODUCTION' : runtimeEnv;
            observeBypass.cacheSource = FinOpsGuardrailCacheHelper.SOURCE_CACHE_UNAVAILABLE;
            observeBypass.reason = 'Null GuardrailRequest bypassed safely in Observe-Only mode.';
            return observeBypass;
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
     * @description Publishes MeterWard Platform Events in bulk, records failure counts explicitly,
     *              and never discards failed SaveResult entries.
     * @param eventsToPublish List of Platform Event SObjects to publish.
     * @return Count of failed EventBus.publish SaveResult items.
     */
    public static Integer publishEventsSafely(List<SObject> eventsToPublish) {
        Boolean emptyBatch = (eventsToPublish == null || eventsToPublish.isEmpty());
        if (emptyBatch) {
            lastEventPublishFailureCount = 0;
            return 0;
        }
        Integer failures = 0;
        for (Database.SaveResult sr : EventBus.publish(eventsToPublish)) {
            if (!sr.isSuccess()) {
                failures += 1;
            }
        }
        if (Test.isRunningTest() && testSimulatedPublishFailures > 0) {
            failures += testSimulatedPublishFailures;
        }
        lastEventPublishFailureCount = failures;
        return failures;
    }

    /**
     * @description Records a fail-soft audit entry whenever EventBus.publish reports failures.
     * @param executionLayer Execution_Layer__c picklist token (e.g., LAYER_1_INLINE_CACHE).
     * @param failureCount   Number of failed Platform Event publish results.
     * @param detail         Operational summary describing the affected publish batch.
     */
    public static void logEventPublishFailure(String executionLayer, Integer failureCount, String detail) {
        Boolean skip = (failureCount == null
            || failureCount <= 0
            || !Schema.sObjectType.FinOps_Audit_Log__c.isCreateable());
        if (skip) {
            return;
        }
        FinOps_Audit_Log__c auditRec = new FinOps_Audit_Log__c(
            Bot_Api_Name__c = 'EVENT_BUS_TELEMETRY',
            Event_Type__c = 'TELEMETRY_SYNC',
            Severity__c = 'WARNING',
            Action_Taken__c = ('Platform Event publish recorded ' + failureCount + ' failure(s).').left(255),
            Reason_Detail__c = String.isBlank(detail) ? 'EventBus.publish returned errors.' : detail.left(32000),
            Execution_Layer__c = String.isBlank(executionLayer) ? 'LAYER_1_INLINE_CACHE' : executionLayer,
            Environment_Type__c = FinOpsGuardrailService.isSandboxOrg() ? 'SANDBOX' : 'PRODUCTION',
            Pulse_Count__c = failureCount,
            Latency_Ms__c = 0,
            Actor_User_Id__c = UserInfo.getUserId(),
            Occurred_At__c = Datetime.now()
        );
        SObjectAccessDecision dec = Security.stripInaccessible(
            AccessType.CREATABLE,
            new List<FinOps_Audit_Log__c>{ auditRec }
        );
        Database.insert(dec.getRecords(), false, AccessLevel.USER_MODE);
    }
}

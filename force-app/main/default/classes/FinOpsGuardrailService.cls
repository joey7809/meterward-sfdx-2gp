/**
 * @description Layer 1 Inline FinOps Guardrail Service.
 *              Provides both an Apex SDK entry point (checkBudget / checkBudgetBulk) and a
 *              Flow/Agentforce Subflow Wrapper (@InvocableMethod evaluateGuardrail).
 *
 *              Architecture (100% On-Platform Zero-Egress):
 *              1. Reads FinOps_Budget_Policy__mdt and Flex_Credit_Rate_Card__mdt via getAll().
 *              2. For enforced policies (HARD_STOP, HARD_STOP_AND_KILL, SOFT_THROTTLE), acquires
 *                 atomic FOR UPDATE row locks on durable FinOps_Budget_Counter__c records with
 *                 idempotent Last_Operation_Id__c retry protection.
 *              3. Uses namespace-safe Org Platform Cache (FinOpsGuard) as a read hint and
 *                 bot-scoped FinOps_Circuit_State__c fallback when cache is unavailable.
 *              4. Publishes PublishImmediately Platform Events in bulk outside loops and tracks
 *                 publish failure counts explicitly.
 */
public with sharing class FinOpsGuardrailService {

    public static final String CACHE_PARTITION_NAME = 'local.FinOpsGuard';
    public static final Decimal DEFAULT_CREDITS_PER_ACTION = 20.0;
    public static final Decimal DEFAULT_USD_PER_CREDIT = 0.005;
    public static final Integer CACHE_TTL_SECONDS = 86400;

    @TestVisible
    private static Map<String, FinOps_Budget_Policy__mdt> testPoliciesByBot;
    @TestVisible
    private static Map<String, Flex_Credit_Rate_Card__mdt> testRateCardsByType;
    @TestVisible
    private static Boolean forceCacheFallbackInTest = false;
    @TestVisible
    private static Map<String, CounterState> testInMemoryCache = new Map<String, CounterState>();
    @TestVisible
    private static Boolean testEmergencyKillPermissionOverride;
    @TestVisible
    private static Boolean testSandboxOverride;

    /**
     * @description Input contract for both Apex SDK callers and Flow/Agentforce Subflow Wrappers.
     */
    public class GuardrailRequest {
        @InvocableVariable(label='Bot API Name' description='Target BotDefinition or Agentforce Planner DeveloperName.' required=true)
        public String botApiName;

        @InvocableVariable(label='Bot Version Id' description='Optional 18-char BotVersion Id for Layer 2 auto-kill verification.')
        public String botVersionId;

        @InvocableVariable(label='Action Type' description='Rate card Action Type key (e.g., STANDARD_ACTION, SIMPLE_TOPIC_FLOW, VOICE_TURN).')
        public String actionType;

        @InvocableVariable(label='Action Units' description='Number of action units requested (defaults to 1).')
        public Decimal actionUnits;

        @InvocableVariable(label='Triggers Flow or Apex' description='Set true when action triggers downstream Flow/Apex to apply configured trigger multiplier.')
        public Boolean triggersFlowOrApex;

        @InvocableVariable(label='Correlation Id' description='Optional trace correlation id propagated to audit logs.')
        public String correlationId;

        @InvocableVariable(label='Operation Id' description='Optional idempotency key preventing duplicate counter charges on retry.')
        public String operationId;

        @InvocableVariable(label='Enforce Fail Closed' description='Optional flag: when true, invalid inputs fail closed; defaults to false (Observe-Only safe bypass).')
        public Boolean enforceFailClosed;

        /**
         * @description Initializes a standard single-unit GuardrailRequest in safe Observe-Only default mode.
         */
        public GuardrailRequest() {
            this.actionType = 'STANDARD_ACTION';
            this.actionUnits = 1;
            this.triggersFlowOrApex = false;
            this.enforceFailClosed = false;
        }
    }

    /**
     * @description Output decision returned inline to allow, throttle, monitor, or block execution.
     *              Uses plain instance fields for Flow/Apex @InvocableVariable compile compliance.
     */
    public class GuardrailDecision {
        /** @description True if action may proceed; false if blocked by FinOps circuit breaker. */
        @InvocableVariable(label='Allowed' description='True if action may proceed; false if blocked by FinOps circuit breaker.')
        public Boolean allowed;

        /** @description Guardrail decision token: ALLOWED, THROTTLED, BLOCKED, MONITOR_WARNING, ALLOWLIST_BYPASS, or OBSERVE_ERROR_BYPASS. */
        @InvocableVariable(label='Decision' description='ALLOWED, THROTTLED, BLOCKED, MONITOR_WARNING, ALLOWLIST_BYPASS, or OBSERVE_ERROR_BYPASS.')
        public String decision;

        /** @description Human-readable sanitized explanation of the guardrail decision. */
        @InvocableVariable(label='Reason' description='Human-readable explanation of the guardrail decision.')
        public String reason;

        /** @description Safe customer-facing fallback response when execution is blocked. */
        @InvocableVariable(label='Fallback Message' description='Safe customer-facing response when execution is blocked.')
        public String fallbackMessage;

        /** @description Estimated Flex Credits for this invocation. */
        @InvocableVariable(label='Estimated Credits' description='Estimated Flex Credits for this invocation.')
        public Decimal estimatedCredits;

        /** @description Estimated USD spend for this invocation. */
        @InvocableVariable(label='Estimated Cost USD' description='Estimated USD spend for this invocation.')
        public Decimal estimatedCostUsd;

        /** @description Remaining daily Flex Credit budget under the governing policy. */
        @InvocableVariable(label='Remaining Daily Credits' description='Remaining daily Flex Credit budget under policy.')
        public Decimal remainingDailyCredits;

        /** @description Remaining hourly actions permitted under the governing policy. */
        @InvocableVariable(label='Remaining Hourly Actions' description='Remaining hourly actions under policy.')
        public Decimal remainingHourlyActions;

        /** @description True if this request tripped or encountered an active tripped circuit. */
        @InvocableVariable(label='Circuit Tripped' description='True if this request tripped or encountered a tripped circuit.')
        public Boolean circuitTripped;

        /** @description Active counter storage source (DURABLE_COUNTER_LOCKED, PLATFORM_CACHE_HINT, CUSTOM_SETTING_FALLBACK, or CACHE_UNAVAILABLE). */
        @InvocableVariable(label='Cache Source' description='DURABLE_COUNTER_LOCKED, PLATFORM_CACHE_HINT, CUSTOM_SETTING_FALLBACK, or CACHE_UNAVAILABLE.')
        public String cacheSource;

        /** @description Full Layer 1 evaluation, durable write, and event publish duration in milliseconds. */
        @InvocableVariable(label='Execution Latency Ms' description='Full Layer 1 evaluation and publish duration in milliseconds.')
        public Long latencyMs;

        /** @description Correlation identifier logged on Platform Events and Audit Logs. */
        @InvocableVariable(label='Correlation Id' description='Correlation identifier logged on Platform Events and Audit Logs.')
        public String correlationId;

        /** @description True if workflow bypassed hard stop due to FinOps Allowlist protection. */
        @InvocableVariable(label='Allowlisted Critical Workflow' description='True if workflow bypassed hard stop due to FinOps Allowlist protection.')
        public Boolean isAllowlisted;

        /** @description Auto-detected Salesforce runtime environment (PRODUCTION or SANDBOX). */
        @InvocableVariable(label='Environment Type' description='Auto-detected Salesforce runtime environment (PRODUCTION or SANDBOX).')
        public String environmentType;

        /**
         * @description Initializes an allowed default GuardrailDecision with zeroed counters.
         */
        public GuardrailDecision() {
            this.allowed = true;
            this.decision = 'ALLOWED';
            this.estimatedCredits = 0;
            this.estimatedCostUsd = 0;
            this.remainingDailyCredits = 0;
            this.remainingHourlyActions = 0;
            this.circuitTripped = false;
            this.isAllowlisted = false;
            this.environmentType = 'PRODUCTION';
            this.latencyMs = 0;
        }
    }

    /**
     * @description Compact serializable counter stored in durable budget counters and Org Platform Cache.
     */
    public class CounterState {
        public String utcDayBucket;
        public String utcHourBucket;
        public Decimal dailyCredits;
        public Integer hourlyActions;
        public Boolean isTripped;
        public String trippedReason;
        public Datetime trippedAt;
        public String lastOperationId;

        /**
         * @description Initializes a clean counter state for the specified UTC day and hour buckets.
         * @param dayBucket  UTC day token formatted as yyyyMMdd.
         * @param hourBucket UTC hour token formatted as yyyyMMddHH.
         */
        public CounterState(String dayBucket, String hourBucket) {
            this.utcDayBucket = dayBucket;
            this.utcHourBucket = hourBucket;
            this.dailyCredits = 0;
            this.hourlyActions = 0;
            this.isTripped = false;
        }
    }

    /**
     * @description Wrapper combining CounterState with truthful counter origin metadata.
     */
    public class CacheReadResult {
        public CounterState state;
        public String source;
    }

    /**
     * @description Flow / Agentforce Subflow Wrapper entry point for Layer 1 budget evaluation.
     * @param requests Bulk list of GuardrailRequest items from Flow runtime.
     * @return Ordered list of GuardrailDecision results matching input count and order.
     */
    @InvocableMethod(
        label='FinOps Guardrail: Check Agent Budget'
        description='Layer 1 inline budget check using durable FOR UPDATE counters for enforced policies, namespace-safe Platform Cache hints, and safe Observe-Only defaults.'
        category='FinOps Guard'
    )
    public static List<GuardrailDecision> evaluateGuardrail(List<GuardrailRequest> requests) {
        return checkBudgetBulk(requests);
    }

    /**
     * @description Single-request Apex SDK wrapper for inline budget verification.
     * @param request Single GuardrailRequest payload.
     * @return GuardrailDecision indicating whether execution is permitted.
     */
    public static GuardrailDecision checkBudget(GuardrailRequest request) {
        FinOpsGuardrailRuntimeHelper.RuntimeConfig cfg = buildRuntimeConfig();
        return FinOpsGuardrailRuntimeHelper.evaluateSingle(
            request,
            cfg,
            FinOpsGuardrailRuntimeHelper.resolveEnvironmentLabel(cfg)
        );
    }

    /**
     * @description Bulkified Layer 1 evaluator — bulk durable FOR UPDATE locking, bulk writes, and bulk EventBus.publish.
     * @param requests List of GuardrailRequest invocations.
     * @return List of GuardrailDecision objects aligned 1:1 with requests.
     */
    public static List<GuardrailDecision> checkBudgetBulk(List<GuardrailRequest> requests) {
        FinOpsGuardrailRuntimeHelper.RuntimeConfig cfg = buildRuntimeConfig();
        FinOpsGuardrailEvaluator.BulkContext ctx =
            FinOpsGuardrailRuntimeHelper.buildBulkContext(cfg, FinOpsGuardrailRuntimeHelper.resolveEnvironmentLabel(cfg));
        return FinOpsGuardrailEvaluator.evaluateBulk(requests, ctx);
    }

    /**
     * @description Reads current live counter state for UI / diagnostic inspection without incrementing.
     * @param botApiName Target Bot API Name.
     * @return CacheReadResult containing current CounterState and truthful source label.
     */
    public static CacheReadResult inspectCounterState(String botApiName) {
        FinOpsGuardrailRuntimeHelper.RuntimeConfig cfg = buildRuntimeConfig();
        FinOpsGuardrailCacheHelper.CacheRuntime cacheRt = FinOpsGuardrailRuntimeHelper.buildCacheRuntime(cfg);
        cacheRt.environmentType = FinOpsGuardrailRuntimeHelper.resolveEnvironmentLabel(cfg);
        return FinOpsGuardrailCacheHelper.inspectCounter(botApiName, cacheRt);
    }

    /**
     * @description Returns the active namespace-qualified Platform Cache partition name.
     * @return Partition name such as 'fgd.FinOpsGuard' or 'local.FinOpsGuard'.
     */
    public static String getActiveCachePartitionName() {
        return FinOpsGuardrailCacheHelper.resolvePartitionName();
    }

    /**
     * @description Returns the failed Platform Event count recorded by the most recent publish call.
     * @return Number of failed SaveResult entries from the last publishEventsSafely call.
     */
    public static Integer getLastEventPublishFailureCount() {
        return FinOpsGuardrailRuntimeHelper.lastEventPublishFailureCount;
    }

    /**
     * @description Trips Layer 1 circuit immediately in durable counter and cache and publishes
     *              FinOps_Circuit_Trip__e for manual 1-click emergency kill from Command Center.
     * @param botApiName   Target Bot API Name.
     * @param botVersionId Optional BotVersion Id for Layer 2 ConnectApi deactivation.
     * @param reason       Operator justification.
     * @return Correlation Id recorded across durable counter, cache, and Platform Event.
     */
    public static String tripCircuitManually(String botApiName, String botVersionId, String reason) {
        FinOpsGuardrailRuntimeHelper.RuntimeConfig cfg = buildRuntimeConfig();
        FinOpsGuardrailControlHelper.TripInput input = new FinOpsGuardrailControlHelper.TripInput();
        input.botApiName = botApiName;
        input.botVersionId = botVersionId;
        input.reason = reason;
        input.cacheRuntime = FinOpsGuardrailRuntimeHelper.buildCacheRuntime(cfg);
        input.cacheRuntime.environmentType = FinOpsGuardrailRuntimeHelper.resolveEnvironmentLabel(cfg);
        return FinOpsGuardrailControlHelper.tripCircuitManually(input);
    }

    /**
     * @description Resets Layer 1 durable counter, cache, and bot-scoped fallback Custom Setting state.
     *              Does NOT reactivate an Inactive BotVersion in Setup/Bot Builder.
     * @param botApiName    Target Bot API Name.
     * @param justification Operator audit justification.
     * @return Correlation Id of the audit log entry.
     */
    public static String resetCircuit(String botApiName, String justification) {
        FinOpsGuardrailRuntimeHelper.RuntimeConfig cfg = buildRuntimeConfig();
        FinOpsGuardrailCacheHelper.CacheRuntime cacheRt = FinOpsGuardrailRuntimeHelper.buildCacheRuntime(cfg);
        cacheRt.environmentType = FinOpsGuardrailRuntimeHelper.resolveEnvironmentLabel(cfg);
        return FinOpsGuardrailControlHelper.resetCircuit(botApiName, justification, cacheRt);
    }

    /**
     * @description Zero-SOQL detection of Salesforce Sandbox orgs using DomainParser.
     * @return True when executing inside a Sandbox org.
     */
    public static Boolean isSandboxOrg() {
        return FinOpsGuardrailRuntimeHelper.resolveSandboxFlag(buildRuntimeConfig());
    }

    /**
     * @description Checks whether a specific bot is allowlisted as a mission-critical workflow.
     * @param botApiName Target Bot API Name.
     * @return True if policy marks Is_Allowlisted__c = true.
     */
    public static Boolean isBotAllowlisted(String botApiName) {
        return FinOpsGuardrailPolicyHelper.isBotAllowlisted(botApiName, testPoliciesByBot);
    }

    /**
     * @description Bulk-resolves active BotVersion Ids by BotDefinition DeveloperName (lowercase keyed).
     *              Safely guards against orgs where Einstein Bots / Agentforce metadata is disabled.
     * @param botApiNames Set of Bot API names.
     * @return Map of lowercase botApiName -> active BotVersion Id.
     */
    public static Map<String, Id> resolveActiveBotVersions(Set<String> botApiNames) {
        return FinOpsGuardrailControlHelper.resolveActiveBotVersions(botApiNames);
    }

    /**
     * @description Checks whether the running user holds the package emergency kill custom permission.
     * @return True if FinOps_Guard_Emergency_Kill is enabled for the user.
     */
    public static Boolean hasEmergencyKillPermission() {
        return FinOpsGuardrailRuntimeHelper.hasEmergencyKillPermission(buildRuntimeConfig());
    }

    /**
     * @description Returns all configured FinOps_Budget_Policy__mdt rows (test-injectable).
     * @return List of FinOps_Budget_Policy__mdt metadata records.
     */
    public static List<FinOps_Budget_Policy__mdt> getAllPolicies() {
        return FinOpsGuardrailPolicyHelper.getAllPolicies(testPoliciesByBot);
    }

    /**
     * @description Publishes MeterWard Platform Events in bulk and returns the count of publish failures.
     * @param eventsToPublish List of Platform Event SObjects to publish.
     * @return Count of failed EventBus.publish SaveResult items.
     */
    public static Integer publishEventsSafely(List<SObject> eventsToPublish) {
        return FinOpsGuardrailRuntimeHelper.publishEventsSafely(eventsToPublish);
    }

    @TestVisible
    private static String buildAlphanumericCacheKey(String botApiName) {
        return FinOpsGuardrailCacheHelper.buildAlphanumericCacheKey(botApiName);
    }

    private static FinOpsGuardrailRuntimeHelper.RuntimeConfig buildRuntimeConfig() {
        FinOpsGuardrailRuntimeHelper.RuntimeConfig config = new FinOpsGuardrailRuntimeHelper.RuntimeConfig();
        config.forceCacheFallback = forceCacheFallbackInTest;
        config.testCache = testInMemoryCache;
        config.testPolicies = testPoliciesByBot;
        config.testRates = testRateCardsByType;
        config.testSandboxOverride = testSandboxOverride;
        config.testEmergencyKillOverride = testEmergencyKillPermissionOverride;
        return config;
    }
}

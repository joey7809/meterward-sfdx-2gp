/**
 * @description Layer 1 Inline FinOps Guardrail Service (<50ms latency, 0 extra Flex Credits).
 *              Provides both an Apex SDK entry point (checkBudget / checkBudgetBulk) and a
 *              Flow/Agentforce Subflow Wrapper (@InvocableMethod evaluateGuardrail).
 *
 *              Architecture (Zero-Egress, Zero-SOQL Hot Path):
 *              1. Reads FinOps_Budget_Policy__mdt and Flex_Credit_Rate_Card__mdt via zero-SOQL getAll().
 *              2. Reads/increments rolling hourly & daily counters in Provider Free Platform Cache
 *                 partition 'local.FinOpsGuard' (3 MB Org Cache).
 *              3. Falls back automatically to Hierarchy Custom Setting FinOps_Circuit_State__c
 *                 (application-cached, zero SOQL) if Platform Cache is evicted or unavailable.
 *              4. Publishes PublishImmediately Platform Events (FinOps_Usage_Pulse__e and
 *                 FinOps_Circuit_Trip__e) in bulk outside loops to eliminate UNABLE_TO_LOCK_ROW
 *                 and MIXED_DML_OPERATION errors.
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

        @InvocableVariable(label='Bot Version Id' description='Optional 18-char BotVersion Id for Layer 2 auto-kill if cap is breached.')
        public String botVersionId;

        @InvocableVariable(label='Action Type' description='Rate card Action Type key (e.g., STANDARD_ACTION, SIMPLE_TOPIC_FLOW, VOICE_TURN).')
        public String actionType;

        @InvocableVariable(label='Action Units' description='Number of action units requested (defaults to 1).')
        public Decimal actionUnits;

        @InvocableVariable(label='Triggers Flow or Apex' description='Set true when action triggers downstream Flow/Apex to enforce 10x multiplier protection.')
        public Boolean triggersFlowOrApex;

        @InvocableVariable(label='Correlation Id' description='Optional trace correlation id propagated to audit logs.')
        public String correlationId;

        /**
         * @description Initializes a standard single-unit GuardrailRequest without trigger cascade.
         */
        public GuardrailRequest() {
            this.actionType = 'STANDARD_ACTION';
            this.actionUnits = 1;
            this.triggersFlowOrApex = false;
        }
    }

    /**
     * @description Output decision returned inline in <50ms to allow, throttle, or block execution.
     */
    public class GuardrailDecision {
        /** @description True if action may proceed; false if blocked by FinOps circuit breaker. */
        @InvocableVariable(label='Allowed' description='True if action may proceed; false if blocked by FinOps circuit breaker.')
        @AuraEnabled public Boolean allowed { get; set; }

        /** @description Guardrail decision token: ALLOWED, THROTTLED, BLOCKED, MONITOR_WARNING, or ALLOWLIST_BYPASS. */
        @InvocableVariable(label='Decision' description='ALLOWED, THROTTLED, BLOCKED, or MONITOR_WARNING.')
        @AuraEnabled public String decision { get; set; }

        /** @description Human-readable explanation of the guardrail decision. */
        @InvocableVariable(label='Reason' description='Human-readable explanation of the guardrail decision.')
        @AuraEnabled public String reason { get; set; }

        /** @description Safe customer-facing fallback response when execution is blocked. */
        @InvocableVariable(label='Fallback Message' description='Safe customer-facing response when execution is blocked.')
        @AuraEnabled public String fallbackMessage { get; set; }

        /** @description Estimated Flex Credits for this invocation. */
        @InvocableVariable(label='Estimated Credits' description='Estimated Flex Credits for this invocation.')
        @AuraEnabled public Decimal estimatedCredits { get; set; }

        /** @description Estimated USD spend for this invocation. */
        @InvocableVariable(label='Estimated Cost USD' description='Estimated USD spend for this invocation.')
        @AuraEnabled public Decimal estimatedCostUsd { get; set; }

        /** @description Remaining daily Flex Credit budget under the governing policy. */
        @InvocableVariable(label='Remaining Daily Credits' description='Remaining daily Flex Credit budget under policy.')
        @AuraEnabled public Decimal remainingDailyCredits { get; set; }

        /** @description Remaining hourly actions permitted under the governing policy. */
        @InvocableVariable(label='Remaining Hourly Actions' description='Remaining hourly actions under policy.')
        @AuraEnabled public Decimal remainingHourlyActions { get; set; }

        /** @description True if this request tripped or encountered an already tripped circuit. */
        @InvocableVariable(label='Circuit Tripped' description='True if this request tripped or encountered a tripped circuit.')
        @AuraEnabled public Boolean circuitTripped { get; set; }

        /** @description Active counter storage source (PLATFORM_CACHE or CUSTOM_SETTING_FALLBACK). */
        @InvocableVariable(label='Cache Source' description='PLATFORM_CACHE or CUSTOM_SETTING_FALLBACK.')
        @AuraEnabled public String cacheSource { get; set; }

        /** @description Layer 1 inline evaluation time in milliseconds. */
        @InvocableVariable(label='Execution Latency Ms' description='Layer 1 inline evaluation time in milliseconds.')
        @AuraEnabled public Long latencyMs { get; set; }

        /** @description Correlation identifier logged on Platform Events and Audit Logs. */
        @InvocableVariable(label='Correlation Id' description='Correlation identifier logged on Platform Events and Audit Logs.')
        @AuraEnabled public String correlationId { get; set; }

        /** @description True if workflow bypassed hard stop due to FinOps Allowlist protection. */
        @InvocableVariable(label='Allowlisted Critical Workflow' description='True if workflow bypassed hard stop due to FinOps Allowlist protection.')
        @AuraEnabled public Boolean isAllowlisted { get; set; }

        /** @description Auto-detected Salesforce runtime environment (PRODUCTION or SANDBOX). */
        @InvocableVariable(label='Environment Type' description='Auto-detected Salesforce runtime environment (PRODUCTION or SANDBOX).')
        @AuraEnabled public String environmentType { get; set; }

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
     * @description Compact serializable counter stored in Provider Free Platform Cache (local.FinOpsGuard).
     */
    public class CounterState {
        public String utcDayBucket;
        public String utcHourBucket;
        public Decimal dailyCredits;
        public Integer hourlyActions;
        public Boolean isTripped;
        public String trippedReason;
        public Datetime trippedAt;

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
     * @description Wrapper combining CounterState with origin metadata.
     */
    public class CacheReadResult {
        public CounterState state;
        public String source;
    }

    /**
     * @description Flow / Agentforce Subflow Wrapper entry point (Layer 1, <50ms, 0 extra Flex Credits).
     * @param requests Bulk list of GuardrailRequest items from Flow runtime.
     * @return Ordered list of GuardrailDecision results matching input order.
     */
    @InvocableMethod(
        label='FinOps Guardrail: Check Agent Budget'
        description='Layer 1 (<50ms, 0 extra Flex Credits) budget check using Provider Free Platform Cache with Hierarchy Custom Setting fallback.'
        category='FinOps Guard'
    )
    public static List<GuardrailDecision> evaluateGuardrail(List<GuardrailRequest> requests) {
        return checkBudgetBulk(requests);
    }

    /**
     * @description Single-request Apex SDK wrapper (referenced by CI/CD Pre-Deploy Credit-Diff Gate).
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
     * @description Bulkified Layer 1 evaluator — zero SOQL, zero DML in loops, single bulk EventBus.publish.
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
     * @return CacheReadResult containing current CounterState and cache source label.
     */
    public static CacheReadResult inspectCounterState(String botApiName) {
        return FinOpsGuardrailCacheHelper.inspectCounter(
            botApiName,
            FinOpsGuardrailRuntimeHelper.buildCacheRuntime(buildRuntimeConfig())
        );
    }

    /**
     * @description Trips Layer 1 circuit immediately in cache (preserving accumulated daily/hourly counters)
     *              and publishes FinOps_Circuit_Trip__e for manual 1-click emergency kill from Command Center.
     * @param botApiName   Target Bot API Name.
     * @param botVersionId Optional BotVersion Id for Layer 2 ConnectApi deactivation.
     * @param reason       Operator justification.
     * @return Correlation Id recorded across cache, Platform Event, and Audit Log.
     */
    public static String tripCircuitManually(String botApiName, String botVersionId, String reason) {
        FinOpsGuardrailControlHelper.TripInput input = new FinOpsGuardrailControlHelper.TripInput();
        input.botApiName = botApiName;
        input.botVersionId = botVersionId;
        input.reason = reason;
        input.cacheRuntime = FinOpsGuardrailRuntimeHelper.buildCacheRuntime(buildRuntimeConfig());
        return FinOpsGuardrailControlHelper.tripCircuitManually(input);
    }

    /**
     * @description Resets Layer 1 cache and bot-scoped fallback Custom Setting circuit state with full CRUD/FLS enforcement.
     * @param botApiName    Target Bot API Name.
     * @param justification Operator audit justification.
     * @return Correlation Id of the audit log entry.
     */
    public static String resetCircuit(String botApiName, String justification) {
        return FinOpsGuardrailControlHelper.resetCircuit(
            botApiName,
            justification,
            FinOpsGuardrailRuntimeHelper.buildCacheRuntime(buildRuntimeConfig())
        );
    }

    /**
     * @description Zero-SOQL detection of Salesforce Sandbox orgs using DomainParser.
     *              Enables automatic 16-credit/action Sandbox-to-Prod leak metering on Layer 1.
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
     * @description Returns all configured FinOps_Budget_Policy__mdt rows (zero SOQL, test-injectable).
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

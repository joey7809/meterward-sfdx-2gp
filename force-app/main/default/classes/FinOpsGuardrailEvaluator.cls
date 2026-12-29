/**
 * @description Bulk Layer 1 guardrail evaluation orchestrator extracted from FinOpsGuardrailService.
 *              Delegates durable FOR UPDATE preloading/persistence to FinOpsGuardrailBatchHelper,
 *              policy routing to FinOpsGuardrailDecisionHelper, and measures full end-to-end latency.
 */
public with sharing class FinOpsGuardrailEvaluator {

    private static final Set<String> ENFORCED_ACTION_MODES = new Set<String>{
        'HARD_STOP',
        'HARD_STOP_AND_KILL',
        'SOFT_THROTTLE'
    };

    /**
     * @description Transaction-scoped evaluation context shared across a bulk guardrail batch.
     */
    public class BulkContext {
        public Map<String, FinOps_Budget_Policy__mdt> policiesByBot;
        public Map<String, Flex_Credit_Rate_Card__mdt> ratesByType;
        public FinOps_Circuit_State__c orgFallbackState;
        public Cache.OrgPartition partition;
        public FinOpsGuardrailCacheHelper.CacheRuntime cacheRuntime;
        public Datetime nowUtc;
        public String dayBucket;
        public String hourBucket;
        public String runtimeEnv;
        public Boolean durableAvailable = false;
        public Map<String, FinOps_Budget_Counter__c> durableRecordsByBot =
            new Map<String, FinOps_Budget_Counter__c>();
        public Map<String, FinOpsGuardrailService.CounterState> workingCounters =
            new Map<String, FinOpsGuardrailService.CounterState>();
        public Map<String, String> cacheSourceByBot = new Map<String, String>();
        public Set<String> dirtyBots = new Set<String>();
        public Set<String> dirtyDurableBots = new Set<String>();
        public Set<String> seenOperationKeys = new Set<String>();
        public List<FinOps_Budget_Counter__c> opDedupeRecordsToInsert =
            new List<FinOps_Budget_Counter__c>();
        public List<FinOps_Usage_Pulse__e> pulsesToPublish = new List<FinOps_Usage_Pulse__e>();
        public List<FinOps_Circuit_Trip__e> tripsToPublish = new List<FinOps_Circuit_Trip__e>();
        public Set<String> trippedBotsInTx = new Set<String>();
        public List<SingleEvalContext> evalContexts = new List<SingleEvalContext>();
        public Map<String, List<FinOpsGuardrailService.GuardrailDecision>> decisionsByBot =
            new Map<String, List<FinOpsGuardrailService.GuardrailDecision>>();
    }

    /**
     * @description Normalized policy threshold and governance attributes for a single guardrail evaluation.
     */
    public class PolicySettings {
        public Decimal dailyCap = 0;
        public Decimal hourlyCap = 0;
        public Boolean isAllowlisted = false;
        public Boolean isEnforced = false;
        public String actionMode;
        public String costCenter;
    }

    /**
     * @description Per-request evaluation state passed between FinOpsGuardrailEvaluator and FinOpsGuardrailDecisionHelper.
     */
    public class SingleEvalContext {
        public BulkContext ctx;
        public FinOpsGuardrailService.GuardrailRequest request;
        public FinOpsGuardrailService.GuardrailDecision decision;
        public FinOpsGuardrailService.CounterState state;
        public FinOps_Budget_Policy__mdt policy;
        public FinOpsGuardrailPolicyHelper.CreditEstimate estimate;
        public PolicySettings settings = new PolicySettings();
        public String botName;
        public String correlationId;
        public String operationId;
        public String effectiveActionType;
        public Integer unitActions;
        public Boolean botScopedFallbackTripped = false;
    }

    /**
     * @description Evaluates a batch of GuardrailRequest payloads with durable FOR UPDATE locking
     *              for enforced policies, full-path latency measurement, and bulk event publishing.
     * @param requests Ordered list of GuardrailRequest items.
     * @param ctx      Initialized BulkContext for the transaction.
     * @return Ordered list of GuardrailDecision results matching input count and order.
     */
    public static List<FinOpsGuardrailService.GuardrailDecision> evaluateBulk(
        List<FinOpsGuardrailService.GuardrailRequest> requests,
        BulkContext ctx
    ) {
        Long batchStartedAt = System.currentTimeMillis();
        List<FinOpsGuardrailService.GuardrailDecision> decisions =
            new List<FinOpsGuardrailService.GuardrailDecision>();
        if (requests == null || requests.isEmpty()) {
            return decisions;
        }

        FinOpsGuardrailBatchHelper.preloadDurableEnforcedCounters(requests, ctx);
        for (FinOpsGuardrailService.GuardrailRequest req : requests) {
            decisions.add(evaluateSingleRequest(req, ctx));
        }

        FinOpsGuardrailBatchHelper.commitBatchAndPublish(ctx, batchStartedAt);

        Long totalElapsedMs = System.currentTimeMillis() - batchStartedAt;
        for (FinOpsGuardrailService.GuardrailDecision dec : decisions) {
            dec.latencyMs = totalElapsedMs;
        }
        return decisions;
    }

    /**
     * @description Determines whether a budget policy uses an enforced mode requiring durable locking.
     * @param policy Candidate FinOps_Budget_Policy__mdt record.
     * @return True when policy is active, non-allowlisted, and in HARD_STOP, HARD_STOP_AND_KILL, or SOFT_THROTTLE.
     */
    public static Boolean isEnforcedPolicy(FinOps_Budget_Policy__mdt policy) {
        if (policy == null || policy.Is_Active__c == false || policy.Is_Allowlisted__c == true) {
            return false;
        }
        String mode = String.isBlank(policy.Action_Mode__c) ? 'MONITOR_ONLY' : policy.Action_Mode__c.trim().toUpperCase();
        return ENFORCED_ACTION_MODES.contains(mode);
    }

    /**
     * @description Detects whether the current org is a Salesforce Sandbox using zero-SOQL DomainParser.
     * @return True when running inside a Sandbox org.
     */
    public static Boolean detectSandboxOrg() {
        try {
            Domain parsed = System.DomainParser.parse(URL.getOrgDomainUrl());
            return String.isNotBlank(parsed.getSandboxName());
        } catch (Exception ex) {
            return false;
        }
    }

    private static FinOpsGuardrailService.GuardrailDecision evaluateSingleRequest(
        FinOpsGuardrailService.GuardrailRequest req,
        BulkContext ctx
    ) {
        if (req == null || String.isBlank(req.botApiName)) {
            return buildMissingBotDecision(req, ctx.runtimeEnv);
        }

        SingleEvalContext evalCtx = initEvalContext(req, ctx);
        FinOpsGuardrailDecisionHelper.applyPolicyDecision(evalCtx);

        String botLower = evalCtx.botName.toLowerCase();
        if (!ctx.decisionsByBot.containsKey(botLower)) {
            ctx.decisionsByBot.put(botLower, new List<FinOpsGuardrailService.GuardrailDecision>());
        }
        ctx.decisionsByBot.get(botLower).add(evalCtx.decision);
        ctx.evalContexts.add(evalCtx);
        return evalCtx.decision;
    }

    private static SingleEvalContext initEvalContext(
        FinOpsGuardrailService.GuardrailRequest req,
        BulkContext ctx
    ) {
        SingleEvalContext evalCtx = new SingleEvalContext();
        evalCtx.ctx = ctx;
        evalCtx.request = req;
        evalCtx.botName = req.botApiName.trim();
        evalCtx.correlationId = String.isNotBlank(req.correlationId)
            ? req.correlationId.trim()
            : FinOpsGuardrailPolicyHelper.generateCorrelationId(evalCtx.botName);
        evalCtx.operationId = FinOpsBudgetCounterHelper.normalizeOperationId(req.operationId);
        evalCtx.policy = ctx.policiesByBot.get(evalCtx.botName.toLowerCase());

        Decimal units = (req.actionUnits != null && req.actionUnits > 0) ? req.actionUnits : 1;
        evalCtx.unitActions = Math.max(1, units.intValue());
        evalCtx.effectiveActionType = FinOpsGuardrailPolicyHelper.resolveEffectiveActionType(
            req.actionType,
            ctx.runtimeEnv
        );

        FinOpsGuardrailPolicyHelper.CreditEstimateInput estInput = new FinOpsGuardrailPolicyHelper.CreditEstimateInput();
        estInput.actionType = evalCtx.effectiveActionType;
        estInput.units = units;
        estInput.hasTriggerCascade = (req.triggersFlowOrApex == true);
        estInput.ratesByType = ctx.ratesByType;
        evalCtx.estimate = FinOpsGuardrailPolicyHelper.calculateCreditEstimate(estInput);

        evalCtx.state = FinOpsGuardrailBatchHelper.loadWorkingCounter(evalCtx.botName, ctx);
        evalCtx.botScopedFallbackTripped = FinOpsGuardrailCacheHelper.hasBotScopedFallback(
            ctx.orgFallbackState,
            evalCtx.botName
        ) && ctx.orgFallbackState.Is_Tripped__c == true;

        evalCtx.decision = buildInitialDecision(evalCtx);
        applyPolicySettings(evalCtx);
        return evalCtx;
    }

    private static FinOpsGuardrailService.GuardrailDecision buildInitialDecision(SingleEvalContext evalCtx) {
        FinOpsGuardrailService.GuardrailDecision decision = new FinOpsGuardrailService.GuardrailDecision();
        decision.correlationId = evalCtx.correlationId;
        decision.estimatedCredits = evalCtx.estimate.credits;
        decision.estimatedCostUsd = evalCtx.estimate.costUsd;
        decision.environmentType = evalCtx.ctx.runtimeEnv;
        decision.cacheSource = evalCtx.ctx.cacheSourceByBot.get(evalCtx.botName.toLowerCase());
        return decision;
    }

    private static void applyPolicySettings(SingleEvalContext evalCtx) {
        FinOps_Budget_Policy__mdt policy = evalCtx.policy;
        if (policy == null || policy.Is_Active__c == false) {
            return;
        }
        evalCtx.settings.dailyCap = (policy.Daily_Credit_Cap__c == null) ? 0 : policy.Daily_Credit_Cap__c;
        evalCtx.settings.hourlyCap = (policy.Hourly_Action_Cap__c == null) ? 0 : policy.Hourly_Action_Cap__c;
        evalCtx.settings.isAllowlisted = (policy.Is_Allowlisted__c == true);
        evalCtx.settings.actionMode = String.isBlank(policy.Action_Mode__c) ? 'MONITOR_ONLY' : policy.Action_Mode__c;
        evalCtx.settings.isEnforced = isEnforcedPolicy(policy);
        evalCtx.settings.costCenter = policy.Department_Cost_Center__c;
        evalCtx.decision.isAllowlisted = evalCtx.settings.isAllowlisted;
    }

    /**
     * @description Builds a usage pulse payload reflecting the final post-commit GuardrailDecision.
     * @param evalCtx Evaluated SingleEvalContext.
     * @return Populated UsagePulseInput ready for FinOpsGuardrailPolicyHelper.buildUsagePulse.
     */
    public static FinOpsGuardrailPolicyHelper.UsagePulseInput buildPulseInput(SingleEvalContext evalCtx) {
        FinOpsGuardrailPolicyHelper.UsagePulseInput pulseInput = new FinOpsGuardrailPolicyHelper.UsagePulseInput();
        pulseInput.botName = evalCtx.botName;
        pulseInput.actionType = evalCtx.effectiveActionType;
        pulseInput.estimate = evalCtx.decision.allowed ? evalCtx.estimate : FinOpsGuardrailPolicyHelper.zeroEstimate();
        pulseInput.costCenter = evalCtx.settings.costCenter;
        pulseInput.correlationId = evalCtx.correlationId;
        pulseInput.decisionLabel = evalCtx.decision.decision;
        pulseInput.latencyMs = 0;
        pulseInput.occurredAt = evalCtx.ctx.nowUtc;
        pulseInput.environmentType = evalCtx.ctx.runtimeEnv;
        return pulseInput;
    }

    private static FinOpsGuardrailService.GuardrailDecision buildMissingBotDecision(
        FinOpsGuardrailService.GuardrailRequest req,
        String runtimeEnv
    ) {
        FinOpsGuardrailService.GuardrailDecision decision = new FinOpsGuardrailService.GuardrailDecision();
        Boolean hasCorr = (req != null && String.isNotBlank(req.correlationId));
        decision.correlationId = hasCorr
            ? req.correlationId
            : FinOpsGuardrailPolicyHelper.generateCorrelationId('UNSPECIFIED_BOT');
        decision.environmentType = String.isBlank(runtimeEnv) ? 'PRODUCTION' : runtimeEnv;
        decision.cacheSource = FinOpsGuardrailCacheHelper.SOURCE_CACHE_UNAVAILABLE;
        if (req != null && req.enforceFailClosed == true) {
            decision.allowed = false;
            decision.decision = 'BLOCKED';
            decision.reason = 'Missing required botApiName in GuardrailRequest (fail-closed mode).';
            decision.fallbackMessage = 'This request cannot be processed right now. Please contact support.';
        } else {
            decision.allowed = true;
            decision.decision = 'OBSERVE_ERROR_BYPASS';
            decision.reason = 'Missing botApiName bypassed safely in Observe-Only mode.';
        }
        return decision;
    }
}

/**
 * @description Bulk Layer 1 guardrail evaluation orchestrator extracted from FinOpsGuardrailService.
 *              Initializes per-request evaluation contexts, delegates policy decision routing to
 *              FinOpsGuardrailDecisionHelper, and persists counters and Platform Events in bulk.
 */
public with sharing class FinOpsGuardrailEvaluator {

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
        public Map<String, FinOpsGuardrailService.CounterState> workingCounters =
            new Map<String, FinOpsGuardrailService.CounterState>();
        public Map<String, String> cacheSourceByBot = new Map<String, String>();
        public Set<String> dirtyBots = new Set<String>();
        public List<FinOps_Usage_Pulse__e> pulsesToPublish = new List<FinOps_Usage_Pulse__e>();
        public List<FinOps_Circuit_Trip__e> tripsToPublish = new List<FinOps_Circuit_Trip__e>();
        public Set<String> trippedBotsInTx = new Set<String>();
    }

    /**
     * @description Normalized policy threshold and governance attributes for a single guardrail evaluation.
     */
    public class PolicySettings {
        public Decimal dailyCap = 0;
        public Decimal hourlyCap = 0;
        public Boolean isAllowlisted = false;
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
        public String effectiveActionType;
        public Integer unitActions;
        public Boolean globalFallbackTripped = false;
    }

    /**
     * @description Evaluates a batch of GuardrailRequest payloads and persists dirty counters and events in bulk.
     * @param requests Ordered list of GuardrailRequest items.
     * @param ctx      Initialized BulkContext for the transaction.
     * @return Ordered list of GuardrailDecision results matching input order.
     */
    public static List<FinOpsGuardrailService.GuardrailDecision> evaluateBulk(
        List<FinOpsGuardrailService.GuardrailRequest> requests,
        BulkContext ctx
    ) {
        List<FinOpsGuardrailService.GuardrailDecision> decisions =
            new List<FinOpsGuardrailService.GuardrailDecision>();
        Boolean emptyInput = (requests == null || requests.isEmpty());
        if (emptyInput) {
            return decisions;
        }

        for (FinOpsGuardrailService.GuardrailRequest req : requests) {
            decisions.add(evaluateSingleRequest(req, ctx));
        }

        for (String dirtyBot : ctx.dirtyBots) {
            FinOpsGuardrailCacheHelper.CounterWriteInput writeInput = new FinOpsGuardrailCacheHelper.CounterWriteInput();
            writeInput.botApiName = dirtyBot;
            writeInput.state = ctx.workingCounters.get(dirtyBot);
            writeInput.partition = ctx.partition;
            writeInput.runtime = ctx.cacheRuntime;
            FinOpsGuardrailCacheHelper.writeCounterState(writeInput);
        }

        FinOpsGuardrailService.publishEventsSafely(ctx.pulsesToPublish);
        FinOpsGuardrailService.publishEventsSafely(ctx.tripsToPublish);
        return decisions;
    }

    private static FinOpsGuardrailService.GuardrailDecision evaluateSingleRequest(
        FinOpsGuardrailService.GuardrailRequest req,
        BulkContext ctx
    ) {
        Long startedAt = System.currentTimeMillis();
        Boolean missingBot = (req == null || String.isBlank(req.botApiName));
        if (missingBot) {
            return buildMissingBotDecision(req, startedAt);
        }

        SingleEvalContext evalCtx = initEvalContext(req, ctx);
        FinOpsGuardrailDecisionHelper.applyPolicyDecision(evalCtx);

        evalCtx.decision.latencyMs = System.currentTimeMillis() - startedAt;
        ctx.pulsesToPublish.add(FinOpsGuardrailPolicyHelper.buildUsagePulse(buildPulseInput(evalCtx)));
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
            ? req.correlationId
            : FinOpsGuardrailPolicyHelper.generateCorrelationId(evalCtx.botName);
        evalCtx.policy = ctx.policiesByBot.get(evalCtx.botName.toLowerCase());

        Boolean validUnits = (req.actionUnits != null && req.actionUnits > 0);
        Decimal units = validUnits ? req.actionUnits : 1;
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

        evalCtx.state = loadWorkingCounter(evalCtx.botName, ctx);
        evalCtx.globalFallbackTripped = isGlobalFallbackTripped(ctx.orgFallbackState, evalCtx.botName);

        FinOpsGuardrailService.GuardrailDecision decision = new FinOpsGuardrailService.GuardrailDecision();
        decision.correlationId = evalCtx.correlationId;
        decision.estimatedCredits = evalCtx.estimate.credits;
        decision.estimatedCostUsd = evalCtx.estimate.costUsd;
        decision.environmentType = ctx.runtimeEnv;
        decision.cacheSource = ctx.cacheSourceByBot.get(evalCtx.botName);
        evalCtx.decision = decision;

        applyPolicySettings(evalCtx);
        return evalCtx;
    }

    private static void applyPolicySettings(SingleEvalContext evalCtx) {
        FinOps_Budget_Policy__mdt policy = evalCtx.policy;
        Boolean activePolicy = (policy != null && policy.Is_Active__c != false);
        if (!activePolicy) {
            return;
        }
        evalCtx.settings.dailyCap = (policy.Daily_Credit_Cap__c == null) ? 0 : policy.Daily_Credit_Cap__c;
        evalCtx.settings.hourlyCap = (policy.Hourly_Action_Cap__c == null) ? 0 : policy.Hourly_Action_Cap__c;
        evalCtx.settings.isAllowlisted = (policy.Is_Allowlisted__c == true);
        evalCtx.settings.actionMode = String.isBlank(policy.Action_Mode__c) ? 'MONITOR_ONLY' : policy.Action_Mode__c;
        evalCtx.settings.costCenter = policy.Department_Cost_Center__c;
        evalCtx.decision.isAllowlisted = evalCtx.settings.isAllowlisted;
    }

    private static FinOpsGuardrailService.CounterState loadWorkingCounter(String botName, BulkContext ctx) {
        FinOpsGuardrailService.CounterState state = ctx.workingCounters.get(botName);
        if (state != null) {
            return state;
        }
        FinOpsGuardrailCacheHelper.CounterReadInput readInput = new FinOpsGuardrailCacheHelper.CounterReadInput();
        readInput.botApiName = botName;
        readInput.dayBucket = ctx.dayBucket;
        readInput.hourBucket = ctx.hourBucket;
        readInput.partition = ctx.partition;
        readInput.orgFallbackState = ctx.orgFallbackState;
        readInput.runtime = ctx.cacheRuntime;
        FinOpsGuardrailService.CacheReadResult readResult = FinOpsGuardrailCacheHelper.readCounterState(readInput);
        ctx.workingCounters.put(botName, readResult.state);
        ctx.cacheSourceByBot.put(botName, readResult.source);
        return readResult.state;
    }

    private static FinOpsGuardrailPolicyHelper.UsagePulseInput buildPulseInput(SingleEvalContext evalCtx) {
        FinOpsGuardrailPolicyHelper.UsagePulseInput pulseInput = new FinOpsGuardrailPolicyHelper.UsagePulseInput();
        pulseInput.botName = evalCtx.botName;
        pulseInput.actionType = evalCtx.effectiveActionType;
        pulseInput.estimate = evalCtx.decision.allowed ? evalCtx.estimate : FinOpsGuardrailPolicyHelper.zeroEstimate();
        pulseInput.costCenter = evalCtx.settings.costCenter;
        pulseInput.correlationId = evalCtx.correlationId;
        pulseInput.decisionLabel = evalCtx.decision.decision;
        pulseInput.latencyMs = evalCtx.decision.latencyMs;
        pulseInput.occurredAt = evalCtx.ctx.nowUtc;
        pulseInput.environmentType = evalCtx.ctx.runtimeEnv;
        return pulseInput;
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

    private static Boolean isGlobalFallbackTripped(FinOps_Circuit_State__c orgState, String botName) {
        return orgState != null
            && orgState.Is_Tripped__c == true
            && (String.isBlank(orgState.Active_Bot_Api_Name__c)
                || orgState.Active_Bot_Api_Name__c.equalsIgnoreCase(botName));
    }

    private static FinOpsGuardrailService.GuardrailDecision buildMissingBotDecision(
        FinOpsGuardrailService.GuardrailRequest req,
        Long startedAt
    ) {
        FinOpsGuardrailService.GuardrailDecision decision = new FinOpsGuardrailService.GuardrailDecision();
        Boolean hasCorr = (req != null && String.isNotBlank(req.correlationId));
        decision.correlationId = hasCorr
            ? req.correlationId
            : FinOpsGuardrailPolicyHelper.generateCorrelationId('UNSPECIFIED_BOT');
        decision.allowed = false;
        decision.decision = 'BLOCKED';
        decision.reason = 'Missing required botApiName in GuardrailRequest.';
        decision.fallbackMessage = 'This request cannot be processed right now. Please contact support.';
        decision.latencyMs = System.currentTimeMillis() - startedAt;
        return decision;
    }
}

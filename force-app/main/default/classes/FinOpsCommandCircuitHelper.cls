/**
 * @description Internal helper for FinOpsCommandController owning Agent Circuit Breaker card assembly,
 *              1-click Emergency Kill Switch validation/execution, and circuit breaker reset actions.
 *              Strictly enforces 'with sharing' and FinOps_Guard_Emergency_Kill custom permission checks.
 */
public with sharing class FinOpsCommandCircuitHelper {

    private class CardBuildContext {
        public Boolean canManage;
        public FinOps_Circuit_State__c orgState;
        public Map<String, Id> liveBotVersionIds;
    }

    /**
     * @description Builds AgentCircuitCard DTOs for all active FinOps_Budget_Policy__mdt policies.
     * @return List of AgentCircuitCard DTOs populated with live cache/fallback telemetry.
     */
    public static List<FinOpsCommandController.AgentCircuitCard> buildAgentCircuitCards() {
        List<FinOpsCommandController.AgentCircuitCard> cards = new List<FinOpsCommandController.AgentCircuitCard>();
        List<FinOps_Budget_Policy__mdt> allPolicies = FinOpsGuardrailService.getAllPolicies();

        CardBuildContext ctx = new CardBuildContext();
        ctx.canManage = FinOpsGuardrailService.hasEmergencyKillPermission();
        ctx.orgState = FinOps_Circuit_State__c.getOrgDefaults();
        ctx.liveBotVersionIds = FinOpsGuardrailService.resolveActiveBotVersions(collectActiveBotNames(allPolicies));

        for (FinOps_Budget_Policy__mdt policy : allPolicies) {
            if (policy.Is_Active__c != false) {
                cards.add(buildCard(policy, ctx));
            }
        }
        return cards;
    }

    /**
     * @description Validates privileges and allowlist status before engaging the Emergency Kill Switch.
     * @param botApiName   Target Bot API Name.
     * @param botVersionId Optional 18-char BotVersion Id.
     * @param reason       Operator incident justification.
     * @return CircuitActionResult confirming trip execution and correlation Id.
     */
    public static FinOpsCommandController.CircuitActionResult executeEmergencyKillSwitch(
        String botApiName,
        String botVersionId,
        String reason
    ) {
        Long startedAt = System.currentTimeMillis();
        String validationError = resolveKillSwitchError(botApiName);
        if (validationError != null) {
            throw FinOpsCommandFinanceHelper.newAuraException(validationError);
        }

        String corrId = FinOpsGuardrailService.tripCircuitManually(botApiName, botVersionId, reason);
        FinOpsCommandController.CircuitActionResult res = new FinOpsCommandController.CircuitActionResult();
        res.success = true;
        res.botApiName = botApiName.trim();
        res.botVersionId = botVersionId;
        res.status = 'TRIPPED_AND_QUEUED';
        res.message = 'Layer 1 inline block active (<50ms); Layer 2 BotVersion deactivation queued (~1-3s).';
        res.correlationId = corrId;
        res.latencyMs = System.currentTimeMillis() - startedAt;
        return res;
    }

    /**
     * @description Validates privileges and resets Layer 1 cache and Custom Setting circuit state.
     * @param botApiName    Target Bot API Name.
     * @param justification Operator audit justification.
     * @return CircuitActionResult confirming circuit reset.
     */
    public static FinOpsCommandController.CircuitActionResult executeCircuitReset(
        String botApiName,
        String justification
    ) {
        Long startedAt = System.currentTimeMillis();
        String validationError = resolveResetError(botApiName);
        if (validationError != null) {
            throw FinOpsCommandFinanceHelper.newAuraException(validationError);
        }

        String corrId = FinOpsGuardrailService.resetCircuit(botApiName, justification);
        FinOpsCommandController.CircuitActionResult res = new FinOpsCommandController.CircuitActionResult();
        res.success = true;
        res.botApiName = botApiName.trim();
        res.status = 'ARMED';
        res.message = 'Circuit breaker reset across Layer 1 Platform Cache and Custom Setting fallback.';
        res.correlationId = corrId;
        res.latencyMs = System.currentTimeMillis() - startedAt;
        return res;
    }

    private static String resolveKillSwitchError(String botApiName) {
        if (!FinOpsGuardrailService.hasEmergencyKillPermission()) {
            return 'Access denied: FinOps Guard Emergency Kill Switch permission required.';
        }
        if (String.isBlank(botApiName)) {
            return 'Bot API Name is required to engage the Emergency Kill Switch.';
        }
        if (FinOpsGuardrailService.isBotAllowlisted(botApiName)) {
            return 'Action blocked: ' + botApiName.trim()
                + ' is marked as an Allowlisted Critical Workflow. Remove Allowlist status in Custom Metadata before killing.';
        }
        return null;
    }

    private static String resolveResetError(String botApiName) {
        if (!FinOpsGuardrailService.hasEmergencyKillPermission()) {
            return 'Access denied: FinOps Guard Emergency Kill Switch permission required.';
        }
        if (String.isBlank(botApiName)) {
            return 'Bot API Name is required to reset circuit breaker.';
        }
        return null;
    }

    private static Set<String> collectActiveBotNames(List<FinOps_Budget_Policy__mdt> policies) {
        Set<String> activeBotNames = new Set<String>();
        for (FinOps_Budget_Policy__mdt policy : policies) {
            Boolean includeBot = (policy.Is_Active__c != false && String.isNotBlank(policy.Target_Bot_Api_Name__c));
            if (includeBot) {
                activeBotNames.add(policy.Target_Bot_Api_Name__c.trim());
            }
        }
        return activeBotNames;
    }

    private static FinOpsCommandController.AgentCircuitCard buildCard(
        FinOps_Budget_Policy__mdt policy,
        CardBuildContext ctx
    ) {
        FinOpsGuardrailService.CacheReadResult stateRead =
            FinOpsGuardrailService.inspectCounterState(policy.Target_Bot_Api_Name__c);

        FinOpsCommandController.AgentCircuitCard card = new FinOpsCommandController.AgentCircuitCard();
        card.policyDeveloperName = policy.DeveloperName;
        card.botApiName = policy.Target_Bot_Api_Name__c;
        card.botVersionId = resolveBotVersionId(policy, ctx);
        card.departmentCostCenter = policy.Department_Cost_Center__c;
        card.actionMode = String.isBlank(policy.Action_Mode__c) ? 'MONITOR_ONLY' : policy.Action_Mode__c;
        card.autoKillEnabled = (policy.Auto_Kill_Enabled__c == true);
        card.isAllowlisted = (policy.Is_Allowlisted__c == true);
        card.retentionDays = (policy.Retention_Days__c == null)
            ? FinOpsStorageRetentionBatch.DEFAULT_INFO_RETENTION_DAYS
            : policy.Retention_Days__c.intValue();
        applyUsageCounters(card, policy, stateRead);
        card.inlineLatencyBadge = '<50ms inline';
        card.deactivationLatencyBadge = '~1-3s bot deactivation';
        card.cacheSource = (stateRead == null) ? 'CUSTOM_SETTING_FALLBACK' : stateRead.source;
        card.canManageKillSwitch = ctx.canManage;
        return card;
    }

    private static String resolveBotVersionId(FinOps_Budget_Policy__mdt policy, CardBuildContext ctx) {
        String lowerBot = String.isBlank(policy.Target_Bot_Api_Name__c)
            ? ''
            : policy.Target_Bot_Api_Name__c.trim().toLowerCase();
        if (ctx.liveBotVersionIds.containsKey(lowerBot)) {
            return String.valueOf(ctx.liveBotVersionIds.get(lowerBot));
        }
        Boolean matchesOrgState = (ctx.orgState != null
            && ctx.orgState.Active_Bot_Api_Name__c != null
            && ctx.orgState.Active_Bot_Api_Name__c.equalsIgnoreCase(policy.Target_Bot_Api_Name__c));
        return matchesOrgState ? ctx.orgState.Last_Bot_Version_Id__c : null;
    }

    private static void applyUsageCounters(
        FinOpsCommandController.AgentCircuitCard card,
        FinOps_Budget_Policy__mdt policy,
        FinOpsGuardrailService.CacheReadResult stateRead
    ) {
        Boolean hasLiveState = (stateRead != null && stateRead.state != null);
        FinOpsGuardrailService.CounterState st = hasLiveState
            ? stateRead.state
            : new FinOpsGuardrailService.CounterState('', '');

        card.isTripped = (st.isTripped == true);
        card.trippedReason = st.trippedReason;
        card.trippedAt = st.trippedAt;
        card.hourlyActionsUsed = (st.hourlyActions == null) ? 0 : st.hourlyActions;
        card.hourlyActionCap = (policy.Hourly_Action_Cap__c == null) ? 0 : policy.Hourly_Action_Cap__c.intValue();
        card.hourlyUtilizationPct = computePct(
            Decimal.valueOf(card.hourlyActionsUsed),
            Decimal.valueOf(card.hourlyActionCap)
        );
        card.dailyCreditsUsed = (st.dailyCredits == null) ? 0 : st.dailyCredits.setScale(2);
        card.dailyCreditCap = (policy.Daily_Credit_Cap__c == null) ? 0 : policy.Daily_Credit_Cap__c.setScale(2);
        card.dailyUtilizationPct = computePct(card.dailyCreditsUsed, card.dailyCreditCap);
    }

    private static Decimal computePct(Decimal used, Decimal cap) {
        return (cap > 0) ? ((used / cap) * 100).setScale(2) : 0;
    }
}

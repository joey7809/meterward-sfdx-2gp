/**
 * @description Internal helper for FinOpsCommandController owning Agent Circuit Breaker card assembly,
 *              1-click Emergency Kill Switch request validation/dispatch (reporting honest REQUESTED
 *              async state pending BotVersion.Status confirmation — MW-23), and circuit breaker reset.
 *              Strictly enforces 'with sharing', FinOps_Guard_Emergency_Kill permission, and
 *              re-verification of Is_Allowlisted__c before every kill-switch request (MW-06, MW-22).
 */
public with sharing class FinOpsCommandCircuitHelper {

    public static final String STATUS_REQUESTED = 'REQUESTED';
    public static final String CONFIRMATION_PENDING = 'PENDING_BOTVERSION_CONFIRMATION';
    public static final String STATUS_LOCAL_RESET = 'LOCAL_RESET_COMPLETED';
    public static final String CONFIRMATION_RESET_SEPARATE = 'BOT_REACTIVATION_SEPARATE';

    private class CardBuildContext {
        public Boolean canManage;
        public FinOps_Circuit_State__c orgState;
        public Map<String, Id> liveBotVersionIds;
    }

    /**
     * @description Builds top-level FinOpsAgentCircuitCardDto cards for all active policies.
     * @return List of FinOpsAgentCircuitCardDto populated with live cache/fallback telemetry.
     */
    public static List<FinOpsAgentCircuitCardDto> buildAgentCircuitCards() {
        List<FinOpsAgentCircuitCardDto> cards = new List<FinOpsAgentCircuitCardDto>();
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
     * @description Re-verifies FinOps_Guard_Emergency_Kill and Is_Allowlisted__c before flagging Layer 1
     *              and queueing Layer 2 async BotVersion deactivation. Reports REQUESTED honestly
     *              rather than claiming synchronous execution completion before BotVersion confirmation.
     * @param botApiName   Target Bot API Name.
     * @param botVersionId Optional 18-char BotVersion Id.
     * @param reason       Operator incident justification.
     * @return FinOpsCircuitActionDto reporting REQUESTED (Async Queued — Pending BotVersion Confirmation).
     */
    public static FinOpsCircuitActionDto executeEmergencyKillSwitch(
        String botApiName,
        String botVersionId,
        String reason
    ) {
        Long startedAt = System.currentTimeMillis();
        validateKillSwitchRequest(botApiName);

        String trimmedBot = botApiName.trim();
        String corrId = FinOpsGuardrailService.tripCircuitManually(trimmedBot, botVersionId, reason);
        FinOpsCircuitActionDto res = new FinOpsCircuitActionDto();
        res.success = true;
        res.botApiName = trimmedBot;
        res.botVersionId = botVersionId;
        res.status = STATUS_REQUESTED;
        res.confirmationState = CONFIRMATION_PENDING;
        res.message = 'REQUESTED (Async Queued — Pending BotVersion Confirmation). '
            + 'Layer 1 inline circuit flagged; confirm BotVersion.Status in audit logs once AgentKillSwitchQueueable completes.';
        res.correlationId = corrId;
        res.latencyMs = System.currentTimeMillis() - startedAt;
        return res;
    }

    /**
     * @description Validates privileges and resets Layer 1 cache and Custom Setting circuit state.
     * @param botApiName    Target Bot API Name.
     * @param justification Operator audit justification.
     * @return FinOpsCircuitActionDto confirming local Layer 1 circuit reset.
     */
    public static FinOpsCircuitActionDto executeCircuitReset(String botApiName, String justification) {
        Long startedAt = System.currentTimeMillis();
        assertControlPermission(botApiName, 'reset circuit breaker');

        String trimmedBot = botApiName.trim();
        String corrId = FinOpsGuardrailService.resetCircuit(trimmedBot, justification);
        FinOpsCircuitActionDto res = new FinOpsCircuitActionDto();
        res.success = true;
        res.botApiName = trimmedBot;
        res.status = STATUS_LOCAL_RESET;
        res.confirmationState = CONFIRMATION_RESET_SEPARATE;
        res.message = 'Local Layer 1 circuit breaker reset. BotVersion reactivation remains a separate manual step in Agentforce Builder.';
        res.correlationId = corrId;
        res.latencyMs = System.currentTimeMillis() - startedAt;
        return res;
    }

    private static void validateKillSwitchRequest(String botApiName) {
        assertControlPermission(botApiName, 'request the Emergency Kill Switch');
        String trimmed = botApiName.trim();
        Boolean allowlisted = FinOpsGuardrailService.isBotAllowlisted(trimmed);
        for (FinOps_Budget_Policy__mdt policy : FinOpsGuardrailService.getAllPolicies()) {
            if (policy.Is_Active__c != false
                && policy.Is_Allowlisted__c == true
                && trimmed.equalsIgnoreCase(policy.Target_Bot_Api_Name__c)) {
                allowlisted = true;
            }
        }
        if (allowlisted) {
            throw FinOpsCommandFinanceHelper.newAuraException(
                'Action blocked: ' + trimmed
                + ' is marked Is_Allowlisted__c = true. Remove Allowlist status in Custom Metadata before requesting kill-switch.'
            );
        }
    }

    private static void assertControlPermission(String botApiName, String actionLabel) {
        if (!FinOpsGuardrailService.hasEmergencyKillPermission()) {
            throw FinOpsCommandFinanceHelper.newAuraException(
                'Access denied: FinOps_Guard_Emergency_Kill permission required.'
            );
        }
        if (String.isBlank(botApiName)) {
            throw FinOpsCommandFinanceHelper.newAuraException(
                'Bot API Name is required to ' + actionLabel + '.'
            );
        }
    }

    private static Set<String> collectActiveBotNames(List<FinOps_Budget_Policy__mdt> policies) {
        Set<String> activeBotNames = new Set<String>();
        for (FinOps_Budget_Policy__mdt policy : policies) {
            if (policy.Is_Active__c != false && String.isNotBlank(policy.Target_Bot_Api_Name__c)) {
                activeBotNames.add(policy.Target_Bot_Api_Name__c.trim());
            }
        }
        return activeBotNames;
    }

    private static FinOpsAgentCircuitCardDto buildCard(
        FinOps_Budget_Policy__mdt policy,
        CardBuildContext ctx
    ) {
        FinOpsGuardrailService.CacheReadResult stateRead =
            FinOpsGuardrailService.inspectCounterState(policy.Target_Bot_Api_Name__c);

        FinOpsAgentCircuitCardDto card = new FinOpsAgentCircuitCardDto();
        card.policyDeveloperName = policy.DeveloperName;
        card.botApiName = policy.Target_Bot_Api_Name__c;
        card.botVersionId = resolveBotVersionId(policy, ctx);
        card.departmentCostCenter = policy.Department_Cost_Center__c;
        card.actionMode = String.isBlank(policy.Action_Mode__c) ? 'MONITOR_ONLY' : policy.Action_Mode__c;
        card.autoKillEnabled = (policy.Auto_Kill_Enabled__c == true);
        card.isAllowlisted = (policy.Is_Allowlisted__c == true);
        Integer rawRetention = policy.Retention_Days__c == null ? 0 : policy.Retention_Days__c.intValue();
        card.retentionDays = Math.max(FinOpsStorageRetentionBatch.MIN_INFO_RETENTION_DAYS, rawRetention);
        applyUsageCounters(card, policy, stateRead);
        card.inlineLatencyBadge = 'Inline Guardrail (Measure in Org)';
        card.deactivationLatencyBadge = 'Async BotVersion Queue (Pending Confirmation)';
        card.cacheSource = stateRead == null ? 'CUSTOM_SETTING_FALLBACK' : stateRead.source;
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
        Boolean matchesOrg = (ctx.orgState != null
            && policy.Target_Bot_Api_Name__c != null
            && policy.Target_Bot_Api_Name__c.equalsIgnoreCase(ctx.orgState.Active_Bot_Api_Name__c));
        return matchesOrg ? ctx.orgState.Last_Bot_Version_Id__c : null;
    }

    private static void applyUsageCounters(
        FinOpsAgentCircuitCardDto card,
        FinOps_Budget_Policy__mdt policy,
        FinOpsGuardrailService.CacheReadResult stateRead
    ) {
        FinOpsGuardrailService.CounterState st = (stateRead != null && stateRead.state != null)
            ? stateRead.state
            : new FinOpsGuardrailService.CounterState('', '');

        card.isTripped = (st.isTripped == true);
        card.trippedReason = st.trippedReason;
        card.trippedAt = st.trippedAt;
        card.hourlyActionsUsed = st.hourlyActions == null ? 0 : st.hourlyActions;
        card.hourlyActionCap = policy.Hourly_Action_Cap__c == null ? 0 : policy.Hourly_Action_Cap__c.intValue();
        card.hourlyUtilizationPct = card.hourlyActionCap > 0
            ? ((Decimal.valueOf(card.hourlyActionsUsed) / Decimal.valueOf(card.hourlyActionCap)) * 100).setScale(2)
            : 0;
        card.dailyCreditsUsed = st.dailyCredits == null ? 0 : st.dailyCredits.setScale(2);
        card.dailyCreditCap = policy.Daily_Credit_Cap__c == null ? 0 : policy.Daily_Credit_Cap__c.setScale(2);
        card.dailyUtilizationPct = card.dailyCreditCap > 0
            ? ((card.dailyCreditsUsed / card.dailyCreditCap) * 100).setScale(2)
            : 0;
    }
}

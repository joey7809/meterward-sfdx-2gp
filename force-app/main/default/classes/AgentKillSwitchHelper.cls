/**
 * @description Supporting helper for AgentKillSwitchQueueable providing structured
 *              FinOps_Audit_Log__c construction and bot-scoped Hierarchy Custom Setting
 *              circuit state persistence under strict with sharing and USER_MODE.
 */
public with sharing class AgentKillSwitchHelper {

    /**
     * @description Parameter object capturing event-specific fields for a Layer 2 audit log entry.
     */
    public class AuditLogSpec {
        public String botName;
        public String eventType;
        public String severity;
        public String actionTaken;
        public String reasonDetail;
        public Long latencyMs;
    }

    /**
     * @description Builds a Layer 2 audit log representing a verified ConnectApi deactivation outcome.
     * @param req     Originating kill-switch request.
     * @param botName Normalized bot API name.
     * @param outcome Result returned by IBotActivationGateway.deactivateBotVersion.
     * @return Populated FinOps_Audit_Log__c record ready for bulk insert.
     */
    public static FinOps_Audit_Log__c buildDeactivationOutcomeLog(
        AgentKillSwitchQueueable.KillSwitchRequest req,
        String botName,
        BotActivationResult outcome
    ) {
        AuditLogSpec spec = new AuditLogSpec();
        spec.botName = botName;
        spec.severity = 'CRITICAL';
        if (outcome != null && outcome.success == true) {
            Boolean alreadyOff = 'ALREADY_INACTIVE'.equalsIgnoreCase(outcome.transitionState);
            spec.eventType = 'BOT_DEACTIVATED';
            spec.actionTaken = alreadyOff
                ? 'Layer 2 Kill Switch confirmed BotVersion was already InActive.'
                : 'Layer 2 Kill Switch verified BotVersion transitioned to InActive.';
            spec.reasonDetail = 'Trigger reason: ' + req.tripReason
                + ' | Transition: ' + outcome.transitionState
                + ' | Observed Status: ' + outcome.previousStatus + ' -> ' + outcome.newStatus;
            spec.latencyMs = outcome.latencyMs;
        } else {
            String errMsg = (outcome == null || String.isBlank(outcome.errorMessage))
                ? 'Unknown ConnectApi BotVersionActivation failure.'
                : outcome.errorMessage;
            spec.eventType = 'BOT_DEACTIVATION_FAILED';
            spec.actionTaken = 'Layer 2 ConnectApi deactivation failed; Layer 1 durable block remains active.';
            spec.reasonDetail = 'Transition: ' + (outcome == null ? 'FAILED' : outcome.transitionState)
                + ' | Gateway error: ' + errMsg + ' | Trigger reason: ' + req.tripReason;
            spec.latencyMs = outcome == null ? 0 : outcome.latencyMs;
        }
        return buildAuditLog(req, spec);
    }

    /**
     * @description Constructs a normalized Layer 2 FinOps_Audit_Log__c record from a request and spec.
     * @param req  Originating kill-switch request.
     * @param spec Event classification and message specification.
     * @return Populated FinOps_Audit_Log__c record.
     */
    public static FinOps_Audit_Log__c buildAuditLog(
        AgentKillSwitchQueueable.KillSwitchRequest req,
        AuditLogSpec spec
    ) {
        return new FinOps_Audit_Log__c(
            Bot_Api_Name__c = spec.botName,
            Bot_Version_Id__c = truncateOrNull(req.botVersionId, 18),
            Event_Type__c = spec.eventType,
            Severity__c = spec.severity,
            Action_Taken__c = truncateOrNull(spec.actionTaken, 255),
            Reason_Detail__c = truncateOrNull(spec.reasonDetail, 32000),
            Credits_Observed__c = req.observedCredits,
            Credit_Cap__c = req.creditCap,
            Execution_Layer__c = 'LAYER_2_KILL_SWITCH',
            Environment_Type__c = FinOpsGuardrailService.isSandboxOrg() ? 'SANDBOX' : 'PRODUCTION',
            Latency_Ms__c = spec.latencyMs == null ? 0 : spec.latencyMs,
            Correlation_Id__c = req.correlationId,
            Actor_User_Id__c = req.triggeredByUserId == null ? UserInfo.getUserId() : req.triggeredByUserId,
            Occurred_At__c = req.trippedAt == null ? Datetime.now() : req.trippedAt
        );
    }

    /**
     * @description Persists fallback Hierarchy Custom Setting state for verified tripped requests only.
     * @param req Most recent verified tripped kill-switch request in the batch.
     */
    public static void persistCircuitStateSnapshot(AgentKillSwitchQueueable.KillSwitchRequest req) {
        FinOps_Circuit_State__c orgDefault = FinOps_Circuit_State__c.getOrgDefaults();
        Boolean isNew = (orgDefault == null || orgDefault.Id == null);
        if (isNew && Schema.sObjectType.FinOps_Circuit_State__c.isCreateable()) {
            FinOps_Circuit_State__c freshState = new FinOps_Circuit_State__c(
                SetupOwnerId = UserInfo.getOrganizationId()
            );
            populateCircuitState(freshState, req);
            SObjectAccessDecision decision = Security.stripInaccessible(
                AccessType.CREATABLE,
                new List<FinOps_Circuit_State__c>{ freshState }
            );
            Database.insert(decision.getRecords(), false, AccessLevel.USER_MODE);
        } else if (!isNew && Schema.sObjectType.FinOps_Circuit_State__c.isUpdateable()) {
            populateCircuitState(orgDefault, req);
            SObjectAccessDecision decision = Security.stripInaccessible(
                AccessType.UPDATABLE,
                new List<FinOps_Circuit_State__c>{ orgDefault }
            );
            Database.update(decision.getRecords(), false, AccessLevel.USER_MODE);
        }
    }

    private static void populateCircuitState(
        FinOps_Circuit_State__c targetState,
        AgentKillSwitchQueueable.KillSwitchRequest req
    ) {
        targetState.Is_Tripped__c = true;
        targetState.Tripped_Reason__c = String.isBlank(req.tripReason)
            ? 'Layer 2 auto-kill engaged.'
            : req.tripReason.left(255);
        targetState.Tripped_At__c = req.trippedAt == null ? Datetime.now() : req.trippedAt;
        targetState.Last_Bot_Version_Id__c = truncateOrNull(req.botVersionId, 18);
        targetState.Daily_Credits_Snapshot__c = req.observedCredits == null ? 0 : req.observedCredits;
        targetState.Active_Bot_Api_Name__c = truncateOrNull(req.botApiName, 80);
    }

    private static String truncateOrNull(String rawValue, Integer maxLength) {
        return String.isBlank(rawValue) ? null : rawValue.left(maxLength);
    }
}

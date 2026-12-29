/**
 * @description Layer 2 Asynchronous Circuit-Breaker Kill Switch (~1-3s latency).
 *              Invoked from FinOpsCircuitTripTrigger (after insert on FinOps_Circuit_Trip__e)
 *              in an isolated transaction to completely eliminate MIXED_DML_OPERATION errors.
 *
 *              Security & Governance:
 *              - Runs strictly 'with sharing'.
 *              - Verifies native Salesforce 'Manage Bots' permission before executing
 *                ConnectApi.BotVersionActivation.updateVersionStatus(..., InActive, null).
 *              - Abstracts ConnectApi behind injectable IBotActivationGateway for deterministic testing.
 *              - Persists FinOps_Audit_Log__c and FinOps_Circuit_State__c in bulk outside loops
 *                using Security.stripInaccessible and AccessLevel.USER_MODE.
 */
public with sharing class AgentKillSwitchQueueable implements Queueable, System.Finalizer {

    @TestVisible
    private static IBotActivationGateway testGatewayOverride;

    private final List<KillSwitchRequest> requests;
    private final IBotActivationGateway gateway;

    /**
     * @description Immutable-style request payload passed from Platform Event or manual UI action.
     */
    public class KillSwitchRequest {
        public String botApiName;
        public String botVersionId;
        public String policyDeveloperName;
        public String tripReason;
        public String actionMode;
        public Boolean autoKillRequested;
        public Decimal observedCredits;
        public Decimal creditCap;
        public String correlationId;
        public Id triggeredByUserId;
        public Datetime trippedAt;
    }

    private class ExecutionContext {
        public Boolean hasManageBots;
        public Map<String, Id> resolvedBotVersions;
    }

    /**
     * @description Default production constructor using ConnectApiBotActivationGateway.
     * @param killRequests Deduplicated list of Layer 2 deactivation requests.
     */
    public AgentKillSwitchQueueable(List<KillSwitchRequest> killRequests) {
        this(killRequests, resolveDefaultGateway());
    }

    /**
     * @description Dependency-injection constructor for unit tests and custom gateway adapters.
     * @param killRequests Deduplicated list of Layer 2 deactivation requests.
     * @param botGateway   IBotActivationGateway implementation.
     */
    public AgentKillSwitchQueueable(List<KillSwitchRequest> killRequests, IBotActivationGateway botGateway) {
        this.requests = (killRequests == null) ? new List<KillSwitchRequest>() : killRequests;
        this.gateway = (botGateway == null) ? resolveDefaultGateway() : botGateway;
    }

    /**
     * @description Transaction Finalizer safeguarding Layer 2 kill-switch execution against unhandled async failures.
     * @param fCtx Salesforce FinalizerContext.
     */
    public void execute(System.FinalizerContext fCtx) {
        if (fCtx == null
            || fCtx.getResult() != ParentJobResult.UNHANDLED_EXCEPTION
            || !Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
            return;
        }
        String errMsg = fCtx.getException() != null ? fCtx.getException().getMessage() : 'Unhandled async failure';
        FinOps_Audit_Log__c errLog = new FinOps_Audit_Log__c(
            Bot_Api_Name__c = 'LAYER2_FINALIZER',
            Event_Type__c = 'BOT_DEACTIVATION_FAILED',
            Severity__c = 'CRITICAL',
            Action_Taken__c = 'Layer 2 Queueable Finalizer captured unhandled exception.',
            Reason_Detail__c = String.isBlank(errMsg) ? 'Unknown exception' : errMsg.left(1000),
            Execution_Layer__c = 'LAYER_2_KILL_SWITCH',
            Environment_Type__c = FinOpsGuardrailService.isSandboxOrg() ? 'SANDBOX' : 'PRODUCTION',
            Pulse_Count__c = 1,
            Latency_Ms__c = 0,
            Actor_User_Id__c = UserInfo.getUserId(),
            Occurred_At__c = Datetime.now()
        );
        insertAuditLogs(new List<FinOps_Audit_Log__c>{ errLog });
    }

    /**
     * @description Executes Layer 2 BotVersion deactivation in bulk, enforcing Manage Bots permission
     *              and writing structured FinOps_Audit_Log__c records outside the loop.
     * @param context Salesforce QueueableContext.
     */
    public void execute(QueueableContext context) {
        System.attachFinalizer(this);
        if (this.requests.isEmpty()) {
            return;
        }

        ExecutionContext execCtx = new ExecutionContext();
        execCtx.hasManageBots = this.gateway.hasManageBotsPermission(UserInfo.getUserId());
        execCtx.resolvedBotVersions = AgentKillSwitchHelper.resolveMissingBotVersions(this.requests);

        List<FinOps_Audit_Log__c> auditLogsToInsert = new List<FinOps_Audit_Log__c>();
        KillSwitchRequest lastTrippedRequest = null;

        for (KillSwitchRequest req : this.requests) {
            if (req == null) {
                continue;
            }
            lastTrippedRequest = req;
            auditLogsToInsert.add(processRequest(req, execCtx));
        }

        insertAuditLogs(auditLogsToInsert);
        if (lastTrippedRequest != null) {
            AgentKillSwitchHelper.persistCircuitStateSnapshot(lastTrippedRequest);
        }
    }

    private FinOps_Audit_Log__c processRequest(KillSwitchRequest req, ExecutionContext execCtx) {
        String botName = String.isBlank(req.botApiName) ? 'UNSPECIFIED_BOT' : req.botApiName.left(80);
        Id parsedVersionId = AgentKillSwitchHelper.resolveBotVersionId(req, execCtx.resolvedBotVersions);

        if (req.autoKillRequested != true) {
            AgentKillSwitchHelper.AuditLogSpec spec = new AgentKillSwitchHelper.AuditLogSpec();
            spec.botName = botName;
            spec.eventType = 'CIRCUIT_TRIPPED';
            spec.severity = 'WARNING';
            spec.actionTaken = 'Layer 1 circuit tripped; Layer 2 auto-kill disabled by policy.';
            spec.reasonDetail = req.tripReason;
            spec.latencyMs = 0;
            return AgentKillSwitchHelper.buildAuditLog(req, spec);
        }

        if (!execCtx.hasManageBots) {
            AgentKillSwitchHelper.AuditLogSpec spec = new AgentKillSwitchHelper.AuditLogSpec();
            spec.botName = botName;
            spec.eventType = 'BOT_DEACTIVATION_SKIPPED';
            spec.severity = 'CRITICAL';
            spec.actionTaken = 'Layer 2 deactivation skipped: running user lacks native Salesforce Manage Bots permission.';
            spec.reasonDetail = 'Assign Manage Bots permission to the FinOps automation/admin user. Original trigger: ' + req.tripReason;
            spec.latencyMs = 0;
            return AgentKillSwitchHelper.buildAuditLog(req, spec);
        }

        if (parsedVersionId == null) {
            AgentKillSwitchHelper.AuditLogSpec spec = new AgentKillSwitchHelper.AuditLogSpec();
            spec.botName = botName;
            spec.eventType = 'BOT_DEACTIVATION_SKIPPED';
            spec.severity = 'WARNING';
            spec.actionTaken = 'Layer 2 deactivation skipped: valid 18-character BotVersion Id was not supplied.';
            spec.reasonDetail = 'Layer 1 hard stop remains enforced in Platform Cache. Original trigger: ' + req.tripReason;
            spec.latencyMs = 0;
            return AgentKillSwitchHelper.buildAuditLog(req, spec);
        }

        BotActivationResult activationOutcome = this.gateway.deactivateBotVersion(parsedVersionId, botName);
        return AgentKillSwitchHelper.buildDeactivationOutcomeLog(req, botName, activationOutcome);
    }

    private static void insertAuditLogs(List<FinOps_Audit_Log__c> auditLogs) {
        if (auditLogs.isEmpty() || !Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
            return;
        }
        SObjectAccessDecision logDecision = Security.stripInaccessible(
            AccessType.CREATABLE,
            auditLogs
        );
        Database.insert(logDecision.getRecords(), false, AccessLevel.USER_MODE);
    }

    private static IBotActivationGateway resolveDefaultGateway() {
        if (Test.isRunningTest() && testGatewayOverride != null) {
            return testGatewayOverride;
        }
        return new ConnectApiBotActivationGateway();
    }
}

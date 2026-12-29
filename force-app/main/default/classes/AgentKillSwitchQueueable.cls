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
        if (fCtx != null && fCtx.getResult() == ParentJobResult.UNHANDLED_EXCEPTION
            && Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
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
            SObjectAccessDecision dec = Security.stripInaccessible(
                AccessType.CREATABLE,
                new List<FinOps_Audit_Log__c>{ errLog }
            );
            Database.insert(dec.getRecords(), false, AccessLevel.USER_MODE);
        }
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

        Id runningUserId = UserInfo.getUserId();
        Boolean hasManageBots = this.gateway.hasManageBotsPermission(runningUserId);

        // Bulk-resolve missing BotVersion Ids before the loop (zero SOQL inside loop)
        Set<String> botsNeedingVersionLookup = new Set<String>();
        for (KillSwitchRequest r : this.requests) {
            if (r != null && String.isNotBlank(r.botApiName) && tryParseSalesforceId(r.botVersionId) == null) {
                botsNeedingVersionLookup.add(r.botApiName.trim());
            }
        }
        Map<String, Id> resolvedBotVersions = FinOpsGuardrailService.resolveActiveBotVersions(botsNeedingVersionLookup);

        List<FinOps_Audit_Log__c> auditLogsToInsert = new List<FinOps_Audit_Log__c>();
        KillSwitchRequest lastTrippedRequest = null;

        for (KillSwitchRequest req : this.requests) {
            if (req == null) {
                continue;
            }
            Datetime eventTime = req.trippedAt == null ? Datetime.now() : req.trippedAt;
            String botName = String.isBlank(req.botApiName) ? 'UNSPECIFIED_BOT' : req.botApiName.left(80);
            Id parsedVersionId = tryParseSalesforceId(req.botVersionId);
            if (parsedVersionId == null && resolvedBotVersions.containsKey(botName.toLowerCase())) {
                parsedVersionId = resolvedBotVersions.get(botName.toLowerCase());
                req.botVersionId = String.valueOf(parsedVersionId);
            }
            lastTrippedRequest = req;

            if (req.autoKillRequested != true) {
                auditLogsToInsert.add(buildAuditLog(
                    req,
                    botName,
                    'CIRCUIT_TRIPPED',
                    'WARNING',
                    'Layer 1 circuit tripped; Layer 2 auto-kill disabled by policy.',
                    req.tripReason,
                    0,
                    eventTime
                ));
                continue;
            }

            if (!hasManageBots) {
                auditLogsToInsert.add(buildAuditLog(
                    req,
                    botName,
                    'BOT_DEACTIVATION_SKIPPED',
                    'CRITICAL',
                    'Layer 2 deactivation skipped: running user lacks native Salesforce Manage Bots permission.',
                    'Assign Manage Bots permission to the FinOps automation/admin user. Original trigger: ' + req.tripReason,
                    0,
                    eventTime
                ));
                continue;
            }

            if (parsedVersionId == null) {
                auditLogsToInsert.add(buildAuditLog(
                    req,
                    botName,
                    'BOT_DEACTIVATION_SKIPPED',
                    'WARNING',
                    'Layer 2 deactivation skipped: valid 18-character BotVersion Id was not supplied.',
                    'Layer 1 hard stop remains enforced in Platform Cache. Original trigger: ' + req.tripReason,
                    0,
                    eventTime
                ));
                continue;
            }

            BotActivationResult activationOutcome = this.gateway.deactivateBotVersion(parsedVersionId, botName);
            if (activationOutcome != null && activationOutcome.success == true) {
                auditLogsToInsert.add(buildAuditLog(
                    req,
                    botName,
                    'BOT_DEACTIVATED',
                    'CRITICAL',
                    'Layer 2 Kill Switch succeeded: BotVersion transitioned to InActive.',
                    'Trigger reason: ' + req.tripReason + ' | Status: ' + activationOutcome.previousStatus + ' -> ' + activationOutcome.newStatus,
                    activationOutcome.latencyMs,
                    eventTime
                ));
            } else {
                String errMsg = (activationOutcome == null || String.isBlank(activationOutcome.errorMessage))
                    ? 'Unknown ConnectApi BotVersionActivation failure.'
                    : activationOutcome.errorMessage;
                auditLogsToInsert.add(buildAuditLog(
                    req,
                    botName,
                    'BOT_DEACTIVATION_FAILED',
                    'CRITICAL',
                    'Layer 2 ConnectApi deactivation failed; Layer 1 inline block remains active.',
                    'Gateway error: ' + errMsg + ' | Trigger reason: ' + req.tripReason,
                    activationOutcome == null ? 0 : activationOutcome.latencyMs,
                    eventTime
                ));
            }
        }

        // Single bulk DML insert outside the loop with CRUD/FLS stripping and USER_MODE
        if (!auditLogsToInsert.isEmpty() && Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
            SObjectAccessDecision logDecision = Security.stripInaccessible(
                AccessType.CREATABLE,
                auditLogsToInsert
            );
            Database.insert(logDecision.getRecords(), false, AccessLevel.USER_MODE);
        }

        // Persist fallback Hierarchy Custom Setting state for resilience against cache eviction on any trip
        if (lastTrippedRequest != null) {
            persistCircuitStateSnapshot(lastTrippedRequest);
        }
    }

    private static void persistCircuitStateSnapshot(KillSwitchRequest req) {
        FinOps_Circuit_State__c orgDefault = FinOps_Circuit_State__c.getOrgDefaults();
        Boolean isNew = (orgDefault == null || orgDefault.Id == null);

        if (isNew && Schema.sObjectType.FinOps_Circuit_State__c.isCreateable()) {
            FinOps_Circuit_State__c freshState = new FinOps_Circuit_State__c(
                SetupOwnerId = UserInfo.getOrganizationId(),
                Is_Tripped__c = true,
                Tripped_Reason__c = String.isBlank(req.tripReason) ? 'Layer 2 auto-kill engaged.' : req.tripReason.left(255),
                Tripped_At__c = req.trippedAt == null ? Datetime.now() : req.trippedAt,
                Last_Bot_Version_Id__c = String.isBlank(req.botVersionId) ? null : req.botVersionId.left(18),
                Daily_Credits_Snapshot__c = req.observedCredits == null ? 0 : req.observedCredits,
                Active_Bot_Api_Name__c = String.isBlank(req.botApiName) ? null : req.botApiName.left(80)
            );
            SObjectAccessDecision decision = Security.stripInaccessible(
                AccessType.CREATABLE,
                new List<FinOps_Circuit_State__c>{ freshState }
            );
            Database.insert(decision.getRecords(), false, AccessLevel.USER_MODE);
        } else if (!isNew && Schema.sObjectType.FinOps_Circuit_State__c.isUpdateable()) {
            orgDefault.Is_Tripped__c = true;
            orgDefault.Tripped_Reason__c = String.isBlank(req.tripReason) ? 'Layer 2 auto-kill engaged.' : req.tripReason.left(255);
            orgDefault.Tripped_At__c = req.trippedAt == null ? Datetime.now() : req.trippedAt;
            orgDefault.Last_Bot_Version_Id__c = String.isBlank(req.botVersionId) ? null : req.botVersionId.left(18);
            orgDefault.Daily_Credits_Snapshot__c = req.observedCredits == null ? 0 : req.observedCredits;
            orgDefault.Active_Bot_Api_Name__c = String.isBlank(req.botApiName) ? null : req.botApiName.left(80);
            SObjectAccessDecision decision = Security.stripInaccessible(
                AccessType.UPDATABLE,
                new List<FinOps_Circuit_State__c>{ orgDefault }
            );
            Database.update(decision.getRecords(), false, AccessLevel.USER_MODE);
        }
    }

    private static FinOps_Audit_Log__c buildAuditLog(
        KillSwitchRequest req,
        String botName,
        String eventType,
        String severity,
        String actionTaken,
        String reasonDetail,
        Long latencyMs,
        Datetime occurredAt
    ) {
        return new FinOps_Audit_Log__c(
            Bot_Api_Name__c = botName,
            Bot_Version_Id__c = String.isBlank(req.botVersionId) ? null : req.botVersionId.left(18),
            Event_Type__c = eventType,
            Severity__c = severity,
            Action_Taken__c = String.isBlank(actionTaken) ? null : actionTaken.left(255),
            Reason_Detail__c = String.isBlank(reasonDetail) ? null : reasonDetail.left(32000),
            Credits_Observed__c = req.observedCredits,
            Credit_Cap__c = req.creditCap,
            Execution_Layer__c = 'LAYER_2_KILL_SWITCH',
            Latency_Ms__c = latencyMs == null ? 0 : latencyMs,
            Correlation_Id__c = req.correlationId,
            Actor_User_Id__c = req.triggeredByUserId == null ? UserInfo.getUserId() : req.triggeredByUserId,
            Occurred_At__c = occurredAt
        );
    }

    private static Id tryParseSalesforceId(String rawId) {
        if (String.isBlank(rawId)) {
            return null;
        }
        try {
            return Id.valueOf(rawId.trim());
        } catch (Exception ex) {
            return null;
        }
    }

    private static IBotActivationGateway resolveDefaultGateway() {
        if (Test.isRunningTest() && testGatewayOverride != null) {
            return testGatewayOverride;
        }
        return new ConnectApiBotActivationGateway();
    }
}

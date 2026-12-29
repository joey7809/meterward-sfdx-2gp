/**
 * @description Bulkified handler for FinOps_Circuit_Trip__e Platform Events.
 *              Deduplicates concurrent circuit trips by Bot API Name + BotVersion Id and enqueues
 *              a single AgentKillSwitchQueueable job (which independently re-verifies freshness,
 *              policy, breach/authority, and BotVersion identity). When the Queueable governor
 *              limit is exhausted, writes explicit DEFERRED_QUEUEABLE_LIMIT audit logs instead
 *              of silently dropping deactivation requests.
 */
public with sharing class FinOpsCircuitTripTriggerHandler {

    @TestVisible
    private static Boolean testForceQueueableLimitExhausted = false;

    /**
     * @description Handles after-insert Platform Event batch from FinOpsCircuitTripTrigger.
     * @param events Delivered FinOps_Circuit_Trip__e Platform Event records.
     */
    public static void handleAfterInsert(List<FinOps_Circuit_Trip__e> events) {
        if (events == null || events.isEmpty()) {
            return;
        }

        Map<String, AgentKillSwitchQueueable.KillSwitchRequest> deduplicatedRequests =
            new Map<String, AgentKillSwitchQueueable.KillSwitchRequest>();

        for (FinOps_Circuit_Trip__e evt : events) {
            String botKey = buildDedupeKey(evt);
            if (!deduplicatedRequests.containsKey(botKey)) {
                deduplicatedRequests.put(botKey, toKillSwitchRequest(evt));
            }
        }

        if (!deduplicatedRequests.isEmpty()) {
            Boolean queueableAvailable = Limits.getQueueableJobs() < Limits.getLimitQueueableJobs()
                && !(Test.isRunningTest() && testForceQueueableLimitExhausted == true);
            if (queueableAvailable) {
                System.enqueueJob(new AgentKillSwitchQueueable(deduplicatedRequests.values()));
            } else {
                logDeferredQueueableLimit(deduplicatedRequests.values());
            }
        }

        FinOpsAlertDispatcher.notifyTrips(events);
    }

    private static void logDeferredQueueableLimit(List<AgentKillSwitchQueueable.KillSwitchRequest> deferred) {
        if (deferred.isEmpty() || !Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
            return;
        }
        List<FinOps_Audit_Log__c> logs = new List<FinOps_Audit_Log__c>();
        for (AgentKillSwitchQueueable.KillSwitchRequest req : deferred) {
            AgentKillSwitchHelper.AuditLogSpec spec = new AgentKillSwitchHelper.AuditLogSpec();
            spec.botName = String.isBlank(req.botApiName) ? 'UNSPECIFIED_BOT' : req.botApiName.left(80);
            spec.eventType = 'BOT_DEACTIVATION_SKIPPED';
            spec.severity = 'CRITICAL';
            spec.actionTaken = 'DEFERRED_QUEUEABLE_LIMIT: Queueable governor limit exhausted; Layer 2 deactivation deferred.';
            spec.reasonDetail = '[DEFERRED_QUEUEABLE_LIMIT] Layer 1 durable block remains active. Original trigger: '
                + String.valueOf(req.tripReason);
            spec.latencyMs = 0;
            logs.add(AgentKillSwitchHelper.buildAuditLog(req, spec));
        }
        SObjectAccessDecision dec = Security.stripInaccessible(AccessType.CREATABLE, logs);
        Database.insert(dec.getRecords(), false, AccessLevel.USER_MODE);
    }

    private static String buildDedupeKey(FinOps_Circuit_Trip__e evt) {
        String botPart = String.isBlank(evt.Bot_Api_Name__c) ? 'UNKNOWN' : evt.Bot_Api_Name__c.trim().toLowerCase();
        String versionPart = String.isBlank(evt.Bot_Version_Id__c) ? 'NONE' : evt.Bot_Version_Id__c.trim();
        return botPart + '|' + versionPart;
    }

    private static AgentKillSwitchQueueable.KillSwitchRequest toKillSwitchRequest(FinOps_Circuit_Trip__e evt) {
        AgentKillSwitchQueueable.KillSwitchRequest req = new AgentKillSwitchQueueable.KillSwitchRequest();
        req.botApiName = evt.Bot_Api_Name__c;
        req.botVersionId = evt.Bot_Version_Id__c;
        req.policyDeveloperName = evt.Policy_Developer_Name__c;
        req.tripReason = evt.Trip_Reason__c;
        req.actionMode = evt.Action_Mode__c;
        req.autoKillRequested = (evt.Auto_Kill_Requested__c == true);
        req.observedCredits = evt.Observed_Credits__c;
        req.creditCap = evt.Credit_Cap__c;
        req.correlationId = evt.Correlation_Id__c;
        req.triggeredByUserId = tryParseId(evt.Triggered_By_User_Id__c);
        req.trippedAt = evt.Tripped_At__c;
        return req;
    }

    private static Id tryParseId(String raw) {
        if (String.isBlank(raw)) {
            return null;
        }
        try {
            return Id.valueOf(raw.trim());
        } catch (Exception ex) {
            return null;
        }
    }
}

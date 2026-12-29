/**
 * @description Bulkified handler for FinOps_Circuit_Trip__e Platform Events.
 *              Deduplicates concurrent circuit trips by Bot API Name + BotVersion Id and enqueues
 *              a single AgentKillSwitchQueueable job to guarantee zero MIXED_DML_OPERATION
 *              and respect Salesforce asynchronous queueable governor limits.
 */
public with sharing class FinOpsCircuitTripTriggerHandler {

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

        if (!deduplicatedRequests.isEmpty() && Limits.getQueueableJobs() < Limits.getLimitQueueableJobs()) {
            System.enqueueJob(new AgentKillSwitchQueueable(deduplicatedRequests.values()));
        }

        FinOpsAlertDispatcher.notifyTrips(events);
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
        req.autoKillRequested = (evt.Auto_Kill_Requested__c == true || evt.Action_Mode__c == 'HARD_STOP_AND_KILL');
        req.observedCredits = evt.Observed_Credits__c;
        req.creditCap = evt.Credit_Cap__c;
        req.correlationId = evt.Correlation_Id__c;
        req.triggeredByUserId = tryParseId(evt.Triggered_By_User_Id__c);
        req.trippedAt = evt.Tripped_At__c == null ? Datetime.now() : evt.Tripped_At__c;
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

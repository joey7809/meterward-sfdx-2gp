/**
 * @description Bulkified asynchronous subscriber for FinOps_Usage_Pulse__e Platform Events.
 *              Aggregates high-volume usage pulses per bot/cost-center/decision inside the event
 *              delivery batch and persists compact FinOps_Audit_Log__c records in one bulk DML
 *              to prevent UNABLE_TO_LOCK_ROW contention and storage bloat.
 */
public with sharing class FinOpsUsagePulseTriggerHandler {

    private class PulseAggregate {
        public String botApiName;
        public String costCenter;
        public String decision;
        public String environmentType;
        public Integer eventCount = 0;
        public Decimal totalCredits = 0;
        public Decimal totalCostUsd = 0;
        public Long maxLatencyMs = 0;
        public String lastCorrelationId;
        public String lastActorUserId;
        public Datetime latestOccurredAt;
    }

    /**
     * @description Aggregates delivered usage pulses and writes bulk audit summaries under USER_MODE.
     * @param pulses Delivered FinOps_Usage_Pulse__e Platform Event records.
     */
    public static void handleAfterInsert(List<FinOps_Usage_Pulse__e> pulses) {
        if (pulses == null || pulses.isEmpty()) {
            return;
        }
        if (!Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
            return;
        }

        Map<String, PulseAggregate> buckets = new Map<String, PulseAggregate>();
        for (FinOps_Usage_Pulse__e pulse : pulses) {
            String botName = String.isBlank(pulse.Bot_Api_Name__c) ? 'UNSPECIFIED_BOT' : pulse.Bot_Api_Name__c.trim();
            String costCenter = String.isBlank(pulse.Department_Cost_Center__c) ? 'UNASSIGNED' : pulse.Department_Cost_Center__c.trim();
            String decision = String.isBlank(pulse.Guard_Decision__c) ? 'ALLOWED' : pulse.Guard_Decision__c.trim();
            String envType = String.isBlank(pulse.Environment_Type__c) ? 'PRODUCTION' : pulse.Environment_Type__c.trim().toUpperCase();
            String bucketKey = botName + '|' + costCenter + '|' + decision + '|' + envType;

            PulseAggregate agg = buckets.get(bucketKey);
            if (agg == null) {
                agg = new PulseAggregate();
                agg.botApiName = botName;
                agg.costCenter = costCenter;
                agg.decision = decision;
                agg.environmentType = envType;
                buckets.put(bucketKey, agg);
            }
            agg.eventCount += 1;
            agg.totalCredits += (pulse.Credits_Consumed__c == null ? 0 : pulse.Credits_Consumed__c);
            agg.totalCostUsd += (pulse.Estimated_Cost_USD__c == null ? 0 : pulse.Estimated_Cost_USD__c);
            Long pulseLatency = pulse.Execution_Latency_Ms__c == null ? 0 : pulse.Execution_Latency_Ms__c.longValue();
            if (pulseLatency > agg.maxLatencyMs) {
                agg.maxLatencyMs = pulseLatency;
            }
            agg.lastCorrelationId = pulse.Correlation_Id__c;
            agg.lastActorUserId = pulse.Initiating_User_Id__c;
            agg.latestOccurredAt = pulse.Occurred_At__c == null ? Datetime.now() : pulse.Occurred_At__c;
        }

        List<FinOps_Audit_Log__c> logsToInsert = new List<FinOps_Audit_Log__c>();
        for (PulseAggregate agg : buckets.values()) {
            logsToInsert.add(new FinOps_Audit_Log__c(
                Bot_Api_Name__c = agg.botApiName.left(80),
                Event_Type__c = mapDecisionToEventType(agg.decision),
                Severity__c = mapDecisionToSeverity(agg.decision),
                Action_Taken__c = ('Aggregated ' + agg.eventCount + ' Layer 1 usage pulse(s): ' + agg.decision).left(255),
                Reason_Detail__c = 'Batch pulse rollup (' + agg.eventCount + ' actions, ' + agg.totalCredits.setScale(2) + ' credits, USD ' + agg.totalCostUsd.setScale(4) + ').',
                Credits_Observed__c = agg.totalCredits.setScale(4),
                Estimated_Cost_USD__c = agg.totalCostUsd.setScale(4),
                Department_Cost_Center__c = agg.costCenter.left(80),
                Execution_Layer__c = 'LAYER_1_INLINE_CACHE',
                Environment_Type__c = agg.environmentType.left(24),
                Pulse_Count__c = agg.eventCount,
                Latency_Ms__c = agg.maxLatencyMs,
                Correlation_Id__c = agg.lastCorrelationId,
                Actor_User_Id__c = agg.lastActorUserId,
                Occurred_At__c = agg.latestOccurredAt
            ));
        }

        if (!logsToInsert.isEmpty()) {
            SObjectAccessDecision decision = Security.stripInaccessible(AccessType.CREATABLE, logsToInsert);
            Database.insert(decision.getRecords(), false, AccessLevel.USER_MODE);
        }
    }

    private static String mapDecisionToEventType(String decision) {
        if (decision == 'BLOCKED') {
            return 'GUARDRAIL_BLOCK';
        }
        if (decision == 'THROTTLED') {
            return 'GUARDRAIL_THROTTLE';
        }
        if (decision == 'ALLOWLIST_BYPASS') {
            return 'GUARDRAIL_ALLOWLIST_BYPASS';
        }
        return 'GUARDRAIL_ALLOW';
    }

    private static String mapDecisionToSeverity(String decision) {
        if (decision == 'BLOCKED') {
            return 'CRITICAL';
        }
        if (decision == 'THROTTLED' || decision == 'MONITOR_WARNING' || decision == 'ALLOWLIST_BYPASS') {
            return 'WARNING';
        }
        return 'INFO';
    }
}

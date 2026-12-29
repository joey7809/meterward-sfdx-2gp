/**
 * @description Bulkified asynchronous subscriber for FinOps_Usage_Pulse__e Platform Events.
 *              Aggregates Layer 1 guardrail decision attempts per bot/cost-center/decision inside
 *              the event delivery batch and persists compact FinOps_Audit_Log__c records tagged as
 *              [DECISION_ATTEMPT] (distinct from confirmed Layer 3 BILLED_EXECUTION telemetry).
 */
public with sharing class FinOpsUsagePulseTriggerHandler {

    private static final Map<String, String> EVENT_TYPE_BY_DECISION = new Map<String, String>{
        'BLOCKED' => 'GUARDRAIL_BLOCK',
        'THROTTLED' => 'GUARDRAIL_THROTTLE',
        'ALLOWLIST_BYPASS' => 'GUARDRAIL_ALLOWLIST_BYPASS'
    };

    private static final Map<String, String> SEVERITY_BY_DECISION = new Map<String, String>{
        'BLOCKED' => 'CRITICAL',
        'THROTTLED' => 'WARNING',
        'MONITOR_WARNING' => 'WARNING',
        'ALLOWLIST_BYPASS' => 'WARNING',
        'OBSERVE_ERROR_BYPASS' => 'WARNING'
    };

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
        if (pulses == null || pulses.isEmpty() || !Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
            return;
        }

        Map<String, PulseAggregate> buckets = new Map<String, PulseAggregate>();
        for (FinOps_Usage_Pulse__e pulse : pulses) {
            accumulatePulse(buckets, pulse);
        }

        List<FinOps_Audit_Log__c> logsToInsert = new List<FinOps_Audit_Log__c>();
        for (PulseAggregate agg : buckets.values()) {
            logsToInsert.add(toAuditLog(agg));
        }

        if (!logsToInsert.isEmpty()) {
            SObjectAccessDecision decision = Security.stripInaccessible(AccessType.CREATABLE, logsToInsert);
            Database.insert(decision.getRecords(), false, AccessLevel.USER_MODE);
        }
    }

    private static void accumulatePulse(Map<String, PulseAggregate> buckets, FinOps_Usage_Pulse__e pulse) {
        String botName = defaultText(pulse.Bot_Api_Name__c, 'UNSPECIFIED_BOT');
        String costCenter = defaultText(pulse.Department_Cost_Center__c, 'UNASSIGNED');
        String decision = defaultText(pulse.Guard_Decision__c, 'ALLOWED');
        String envType = defaultText(pulse.Environment_Type__c, 'PRODUCTION').toUpperCase();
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
        addPulseMetrics(agg, pulse);
    }

    private static void addPulseMetrics(PulseAggregate agg, FinOps_Usage_Pulse__e pulse) {
        agg.eventCount += 1;
        agg.totalCredits += (pulse.Credits_Consumed__c == null ? 0 : pulse.Credits_Consumed__c);
        agg.totalCostUsd += (pulse.Estimated_Cost_USD__c == null ? 0 : pulse.Estimated_Cost_USD__c);
        Long pulseLatency = pulse.Execution_Latency_Ms__c == null ? 0 : pulse.Execution_Latency_Ms__c.longValue();
        agg.maxLatencyMs = Math.max(agg.maxLatencyMs, pulseLatency);
        agg.lastCorrelationId = pulse.Correlation_Id__c;
        agg.lastActorUserId = pulse.Initiating_User_Id__c;
        agg.latestOccurredAt = pulse.Occurred_At__c == null ? Datetime.now() : pulse.Occurred_At__c;
    }

    private static FinOps_Audit_Log__c toAuditLog(PulseAggregate agg) {
        return new FinOps_Audit_Log__c(
            Bot_Api_Name__c = agg.botApiName.left(80),
            Event_Type__c = mapDecisionToEventType(agg.decision),
            Severity__c = mapDecisionToSeverity(agg.decision),
            Action_Taken__c = ('[DECISION_ATTEMPT] Aggregated ' + agg.eventCount
                + ' Layer 1 check(s): ' + agg.decision).left(255),
            Reason_Detail__c = '[DECISION_ATTEMPT] Pre-execution guardrail estimate (distinct from confirmed '
                + 'BILLED_EXECUTION telemetry): ' + agg.eventCount + ' attempt(s), '
                + agg.totalCredits.setScale(2) + ' estimated credits, USD ' + agg.totalCostUsd.setScale(4) + '.',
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
        );
    }

    private static String defaultText(String raw, String fallback) {
        return String.isBlank(raw) ? fallback : raw.trim();
    }

    private static String mapDecisionToEventType(String decision) {
        return EVENT_TYPE_BY_DECISION.containsKey(decision) ? EVENT_TYPE_BY_DECISION.get(decision) : 'GUARDRAIL_ALLOW';
    }

    private static String mapDecisionToSeverity(String decision) {
        return SEVERITY_BY_DECISION.containsKey(decision) ? SEVERITY_BY_DECISION.get(decision) : 'INFO';
    }
}

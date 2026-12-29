/**
 * @description Supporting helper for FinOpsAnomalyWatchdogScheduler handling policy matching,
 *              bulk anomaly routing (Observe-Only / Allowlist alert+audit vs Armed Hard-Stop
 *              auto-trip), and USER_MODE audit persistence.
 *              100% On-Platform Zero-Egress (zero HTTP callouts).
 */
public with sharing class FinOpsWatchdogHelper {

    private class ScanBatch {
        public List<FinOps_Circuit_Trip__e> tripsToPublish = new List<FinOps_Circuit_Trip__e>();
        public List<FinOpsAlertDispatcher.AlertPayload> alertsToDispatch =
            new List<FinOpsAlertDispatcher.AlertPayload>();
        public List<FinOps_Audit_Log__c> logsToInsert = new List<FinOps_Audit_Log__c>();
        public Set<String> trippedBots = new Set<String>();
        public String envType;
        public Integer evaluatedCount = 0;
    }

    private class AnomalyContext {
        public String botName;
        public DigitalWalletTelemetryService.BurnRateAnomaly anomaly;
        public FinOps_Budget_Policy__mdt policy;
        public String envType;
        public Boolean isAllowlisted = false;
        public Boolean isCritical = false;
    }

    /**
     * @description Evaluates detected burn-rate anomalies in bulk against active budget policies.
     *              Never stops agents in MONITOR_ONLY or Allowlisted policies; trips Layer 2
     *              circuit breaker only for non-allowlisted active HARD_STOP_AND_KILL policies.
     * @param anomalies Detected BurnRateAnomaly items from DigitalWalletTelemetryService.
     * @return Number of evaluated anomalies processed in this scan.
     */
    public static Integer processDetectedAnomalies(
        List<DigitalWalletTelemetryService.BurnRateAnomaly> anomalies
    ) {
        if (anomalies == null || anomalies.isEmpty()) {
            return 0;
        }
        Map<String, FinOps_Budget_Policy__mdt> activePolicies = indexActivePolicies();
        ScanBatch batch = new ScanBatch();
        batch.envType = FinOpsGuardrailService.isSandboxOrg() ? 'SANDBOX' : 'PRODUCTION';

        for (DigitalWalletTelemetryService.BurnRateAnomaly anomaly : anomalies) {
            if (anomaly != null) {
                routeAnomaly(anomaly, activePolicies, batch);
            }
        }

        FinOpsGuardrailService.publishEventsSafely(batch.tripsToPublish);
        FinOpsAlertDispatcher.notifyAnomalies(batch.alertsToDispatch);
        insertAuditLogs(batch.logsToInsert);
        return batch.evaluatedCount;
    }

    private static Map<String, FinOps_Budget_Policy__mdt> indexActivePolicies() {
        Map<String, FinOps_Budget_Policy__mdt> activeByBot = new Map<String, FinOps_Budget_Policy__mdt>();
        for (FinOps_Budget_Policy__mdt policy : FinOpsGuardrailService.getAllPolicies()) {
            if (policy.Is_Active__c != false && String.isNotBlank(policy.Target_Bot_Api_Name__c)) {
                activeByBot.put(policy.Target_Bot_Api_Name__c.trim().toLowerCase(), policy);
            }
        }
        return activeByBot;
    }

    private static void routeAnomaly(
        DigitalWalletTelemetryService.BurnRateAnomaly anomaly,
        Map<String, FinOps_Budget_Policy__mdt> activePolicies,
        ScanBatch batch
    ) {
        batch.evaluatedCount += 1;
        AnomalyContext ctx = new AnomalyContext();
        ctx.botName = String.isBlank(anomaly.resourceApiName)
            ? 'UNWRAPPED_AGENT'
            : anomaly.resourceApiName.trim();
        ctx.anomaly = anomaly;
        ctx.policy = activePolicies.get(ctx.botName.toLowerCase());
        ctx.envType = batch.envType;
        ctx.isAllowlisted = (ctx.policy != null && ctx.policy.Is_Allowlisted__c == true);
        ctx.isCritical = 'CRITICAL'.equalsIgnoreCase(anomaly.severity);

        if (shouldAutoTrip(ctx)) {
            if (batch.trippedBots.add(ctx.botName.toLowerCase())) {
                batch.tripsToPublish.add(buildTripEvent(ctx));
            }
            return;
        }

        batch.alertsToDispatch.add(buildAlertPayload(ctx));
        batch.logsToInsert.add(buildAuditLog(ctx));
    }

    private static Boolean shouldAutoTrip(AnomalyContext ctx) {
        if (ctx.policy == null || ctx.isAllowlisted || !'HARD_STOP_AND_KILL'.equalsIgnoreCase(ctx.policy.Action_Mode__c)) {
            return false;
        }
        Decimal dailyCap = ctx.policy.Daily_Credit_Cap__c;
        if (dailyCap == null || dailyCap <= 0) {
            return true;
        }
        return ctx.anomaly.observedCredits != null && ctx.anomaly.observedCredits >= dailyCap;
    }

    private static FinOps_Circuit_Trip__e buildTripEvent(AnomalyContext ctx) {
        String reason = 'Watchdog ' + ctx.anomaly.anomalyCode + ': ' + ctx.anomaly.description;
        return new FinOps_Circuit_Trip__e(
            Bot_Api_Name__c = ctx.botName.left(80),
            Policy_Developer_Name__c = ctx.policy.DeveloperName,
            Trip_Reason__c = reason.left(255),
            Action_Mode__c = 'HARD_STOP_AND_KILL',
            Auto_Kill_Requested__c = true,
            Observed_Credits__c = ctx.anomaly.observedCredits,
            Credit_Cap__c = ctx.policy.Daily_Credit_Cap__c,
            Correlation_Id__c = FinOpsGuardrailPolicyHelper.generateCorrelationId(ctx.botName),
            Triggered_By_User_Id__c = UserInfo.getUserId(),
            Tripped_At__c = Datetime.now()
        );
    }

    private static FinOpsAlertDispatcher.AlertPayload buildAlertPayload(AnomalyContext ctx) {
        String modeTag = ctx.isAllowlisted ? 'ALLOWLIST_OBSERVE' : 'MONITOR_ONLY';
        FinOpsAlertDispatcher.AlertPayload payload = new FinOpsAlertDispatcher.AlertPayload();
        payload.botApiName = ctx.botName;
        payload.severity = ctx.isCritical ? 'CRITICAL' : 'WARNING';
        payload.title = ('MeterWard Watchdog [' + modeTag + ']: ' + ctx.botName).left(250);
        payload.body = (
            'Zero-Touch Watchdog detected ' + ctx.anomaly.anomalyCode + ' for ' + ctx.botName
            + ' (' + modeTag + ', agent NOT stopped). ' + ctx.anomaly.description
        ).left(750);
        payload.correlationId = FinOpsGuardrailPolicyHelper.generateCorrelationId(ctx.botName);
        payload.sendEmail = ctx.isCritical;
        return payload;
    }

    private static FinOps_Audit_Log__c buildAuditLog(AnomalyContext ctx) {
        Decimal cap = ctx.anomaly.baselineCredits;
        String costCenter = 'UNASSIGNED';
        if (ctx.policy != null) {
            cap = ctx.policy.Daily_Credit_Cap__c;
            costCenter = ctx.policy.Department_Cost_Center__c;
        }
        return new FinOps_Audit_Log__c(
            Bot_Api_Name__c = ctx.botName.left(80),
            Event_Type__c = ctx.isAllowlisted ? 'GUARDRAIL_ALLOWLIST_BYPASS' : 'TELEMETRY_SYNC',
            Severity__c = ctx.isCritical ? 'CRITICAL' : 'WARNING',
            Action_Taken__c = ctx.isAllowlisted
                ? 'Watchdog allowlist bypass: anomaly alerted without stopping critical agent.'
                : 'Watchdog observe-only alert dispatched; agent execution preserved.',
            Reason_Detail__c = ('[' + ctx.anomaly.anomalyCode + '] ' + ctx.anomaly.description).left(32000),
            Credits_Observed__c = ctx.anomaly.observedCredits,
            Credit_Cap__c = cap,
            Department_Cost_Center__c = costCenter,
            Execution_Layer__c = 'LAYER_3_FORENSIC_AUDIT',
            Environment_Type__c = ctx.envType,
            Pulse_Count__c = 1,
            Latency_Ms__c = 0,
            Correlation_Id__c = FinOpsGuardrailPolicyHelper.generateCorrelationId(ctx.botName),
            Actor_User_Id__c = UserInfo.getUserId(),
            Occurred_At__c = Datetime.now()
        );
    }

    private static void insertAuditLogs(List<FinOps_Audit_Log__c> logs) {
        if (logs.isEmpty() || !Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
            return;
        }
        SObjectAccessDecision decision = Security.stripInaccessible(AccessType.CREATABLE, logs);
        Database.insert(decision.getRecords(), false, AccessLevel.USER_MODE);
    }
}

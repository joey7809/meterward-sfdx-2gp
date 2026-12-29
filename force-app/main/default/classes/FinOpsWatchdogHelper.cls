/**
 * @description Supporting helper for FinOpsAnomalyWatchdogScheduler handling policy matching,
 *              bulk anomaly routing (Observe-Only / Allowlist alert+audit vs Armed Hard-Stop
 *              auto-trip), org isolation, and delegation to DigitalWalletAnomalyHelper and
 *              FinOpsWatchdogStateHelper.
 */
public with sharing class FinOpsWatchdogHelper {

    /**
     * @description Normalized per-anomaly policy context shared with FinOpsWatchdogStateHelper.
     */
    public class AnomalyContext {
        public String botName;
        public String dedupeKey;
        public DigitalWalletTelemetryService.BurnRateAnomaly anomaly;
        public FinOps_Budget_Policy__mdt policy;
        public String envType;
        public Boolean isAllowlisted = false;
        public Boolean isCritical = false;
    }

    private class ScanBatch {
        public String currentOrgId;
        public String envType;
        public Map<String, FinOps_Budget_Policy__mdt> activePolicies;
        public Set<String> existingDedupeKeys = new Set<String>();
        public List<FinOps_Budget_Counter__c> dedupeRowsToInsert = new List<FinOps_Budget_Counter__c>();
        public List<FinOps_Circuit_Trip__e> tripsToPublish = new List<FinOps_Circuit_Trip__e>();
        public List<FinOpsAlertDispatcher.AlertPayload> alertsToDispatch =
            new List<FinOpsAlertDispatcher.AlertPayload>();
        public List<FinOps_Audit_Log__c> logsToInsert = new List<FinOps_Audit_Log__c>();
        public Set<String> trippedBots = new Set<String>();
        public Integer evaluatedCount = 0;
    }

    /**
     * @description Filters rows strictly to the current org, aggregates usage per
     *              (orgId, environment, botApiName, utcDay), detects cap/spike breaches,
     *              and persists scan watermark assuming complete window read.
     * @param rows            Normalized TelemetryUsageRow items from Data 360 DLO.
     * @param baselineCredits Daily credit baseline used for 3x spike detection.
     * @return Count of newly evaluated (non-duplicate, current-org) anomalies processed.
     */
    public static Integer evaluateAndProcessRows(
        List<DigitalWalletTelemetryService.TelemetryUsageRow> rows,
        Decimal baselineCredits
    ) {
        return evaluateAndProcessRowsWithStatus(rows, baselineCredits, 'COMPLETE');
    }

    /**
     * @description Evaluates Watchdog rows and advances the durable watermark ONLY when
     *              windowCompletionStatus equals 'COMPLETE' (MW-10).
     * @param rows                   Normalized TelemetryUsageRow items from Data 360 DLO.
     * @param baselineCredits        Daily credit baseline used for 3x spike detection.
     * @param windowCompletionStatus 'COMPLETE' to advance watermark, or 'PARTIAL' to retain watermark.
     * @return Count of newly evaluated anomalies processed.
     */
    public static Integer evaluateAndProcessRowsWithStatus(
        List<DigitalWalletTelemetryService.TelemetryUsageRow> rows,
        Decimal baselineCredits,
        String windowCompletionStatus
    ) {
        if (rows == null || rows.isEmpty()) {
            return 0;
        }
        String currentOrgId = UserInfo.getOrganizationId();
        Map<String, FinOps_Budget_Policy__mdt> activePolicies = indexActivePolicies();
        Map<String, DigitalWalletAnomalyHelper.DailyBucket> orgBuckets =
            DigitalWalletAnomalyHelper.aggregateByOrgEnvBotDay(rows, currentOrgId);
        List<DigitalWalletTelemetryService.BurnRateAnomaly> anomalies =
            DigitalWalletAnomalyHelper.evaluateWatchdogBuckets(orgBuckets.values(), activePolicies, baselineCredits);
        Integer processed = processDetectedAnomalies(anomalies);
        if (windowCompletionStatus == 'COMPLETE') {
            FinOpsWatchdogStateHelper.persistScanWatermark(
                currentOrgId,
                FinOpsGuardrailService.isSandboxOrg() ? 'SANDBOX' : 'PRODUCTION',
                orgBuckets.size()
            );
        }
        return processed;
    }

    /**
     * @description Evaluates detected burn-rate anomalies in bulk against active budget policies,
     *              enforcing current-org isolation and durable deduplication.
     * @param anomalies Detected BurnRateAnomaly items.
     * @return Number of newly evaluated anomalies processed in this scan.
     */
    public static Integer processDetectedAnomalies(
        List<DigitalWalletTelemetryService.BurnRateAnomaly> anomalies
    ) {
        if (anomalies == null || anomalies.isEmpty()) {
            return 0;
        }
        ScanBatch batch = initScanBatch(anomalies);
        for (DigitalWalletTelemetryService.BurnRateAnomaly anomaly : anomalies) {
            if (anomaly != null && DigitalWalletAnomalyHelper.matchesOrgFilter(anomaly.orgId, batch.currentOrgId)) {
                routeAnomaly(anomaly, batch);
            }
        }
        flushBatch(batch);
        return batch.evaluatedCount;
    }

    /**
     * @description Logs explicit Watchdog audit evidence when Data 360 telemetry degrades.
     * @param telemetryResult Explicit TelemetryResult envelope from DigitalWalletTelemetryService.
     */
    public static void logTelemetryDegradation(DigitalWalletTelemetryService.TelemetryResult telemetryResult) {
        FinOpsWatchdogStateHelper.logTelemetryDegradation(telemetryResult);
    }

    private static void flushBatch(ScanBatch batch) {
        FinOpsBudgetCounterHelper.persistDurableCounters(batch.dedupeRowsToInsert, null);
        Integer tripFailures = FinOpsGuardrailService.publishEventsSafely(batch.tripsToPublish);
        if (tripFailures > 0) {
            batch.logsToInsert.add(FinOpsWatchdogStateHelper.buildPublishFailureAuditLog(tripFailures, batch.envType));
        }
        FinOpsAlertDispatcher.notifyAnomalies(batch.alertsToDispatch);
        FinOpsWatchdogStateHelper.insertAuditLogs(batch.logsToInsert);
    }

    private static ScanBatch initScanBatch(List<DigitalWalletTelemetryService.BurnRateAnomaly> anomalies) {
        ScanBatch batch = new ScanBatch();
        batch.currentOrgId = UserInfo.getOrganizationId();
        batch.envType = FinOpsGuardrailService.isSandboxOrg() ? 'SANDBOX' : 'PRODUCTION';
        batch.activePolicies = indexActivePolicies();

        Set<String> candidateKeys = new Set<String>();
        for (DigitalWalletTelemetryService.BurnRateAnomaly anomaly : anomalies) {
            if (anomaly != null && DigitalWalletAnomalyHelper.matchesOrgFilter(anomaly.orgId, batch.currentOrgId)) {
                candidateKeys.add(
                    FinOpsWatchdogStateHelper.buildAnomalyDedupeKey(anomaly, batch.currentOrgId, batch.envType)
                );
            }
        }
        batch.existingDedupeKeys.addAll(FinOpsBudgetCounterHelper.queryCountersByKeys(candidateKeys).keySet());
        return batch;
    }

    private static void routeAnomaly(
        DigitalWalletTelemetryService.BurnRateAnomaly anomaly,
        ScanBatch batch
    ) {
        String dedupeKey = FinOpsWatchdogStateHelper.buildAnomalyDedupeKey(anomaly, batch.currentOrgId, batch.envType);
        if (!batch.existingDedupeKeys.add(dedupeKey.toLowerCase())) {
            return;
        }
        batch.evaluatedCount += 1;

        AnomalyContext ctx = buildAnomalyContext(anomaly, dedupeKey, batch);
        batch.dedupeRowsToInsert.add(FinOpsWatchdogStateHelper.buildDedupeRecord(dedupeKey, anomaly, batch.currentOrgId));

        if (shouldAutoTrip(ctx)) {
            if (batch.trippedBots.add(ctx.botName.toLowerCase())) {
                FinOpsWatchdogStateHelper.syncDurableAutoTrip(ctx.botName, ctx.envType, anomaly);
                batch.tripsToPublish.add(buildTripEvent(ctx));
            }
            return;
        }

        batch.alertsToDispatch.add(FinOpsWatchdogStateHelper.buildAlertPayload(ctx));
        batch.logsToInsert.add(FinOpsWatchdogStateHelper.buildAnomalyAuditLog(ctx));
    }

    private static AnomalyContext buildAnomalyContext(
        DigitalWalletTelemetryService.BurnRateAnomaly anomaly,
        String dedupeKey,
        ScanBatch batch
    ) {
        AnomalyContext ctx = new AnomalyContext();
        ctx.botName = String.isBlank(anomaly.resourceApiName) ? 'UNWRAPPED_AGENT' : anomaly.resourceApiName.trim();
        ctx.dedupeKey = dedupeKey;
        ctx.anomaly = anomaly;
        ctx.policy = batch.activePolicies.get(ctx.botName.toLowerCase());
        ctx.envType = String.isBlank(anomaly.environmentType) ? batch.envType : anomaly.environmentType;
        ctx.isAllowlisted = (ctx.policy != null && ctx.policy.Is_Allowlisted__c == true);
        ctx.isCritical = 'CRITICAL'.equalsIgnoreCase(anomaly.severity);
        return ctx;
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

    private static Boolean shouldAutoTrip(AnomalyContext ctx) {
        if (ctx.policy == null || ctx.isAllowlisted || !'HARD_STOP_AND_KILL'.equalsIgnoreCase(ctx.policy.Action_Mode__c)) {
            return false;
        }
        Decimal dailyCap = ctx.policy.Daily_Credit_Cap__c;
        return (dailyCap == null || dailyCap <= 0)
            || (ctx.anomaly.observedCredits != null && ctx.anomaly.observedCredits >= dailyCap);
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
}

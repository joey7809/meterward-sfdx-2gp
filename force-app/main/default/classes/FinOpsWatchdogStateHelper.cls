/**
 * @description Durable state, watermark, deduplication key, payload builders, and audit logging
 *              helper for FinOpsWatchdogHelper.
 */
public with sharing class FinOpsWatchdogStateHelper {

    /**
     * @description Builds a deterministic deduplication key for a single Watchdog anomaly.
     * @param anomaly      Detected BurnRateAnomaly.
     * @param currentOrgId Current Salesforce Organization Id.
     * @param defaultEnv   Default runtime environment label.
     * @return Deterministic Counter_Key__c deduplication string.
     */
    public static String buildAnomalyDedupeKey(
        DigitalWalletTelemetryService.BurnRateAnomaly anomaly,
        String currentOrgId,
        String defaultEnv
    ) {
        String env = defaultText(anomaly.environmentType, defaultEnv).toUpperCase();
        String bot = defaultText(anomaly.resourceApiName, 'unwrapped_agent').toLowerCase();
        String day = defaultText(anomaly.eventDate, String.valueOf(Date.today()));
        String code = defaultText(anomaly.anomalyCode, 'ANOMALY').toUpperCase();
        return FinOpsBudgetCounterHelper.buildWatchdogDedupeKey(currentOrgId, env, bot + '|' + day + '|' + code);
    }

    /**
     * @description Builds a durable FinOps_Budget_Counter__c deduplication marker record.
     * @param dedupeKey    Computed Counter_Key__c deduplication token.
     * @param anomaly      Processed BurnRateAnomaly.
     * @param currentOrgId Current Salesforce Organization Id.
     * @return Populated FinOps_Budget_Counter__c record ready for bulk insert.
     */
    public static FinOps_Budget_Counter__c buildDedupeRecord(
        String dedupeKey,
        DigitalWalletTelemetryService.BurnRateAnomaly anomaly,
        String currentOrgId
    ) {
        Datetime nowUtc = Datetime.now();
        String dayToken = defaultText(anomaly.eventDate, nowUtc.formatGmt('yyyyMMdd')).replace('-', '').left(16);
        return new FinOps_Budget_Counter__c(
            Counter_Key__c = dedupeKey,
            Org_Id__c = currentOrgId,
            Environment_Type__c = defaultText(anomaly.environmentType, 'PRODUCTION').toUpperCase().left(24),
            Bot_Api_Name__c = defaultText(anomaly.resourceApiName, 'UNWRAPPED_AGENT').left(80),
            Utc_Day_Bucket__c = dayToken,
            Utc_Hour_Bucket__c = nowUtc.formatGmt('yyyyMMddHH'),
            Daily_Credits_Reserved__c = anomaly.observedCredits,
            Tripped_At__c = nowUtc,
            Last_Operation_Id__c = (anomaly.anomalyCode + '|' + anomaly.eventDate).left(120)
        );
    }

    /**
     * @description Persists or updates the org/environment Watchdog scan watermark durably.
     * @param orgId       Current Salesforce Organization Id.
     * @param envType     Runtime environment label.
     * @param bucketCount Number of aggregated daily buckets inspected in the scan.
     */
    public static void persistScanWatermark(String orgId, String envType, Integer bucketCount) {
        if (!FinOpsBudgetCounterHelper.isDurableEnforcementAvailable()) {
            return;
        }
        String wmKey = FinOpsBudgetCounterHelper.buildWatchdogWatermarkKey(orgId, envType);
        FinOps_Budget_Counter__c wm =
            FinOpsBudgetCounterHelper.queryCountersByKeys(new Set<String>{ wmKey }).get(wmKey.toLowerCase());
        if (wm == null) {
            wm = new FinOps_Budget_Counter__c(Counter_Key__c = wmKey);
        }
        Datetime nowUtc = Datetime.now();
        wm.Org_Id__c = orgId;
        wm.Environment_Type__c = envType.left(24);
        wm.Bot_Api_Name__c = 'WATCHDOG_WATERMARK';
        wm.Utc_Day_Bucket__c = nowUtc.formatGmt('yyyyMMdd');
        wm.Utc_Hour_Bucket__c = nowUtc.formatGmt('yyyyMMddHH');
        wm.Tripped_At__c = nowUtc;
        wm.Last_Operation_Id__c = ('WM|' + nowUtc.formatGmt('yyyy-MM-dd\'T\'HH:mm:ss\'Z\'')
            + '|BUCKETS=' + bucketCount).left(120);
        FinOpsBudgetCounterStore.persistSingleCounter(wm);
    }

    /**
     * @description Marks a bot's durable guardrail counter as tripped before Watchdog emits Layer 2 kill.
     * @param botName Target Bot API Name.
     * @param envType Runtime environment label.
     * @param anomaly Triggering BurnRateAnomaly.
     */
    public static void syncDurableAutoTrip(
        String botName,
        String envType,
        DigitalWalletTelemetryService.BurnRateAnomaly anomaly
    ) {
        FinOpsBudgetCounterHelper.CounterSyncInput syncIn = new FinOpsBudgetCounterHelper.CounterSyncInput();
        syncIn.botApiName = botName;
        syncIn.environmentType = envType;
        syncIn.dailyCredits = anomaly.observedCredits;
        syncIn.hourlyActions = 0;
        syncIn.isTripped = true;
        syncIn.trippedReason = ('Watchdog ' + anomaly.anomalyCode + ': ' + anomaly.description).left(255);
        syncIn.trippedAt = Datetime.now();
        FinOpsBudgetCounterHelper.syncBotCounterState(syncIn);
    }

    /**
     * @description Builds an alert payload for Watchdog observe-only, historical, partial-window, or allowlist anomalies.
     * @param ctx Normalized AnomalyContext.
     * @return Populated FinOpsAlertDispatcher.AlertPayload.
     */
    public static FinOpsAlertDispatcher.AlertPayload buildAlertPayload(FinOpsWatchdogHelper.AnomalyContext ctx) {
        String modeTag = String.isBlank(ctx.routingMode)
            ? (ctx.isAllowlisted ? 'ALLOWLIST_OBSERVE' : 'MONITOR_ONLY')
            : ctx.routingMode;
        FinOpsAlertDispatcher.AlertPayload payload = new FinOpsAlertDispatcher.AlertPayload();
        payload.botApiName = ctx.botName;
        payload.severity = ctx.isCritical ? 'CRITICAL' : 'WARNING';
        payload.title = ('MeterWard Watchdog [' + modeTag + ']: ' + ctx.botName).left(250);
        payload.body = (
            'Watchdog detected ' + ctx.anomaly.anomalyCode + ' for ' + ctx.botName
            + ' on ' + String.valueOf(ctx.anomaly.eventDate)
            + ' (' + modeTag + ', current durable counter untouched and agent NOT stopped). '
            + ctx.anomaly.description
        ).left(500);
        payload.correlationId = FinOpsGuardrailPolicyHelper.generateCorrelationId(ctx.botName);
        payload.sendEmail = ctx.isCritical;
        return payload;
    }

    /**
     * @description Builds a [BILLED_EXECUTION] audit log for Watchdog observe-only, historical, partial, or allowlist anomalies.
     * @param ctx Normalized AnomalyContext.
     * @return Populated FinOps_Audit_Log__c record.
     */
    public static FinOps_Audit_Log__c buildAnomalyAuditLog(FinOpsWatchdogHelper.AnomalyContext ctx) {
        Decimal cap = (ctx.policy != null) ? ctx.policy.Daily_Credit_Cap__c : ctx.anomaly.baselineCredits;
        String costCenter = (ctx.policy != null) ? ctx.policy.Department_Cost_Center__c : 'UNASSIGNED';
        String modeTag = String.isBlank(ctx.routingMode)
            ? (ctx.isAllowlisted ? 'ALLOWLIST_OBSERVE' : 'MONITOR_ONLY')
            : ctx.routingMode;
        String actionText;
        if ('HISTORICAL_OBSERVE_ONLY'.equals(modeTag)) {
            actionText = '[HISTORICAL_ANOMALY_ALERT] Prior UTC day anomaly alerted in observe-only mode; current counter untouched and deactivation suppressed.';
        } else if ('PARTIAL_WINDOW_OBSERVE_ONLY'.equals(modeTag)) {
            actionText = '[PARTIAL_WINDOW_ALERT] Incomplete telemetry window alerted in observe-only mode; counter untouched and deactivation suppressed.';
        } else if (ctx.isAllowlisted) {
            actionText = '[BILLED_EXECUTION] Watchdog allowlist bypass: anomaly alerted without stopping critical agent.';
        } else {
            actionText = '[BILLED_EXECUTION] Watchdog observe-only alert dispatched; agent execution preserved.';
        }
        return new FinOps_Audit_Log__c(
            Bot_Api_Name__c = ctx.botName.left(80),
            Event_Type__c = ctx.isAllowlisted ? 'GUARDRAIL_ALLOWLIST_BYPASS' : 'TELEMETRY_SYNC',
            Severity__c = ctx.isCritical ? 'CRITICAL' : 'WARNING',
            Action_Taken__c = actionText.left(255),
            Reason_Detail__c = ('[BILLED_EXECUTION][' + modeTag + '][' + ctx.anomaly.anomalyCode + '] '
                + ctx.anomaly.description).left(32000),
            Credits_Observed__c = ctx.anomaly.observedCredits,
            Credit_Cap__c = cap,
            Department_Cost_Center__c = costCenter,
            Execution_Layer__c = 'LAYER_3_FORENSIC_AUDIT',
            Environment_Type__c = ctx.envType.left(24),
            Pulse_Count__c = 1,
            Latency_Ms__c = 0,
            Correlation_Id__c = FinOpsGuardrailPolicyHelper.generateCorrelationId(ctx.botName),
            Actor_User_Id__c = UserInfo.getUserId(),
            Occurred_At__c = Datetime.now()
        );
    }

    /**
     * @description Logs explicit audit evidence when Data 360 telemetry degrades.
     * @param telemetryResult Explicit TelemetryResult envelope from DigitalWalletTelemetryService.
     */
    public static void logTelemetryDegradation(DigitalWalletTelemetryService.TelemetryResult telemetryResult) {
        if (telemetryResult == null) {
            return;
        }
        FinOps_Audit_Log__c logRec = new FinOps_Audit_Log__c(
            Bot_Api_Name__c = 'WATCHDOG_TELEMETRY',
            Event_Type__c = 'TELEMETRY_SYNC',
            Severity__c = 'INSUFFICIENT_PERMISSION'.equals(telemetryResult.status) ? 'CRITICAL' : 'WARNING',
            Action_Taken__c = ('Watchdog scan skipped due to telemetry status: ' + telemetryResult.status).left(255),
            Reason_Detail__c = ('[TELEMETRY_' + telemetryResult.status + '] '
                + String.valueOf(telemetryResult.statusDetail)).left(32000),
            Execution_Layer__c = 'LAYER_3_FORENSIC_AUDIT',
            Environment_Type__c = FinOpsGuardrailService.isSandboxOrg() ? 'SANDBOX' : 'PRODUCTION',
            Pulse_Count__c = 1,
            Latency_Ms__c = 0,
            Actor_User_Id__c = UserInfo.getUserId(),
            Occurred_At__c = Datetime.now()
        );
        insertAuditLogs(new List<FinOps_Audit_Log__c>{ logRec });
    }

    /**
     * @description Builds a CRITICAL audit log when Watchdog Platform Event publish reports failures.
     * @param failures Number of failed SaveResult items.
     * @param envType  Runtime environment label.
     * @return Populated FinOps_Audit_Log__c record.
     */
    public static FinOps_Audit_Log__c buildPublishFailureAuditLog(Integer failures, String envType) {
        return new FinOps_Audit_Log__c(
            Bot_Api_Name__c = 'WATCHDOG_EVENT_BUS',
            Event_Type__c = 'TELEMETRY_SYNC',
            Severity__c = 'CRITICAL',
            Action_Taken__c = ('Watchdog FinOps_Circuit_Trip__e publish recorded ' + failures + ' failure(s).').left(255),
            Reason_Detail__c = 'EventBus.publish reported failure(s) for Watchdog auto-trip events.',
            Execution_Layer__c = 'LAYER_3_FORENSIC_AUDIT',
            Environment_Type__c = envType.left(24),
            Pulse_Count__c = failures,
            Latency_Ms__c = 0,
            Actor_User_Id__c = UserInfo.getUserId(),
            Occurred_At__c = Datetime.now()
        );
    }

    /**
     * @description Inserts FinOps_Audit_Log__c records in bulk under USER_MODE and Security.stripInaccessible.
     * @param logs List of FinOps_Audit_Log__c records to insert.
     */
    public static void insertAuditLogs(List<FinOps_Audit_Log__c> logs) {
        if (logs == null || logs.isEmpty() || !Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
            return;
        }
        SObjectAccessDecision decision = Security.stripInaccessible(AccessType.CREATABLE, logs);
        Database.insert(decision.getRecords(), false, AccessLevel.USER_MODE);
    }

    private static String defaultText(String raw, String fallback) {
        return String.isBlank(raw) ? fallback : raw.trim();
    }
}

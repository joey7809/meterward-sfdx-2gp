/**
 * @description Internal helper for FinOpsCommandController owning Audit Log telemetry rollups,
 *              real UTC calendar-quarter QTD computation with partial-window transparency (MW-25),
 *              bounded Storage Health diagnostics (>= 35-day floor), Storage Retention purge
 *              execution, and Admin-only Watchdog scan/scheduling actions (MW-18, MW-22).
 */
public with sharing class FinOpsCommandAuditHelper {

    private static final Set<String> ALERT_SEVERITIES = new Set<String>{ 'CRITICAL', 'WARNING' };
    private static final Integer AUDIT_COUNT_CAP = 10000;
    private static final Integer STORAGE_PRUNE_THRESHOLD_KB = 15360;
    private static final Long MS_PER_HOUR = 3600000L;

    /**
     * @description Aggregated executed-credit rollup extracted from FinOps_Audit_Log__c.
     */
    public class AuditRollupResult {
        public Decimal windowCredits = 0;
        public Decimal todayUtcCredits = 0;
        public Decimal sandboxCredits = 0;
        public Integer effectiveLookbackHours = 24;
    }

    /**
     * @description Computes the exact UTC start timestamp for a lookback timeframe, using the
     *              real UTC calendar quarter boundary (Jan 1, Apr 1, Jul 1, Oct 1) for QTD (MW-25).
     * @param timeframe Normalized timeframe token ('24H', '7D', '30D', 'QTD').
     * @param nowUtc    Current UTC reference timestamp.
     * @return UTC Datetime representing the start of the requested lookback window.
     */
    public static Datetime resolveWindowStartUtc(String timeframe, Datetime nowUtc) {
        Datetime refNow = (nowUtc == null) ? Datetime.now() : nowUtc;
        if ('QTD'.equalsIgnoreCase(timeframe)) {
            Integer quarterStartMonth = (((refNow.monthGmt() - 1) / 3) * 3) + 1;
            return Datetime.newInstanceGmt(refNow.yearGmt(), quarterStartMonth, 1, 0, 0, 0);
        }
        if ('30D'.equalsIgnoreCase(timeframe)) {
            return refNow.addDays(-30);
        }
        return '7D'.equalsIgnoreCase(timeframe) ? refNow.addDays(-7) : refNow.addHours(-24);
    }

    /**
     * @description Queries executed-credit rollups and populates recent audit logs, active alerts,
     *              and honest partial-window metadata when retention days are shorter than requested.
     * @param summary             Target FinOpsCommandSummaryDto to populate.
     * @param timeframe           Normalized timeframe token ('24H', '7D', '30D', 'QTD').
     * @param configuredRetention Configured INFO retention window in days (enforced >= 35d).
     * @return AuditRollupResult containing window, UTC-day, sandbox totals, and effective hours.
     */
    public static AuditRollupResult populateAuditTelemetry(
        FinOpsCommandSummaryDto summary,
        String timeframe,
        Integer configuredRetention
    ) {
        AuditRollupResult rollup = new AuditRollupResult();
        Datetime nowUtc = Datetime.now();
        Datetime requestedStart = resolveWindowStartUtc(timeframe, nowUtc);
        Integer retentionDays = Math.max(FinOpsStorageRetentionBatch.MIN_INFO_RETENTION_DAYS, configuredRetention == null ? 0 : configuredRetention);
        Datetime retentionCutoff = nowUtc.addDays(-retentionDays);
        summary.windowStartUtc = requestedStart;
        summary.isPartialWindow = (requestedStart < retentionCutoff);
        Datetime effectiveStart = summary.isPartialWindow ? retentionCutoff : requestedStart;
        summary.windowCoverageNote = summary.isPartialWindow
            ? 'Partial window: ' + timeframe + ' starts ' + requestedStart.formatGmt('yyyy-MM-dd')
                + ' UTC, but INFO retention covers ' + retentionDays + ' days (since '
                + retentionCutoff.formatGmt('yyyy-MM-dd') + ' UTC).'
            : 'Full ' + timeframe + ' window starting ' + requestedStart.formatGmt('yyyy-MM-dd') + ' UTC.';

        Long elapsedMs = Math.max(MS_PER_HOUR, nowUtc.getTime() - effectiveStart.getTime());
        rollup.effectiveLookbackHours = Math.max(1, (Integer) (elapsedMs / MS_PER_HOUR));

        if (!Schema.sObjectType.FinOps_Audit_Log__c.isAccessible()) {
            return rollup;
        }

        Datetime utcMidnight = Datetime.newInstanceGmt(nowUtc.dateGmt(), Time.newInstance(0, 0, 0, 0));
        queryWindowRollup(effectiveStart, rollup);
        rollup.todayUtcCredits = queryTodayCredits(utcMidnight);
        loadRecentLogsAndAlerts(summary, requestedStart);
        return rollup;
    }

    /**
     * @description Computes bounded Salesforce Data Storage health metrics under USER_MODE.
     * @param retentionDays Active INFO telemetry retention window in days (enforced >= 35d).
     * @return Top-level FinOpsStorageHealthDto detailing record counts, estimated KB, and purge eligibility.
     */
    public static FinOpsStorageHealthDto computeStorageHealth(Integer retentionDays) {
        FinOpsStorageHealthDto dto = new FinOpsStorageHealthDto();
        Integer rawRetention = retentionDays == null ? 0 : retentionDays;
        dto.retentionDays = Math.max(FinOpsStorageRetentionBatch.MIN_INFO_RETENTION_DAYS, rawRetention);
        dto.canRunStoragePurge = Schema.sObjectType.FinOps_Audit_Log__c.isDeletable();

        dto.auditLogCount = Schema.sObjectType.FinOps_Audit_Log__c.isAccessible()
            ? [SELECT COUNT() FROM FinOps_Audit_Log__c WITH USER_MODE LIMIT 10000]
            : 0;
        dto.chargebackRowCount = Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isAccessible()
            ? [SELECT COUNT() FROM FinOps_Chargeback_Snapshot__c WITH USER_MODE LIMIT 2000]
            : 0;
        dto.discrepancyCount = Schema.sObjectType.FinOps_Invoice_Discrepancy__c.isAccessible()
            ? [SELECT COUNT() FROM FinOps_Invoice_Discrepancy__c WITH USER_MODE LIMIT 2000]
            : 0;

        dto.countCapped = (dto.auditLogCount >= AUDIT_COUNT_CAP);
        dto.totalRecordsCount = dto.auditLogCount + dto.chargebackRowCount + dto.discrepancyCount;
        dto.estimatedStorageKb = dto.totalRecordsCount * FinOpsStorageRetentionBatch.ESTIMATED_KB_PER_RECORD;
        dto.healthStatus = (dto.countCapped || dto.estimatedStorageKb > STORAGE_PRUNE_THRESHOLD_KB)
            ? 'PRUNE_RECOMMENDED'
            : 'OPTIMAL';
        return dto;
    }

    /**
     * @description Validates delete CRUD and enqueues FinOpsStorageRetentionBatch on demand (>= 35d floor).
     * @param retentionDays Number of days to retain INFO telemetry logs (clamped >= 35).
     * @return AsyncApexJob Id of the enqueued batch job.
     */
    public static Id enqueueStoragePurge(Integer retentionDays) {
        if (!Schema.sObjectType.FinOps_Audit_Log__c.isDeletable()) {
            throw FinOpsCommandFinanceHelper.newAuraException(
                'Access denied: FinOps Guard Admin delete permission required to run storage purge.'
            );
        }
        return Database.executeBatch(new FinOpsStorageRetentionBatch(retentionDays), 200);
    }

    /**
     * @description Validates Admin permissions and runs an on-demand Watchdog scan.
     * @return Count of anomalies evaluated by FinOpsAnomalyWatchdogScheduler.
     */
    public static Integer executeWatchdogScan() {
        assertWatchdogAdminAccess('run Watchdog scan');
        return FinOpsAnomalyWatchdogScheduler.executeWatchdogScan();
    }

    /**
     * @description Validates Admin permissions and idempotently schedules 15-minute watchdog jobs.
     * @return Number of 15-minute watchdog CronTrigger jobs scheduled.
     */
    public static Integer scheduleWatchdog() {
        assertWatchdogAdminAccess('schedule 15-minute Watchdog');
        return FinOpsAnomalyWatchdogScheduler.scheduleEvery15Minutes().size();
    }

    private static void assertWatchdogAdminAccess(String actionLabel) {
        if (!FinOpsGuardrailService.hasEmergencyKillPermission()
            || !Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
            throw FinOpsCommandFinanceHelper.newAuraException(
                'Access denied: FinOps Guard Admin permissions required to ' + actionLabel + '.'
            );
        }
    }

    private static void queryWindowRollup(Datetime boundedCutoff, AuditRollupResult rollup) {
        for (AggregateResult ar : [
            SELECT Environment_Type__c envType, SUM(Credits_Observed__c) totalCr
            FROM FinOps_Audit_Log__c
            WHERE Occurred_At__c >= :boundedCutoff
              AND Event_Type__c IN ('GUARDRAIL_ALLOW', 'GUARDRAIL_ALLOWLIST_BYPASS')
              AND Execution_Layer__c != 'WATCHDOG_15M'
              AND Execution_Layer__c != 'LAYER_3_FORENSIC_AUDIT'
            WITH USER_MODE
            GROUP BY Environment_Type__c
        ]) {
            Decimal bucketCr = ar.get('totalCr') == null ? 0 : (Decimal) ar.get('totalCr');
            rollup.windowCredits += bucketCr;
            if ('SANDBOX'.equalsIgnoreCase(String.valueOf(ar.get('envType')))) {
                rollup.sandboxCredits += bucketCr;
            }
        }
    }

    private static Decimal queryTodayCredits(Datetime utcMidnight) {
        List<AggregateResult> dayAgg = [
            SELECT SUM(Credits_Observed__c) dayCr
            FROM FinOps_Audit_Log__c
            WHERE Occurred_At__c >= :utcMidnight
              AND Event_Type__c IN ('GUARDRAIL_ALLOW', 'GUARDRAIL_ALLOWLIST_BYPASS')
              AND Execution_Layer__c != 'WATCHDOG_15M'
              AND Execution_Layer__c != 'LAYER_3_FORENSIC_AUDIT'
            WITH USER_MODE
        ];
        return (!dayAgg.isEmpty() && dayAgg[0].get('dayCr') != null) ? (Decimal) dayAgg[0].get('dayCr') : 0;
    }

    private static void loadRecentLogsAndAlerts(FinOpsCommandSummaryDto summary, Datetime cutoff) {
        List<FinOps_Audit_Log__c> rawLogs = [
            SELECT Id, Name, Bot_Api_Name__c, Event_Type__c, Severity__c, Action_Taken__c,
                   Execution_Layer__c, Credits_Observed__c, Estimated_Cost_USD__c,
                   Latency_Ms__c, Occurred_At__c
            FROM FinOps_Audit_Log__c
            WHERE Occurred_At__c >= :cutoff
            WITH USER_MODE
            ORDER BY Occurred_At__c DESC
            LIMIT 50
        ];
        SObjectAccessDecision logRead = Security.stripInaccessible(AccessType.READABLE, rawLogs);
        for (SObject sobj : logRead.getRecords()) {
            FinOps_Audit_Log__c logRec = (FinOps_Audit_Log__c) sobj;
            if (summary.recentAuditLogs.size() < 25) {
                summary.recentAuditLogs.add(toAuditLogDto(logRec));
            }
            if (ALERT_SEVERITIES.contains(logRec.Severity__c) && summary.activeAlerts.size() < 10) {
                FinOpsAlertItemDto alert = new FinOpsAlertItemDto();
                alert.id = logRec.Id;
                alert.severity = logRec.Severity__c;
                alert.botApiName = logRec.Bot_Api_Name__c;
                alert.message = logRec.Action_Taken__c;
                alert.occurredAt = logRec.Occurred_At__c;
                summary.activeAlerts.add(alert);
            }
        }
    }

    private static FinOpsAuditLogDto toAuditLogDto(FinOps_Audit_Log__c logRec) {
        FinOpsAuditLogDto dto = new FinOpsAuditLogDto();
        dto.id = logRec.Id;
        dto.name = logRec.Name;
        dto.botApiName = logRec.Bot_Api_Name__c;
        dto.eventType = logRec.Event_Type__c;
        dto.severity = logRec.Severity__c;
        dto.actionTaken = logRec.Action_Taken__c;
        dto.executionLayer = logRec.Execution_Layer__c;
        dto.creditsObserved = logRec.Credits_Observed__c;
        dto.estimatedCostUsd = logRec.Estimated_Cost_USD__c;
        dto.latencyMs = logRec.Latency_Ms__c == null ? 0 : logRec.Latency_Ms__c.longValue();
        dto.occurredAt = logRec.Occurred_At__c;
        return dto;
    }
}

/**
 * @description Internal helper for FinOpsCommandController owning Audit Log telemetry rollups,
 *              bounded Storage Health diagnostics, Storage Retention purge execution, and
 *              Admin-only Zero-Touch Watchdog scan and scheduling actions.
 *              Strictly enforces 'with sharing', WITH USER_MODE, and Security.stripInaccessible.
 */
public with sharing class FinOpsCommandAuditHelper {

    private static final Set<String> ALERT_SEVERITIES = new Set<String>{ 'CRITICAL', 'WARNING' };
    private static final Integer AUDIT_COUNT_CAP = 10000;
    private static final Integer STORAGE_PRUNE_THRESHOLD_KB = 15360;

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
     * @description Queries executed-credit rollups and populates recent audit logs and active alerts.
     * @param summary             Target CommandCenterSummary DTO to populate.
     * @param lookbackHours       Requested lookback window in hours.
     * @param configuredRetention Configured INFO retention window in days.
     * @return AuditRollupResult containing window, UTC-day, and sandbox credit totals.
     */
    public static AuditRollupResult populateAuditTelemetry(
        FinOpsCommandController.CommandCenterSummary summary,
        Integer lookbackHours,
        Integer configuredRetention
    ) {
        AuditRollupResult rollup = new AuditRollupResult();
        Datetime nowUtc = Datetime.now();
        Datetime utcMidnight = Datetime.newInstanceGmt(nowUtc.dateGmt(), Time.newInstance(0, 0, 0, 0));
        Integer effectiveHours = Math.min(lookbackHours, configuredRetention * 24);
        rollup.effectiveLookbackHours = Math.max(1, effectiveHours);

        if (!Schema.sObjectType.FinOps_Audit_Log__c.isAccessible()) {
            return rollup;
        }

        queryWindowRollup(nowUtc.addHours(-effectiveHours), rollup);
        rollup.todayUtcCredits = queryTodayCredits(utcMidnight);
        loadRecentLogsAndAlerts(summary, nowUtc.addHours(-lookbackHours));
        return rollup;
    }

    /**
     * @description Computes bounded Salesforce Data Storage health metrics under USER_MODE.
     * @param retentionDays Active INFO telemetry retention window in days.
     * @return StorageHealthDto detailing record counts, estimated KB, and purge eligibility.
     */
    public static FinOpsCommandController.StorageHealthDto computeStorageHealth(Integer retentionDays) {
        FinOpsCommandController.StorageHealthDto dto = new FinOpsCommandController.StorageHealthDto();
        Boolean validRetention = (retentionDays != null && retentionDays > 0);
        dto.retentionDays = validRetention ? retentionDays : FinOpsStorageRetentionBatch.DEFAULT_INFO_RETENTION_DAYS;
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
        Boolean pruneRecommended = (dto.countCapped || dto.estimatedStorageKb > STORAGE_PRUNE_THRESHOLD_KB);
        dto.healthStatus = pruneRecommended ? 'PRUNE_RECOMMENDED' : 'OPTIMAL';
        return dto;
    }

    /**
     * @description Validates delete CRUD and enqueues FinOpsStorageRetentionBatch on demand.
     * @param retentionDays Number of days to retain INFO telemetry logs.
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
     * @description Validates Admin permissions and runs an on-demand Zero-Touch Watchdog scan.
     * @return Count of anomalies evaluated by FinOpsAnomalyWatchdogScheduler.
     */
    public static Integer executeWatchdogScan() {
        assertWatchdogAdminAccess('run Zero-Touch Watchdog scan');
        return FinOpsAnomalyWatchdogScheduler.executeWatchdogScan();
    }

    /**
     * @description Validates Admin permissions and idempotently schedules 15-minute watchdog jobs.
     * @return Number of 15-minute watchdog CronTrigger jobs scheduled.
     */
    public static Integer scheduleWatchdog() {
        assertWatchdogAdminAccess('schedule 15-minute Zero-Touch Watchdog');
        List<String> scheduledJobs = FinOpsAnomalyWatchdogScheduler.scheduleEvery15Minutes();
        return scheduledJobs == null ? 0 : scheduledJobs.size();
    }

    private static void assertWatchdogAdminAccess(String actionLabel) {
        Boolean hasAccess = FinOpsGuardrailService.hasEmergencyKillPermission()
            && Schema.sObjectType.FinOps_Audit_Log__c.isCreateable();
        if (!hasAccess) {
            throw FinOpsCommandFinanceHelper.newAuraException(
                'Access denied: FinOps Guard Admin permissions required to ' + actionLabel + '.'
            );
        }
    }

    private static void queryWindowRollup(Datetime boundedCutoff, AuditRollupResult rollup) {
        if (boundedCutoff == null) {
            return;
        }
        for (AggregateResult ar : [
            SELECT Environment_Type__c envType, SUM(Credits_Observed__c) totalCr
            FROM FinOps_Audit_Log__c
            WHERE Occurred_At__c >= :boundedCutoff
              AND Event_Type__c IN ('GUARDRAIL_ALLOW', 'GUARDRAIL_ALLOWLIST_BYPASS')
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
        if (utcMidnight == null) {
            return 0;
        }
        List<AggregateResult> dayAgg = [
            SELECT SUM(Credits_Observed__c) dayCr
            FROM FinOps_Audit_Log__c
            WHERE Occurred_At__c >= :utcMidnight
              AND Event_Type__c IN ('GUARDRAIL_ALLOW', 'GUARDRAIL_ALLOWLIST_BYPASS')
            WITH USER_MODE
        ];
        if (!dayAgg.isEmpty() && dayAgg[0].get('dayCr') != null) {
            return (Decimal) dayAgg[0].get('dayCr');
        }
        return 0;
    }

    private static void loadRecentLogsAndAlerts(
        FinOpsCommandController.CommandCenterSummary summary,
        Datetime cutoff
    ) {
        if (cutoff == null) {
            return;
        }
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
                summary.activeAlerts.add(toAlertItem(logRec));
            }
        }
    }

    private static FinOpsCommandController.AuditLogDto toAuditLogDto(FinOps_Audit_Log__c logRec) {
        FinOpsCommandController.AuditLogDto dto = new FinOpsCommandController.AuditLogDto();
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

    private static FinOpsCommandController.AlertItem toAlertItem(FinOps_Audit_Log__c logRec) {
        FinOpsCommandController.AlertItem alert = new FinOpsCommandController.AlertItem();
        alert.id = logRec.Id;
        alert.severity = logRec.Severity__c;
        alert.botApiName = logRec.Bot_Api_Name__c;
        alert.message = logRec.Action_Taken__c;
        alert.occurredAt = logRec.Occurred_At__c;
        return alert;
    }
}

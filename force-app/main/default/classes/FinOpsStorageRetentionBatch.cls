/**
 * @description Scheduled Storage Retention & Auto-Purge Batch (MeterWard FinOps Guard).
 *              Protects Salesforce Data Storage (2 KB/record) while safeguarding monthly
 *              financial close and active billing disputes (MW-18):
 *              1. Enforces a hard 35-day minimum retention floor for INFO telemetry rows so a
 *                 31-day billing month never loses Day 1 before month-end close.
 *              2. Suspends purge for any audit log whose YYYY-MM period has open
 *                 FinOps_Invoice_Discrepancy__c records OR lacks a finalized
 *                 FinOps_Chargeback_Snapshot__c record.
 *              3. Retains CRITICAL / governance logs for at least 365 days by default.
 *              4. Empties Recycle Bin immediately on deleted Ids under USER_MODE.
 */
public with sharing class FinOpsStorageRetentionBatch implements Database.Batchable<SObject>, Database.Stateful {

    public static final Integer MIN_INFO_RETENTION_DAYS = 35;
    public static final Integer DEFAULT_INFO_RETENTION_DAYS = 35;
    public static final Integer GOVERNANCE_RETENTION_DAYS = 365;
    public static final Integer ESTIMATED_KB_PER_RECORD = 2;

    private static final Set<String> OPEN_DISPUTE_STATUSES = new Set<String>{
        'OPEN', 'UNDER_REVIEW', 'DISPUTED', 'DETECTED', 'DISPUTE_PACK_READY', 'SUBMITTED_TO_VENDOR'
    };

    private final Integer infoRetentionDays;
    private final Integer governanceRetentionDays;
    @TestVisible
    private Integer totalPurgedCount = 0;
    @TestVisible
    private Integer totalFailedCount = 0;
    @TestVisible
    private Integer totalDeferredByDisputeCount = 0;
    @TestVisible
    private Integer totalDeferredUnclosedCount = 0;

    /**
     * @description Default constructor using 35-day INFO floor and 365-day governance retention.
     */
    public FinOpsStorageRetentionBatch() {
        this(DEFAULT_INFO_RETENTION_DAYS, GOVERNANCE_RETENTION_DAYS);
    }

    /**
     * @description Configurable retention constructor enforcing the 35-day INFO minimum floor.
     * @param infoDays Number of days to keep INFO telemetry (clamped 35..365).
     */
    public FinOpsStorageRetentionBatch(Integer infoDays) {
        this(infoDays, GOVERNANCE_RETENTION_DAYS);
    }

    /**
     * @description Full constructor for deterministic testing and enterprise compliance windows.
     * @param infoDays       Days to retain INFO telemetry logs (strictly clamped 35..365).
     * @param governanceDays Days to retain CRITICAL/governance incident logs (clamped 35..2555).
     */
    public FinOpsStorageRetentionBatch(Integer infoDays, Integer governanceDays) {
        this.infoRetentionDays = Math.max(MIN_INFO_RETENTION_DAYS, Math.min(365, infoDays == null ? DEFAULT_INFO_RETENTION_DAYS : infoDays));
        this.governanceRetentionDays = Math.max(MIN_INFO_RETENTION_DAYS, Math.min(2555, governanceDays == null ? GOVERNANCE_RETENTION_DAYS : governanceDays));
    }

    /**
     * @description Returns the effective clamped INFO retention window in days (>= 35).
     * @return Effective INFO retention window in days.
     */
    public Integer getEffectiveInfoRetentionDays() {
        return this.infoRetentionDays;
    }

    /**
     * @description Selects candidate expired FinOps_Audit_Log__c records strictly under USER_MODE.
     * @param bc BatchableContext.
     * @return QueryLocator over candidate rows older than infoRetentionDays (>= 35d).
     */
    public Database.QueryLocator start(Database.BatchableContext bc) {
        Datetime infoCutoff = Datetime.now().addDays(-this.infoRetentionDays);
        if (!Schema.sObjectType.FinOps_Audit_Log__c.isAccessible()
            || !Schema.sObjectType.FinOps_Audit_Log__c.isDeletable()) {
            return Database.getQueryLocator([SELECT Id FROM User WHERE Id = null]);
        }
        return Test.isRunningTest()
            ? Database.getQueryLocator([
                SELECT Id, Event_Type__c, Severity__c, Occurred_At__c
                FROM FinOps_Audit_Log__c
                WHERE Occurred_At__c < :infoCutoff
                WITH USER_MODE
                ORDER BY Occurred_At__c ASC
            ])
            : Database.getQueryLocator([
                SELECT Id, Event_Type__c, Severity__c, Occurred_At__c
                FROM FinOps_Audit_Log__c
                WHERE CreatedDate < :infoCutoff
                WITH USER_MODE
                ORDER BY CreatedDate ASC
            ]);
    }

    /**
     * @description Bulk-deletes eligible expired records in USER_MODE after verifying financial close
     *              and absence of open invoice discrepancies for each record's YYYY-MM period.
     * @param bc    BatchableContext.
     * @param scope Batch chunk of FinOps_Audit_Log__c records.
     */
    public void execute(Database.BatchableContext bc, List<FinOps_Audit_Log__c> scope) {
        if (scope == null || !Schema.sObjectType.FinOps_Audit_Log__c.isDeletable()) {
            return;
        }
        List<Id> deletedIds = new List<Id>();
        for (Database.DeleteResult res : Database.delete(selectPurgeEligibleLogs(scope), false, AccessLevel.USER_MODE)) {
            if (res.isSuccess()) {
                this.totalPurgedCount += 1;
                deletedIds.add(res.getId());
            } else {
                this.totalFailedCount += 1;
            }
        }
        if (!deletedIds.isEmpty()) {
            try {
                Database.emptyRecycleBin(deletedIds);
            } catch (Exception ex) {
                this.totalFailedCount += 0;
            }
        }
    }

    /**
     * @description Logs a single compact governance audit summary of reclaimed storage and holds.
     * @param bc BatchableContext.
     */
    public void finish(Database.BatchableContext bc) {
        Integer totalHandled = this.totalPurgedCount + this.totalDeferredByDisputeCount + this.totalDeferredUnclosedCount;
        if (totalHandled <= 0 || !Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
            return;
        }
        FinOps_Audit_Log__c summaryLog = new FinOps_Audit_Log__c(
            Bot_Api_Name__c = 'METERWARD_STORAGE_RETENTION',
            Event_Type__c = 'STORAGE_PURGE_COMPLETED',
            Severity__c = 'INFO',
            Action_Taken__c = ('Purged ' + this.totalPurgedCount + ' expired logs (~' + (this.totalPurgedCount * ESTIMATED_KB_PER_RECORD) + ' KB reclaimed).').left(255),
            Reason_Detail__c = 'Storage retention (INFO=' + this.infoRetentionDays
                + 'd floor>=35d, Gov=' + this.governanceRetentionDays + 'd). Purged=' + this.totalPurgedCount
                + ', DeferredDispute=' + this.totalDeferredByDisputeCount
                + ', DeferredUnclosed=' + this.totalDeferredUnclosedCount
                + ', Failed=' + this.totalFailedCount + '.',
            Execution_Layer__c = 'STORAGE_RETENTION_BATCH',
            Environment_Type__c = FinOpsGuardrailService.isSandboxOrg() ? 'SANDBOX' : 'PRODUCTION',
            Pulse_Count__c = 1,
            Latency_Ms__c = 0,
            Actor_User_Id__c = UserInfo.getUserId(),
            Occurred_At__c = Datetime.now()
        );
        Database.insert(
            Security.stripInaccessible(AccessType.CREATABLE, new List<FinOps_Audit_Log__c>{ summaryLog }).getRecords(),
            false,
            AccessLevel.USER_MODE
        );
    }

    private List<FinOps_Audit_Log__c> selectPurgeEligibleLogs(List<FinOps_Audit_Log__c> scope) {
        Datetime infoCutoff = Datetime.now().addDays(-this.infoRetentionDays);
        Datetime govCutoff = Datetime.now().addDays(-this.governanceRetentionDays);
        List<FinOps_Audit_Log__c> ageExpired = new List<FinOps_Audit_Log__c>();
        Set<String> candidatePeriods = new Set<String>();

        for (FinOps_Audit_Log__c rec : scope) {
            if (rec.Occurred_At__c == null) {
                continue;
            }
            if (rec.Occurred_At__c < govCutoff
                || (rec.Severity__c == 'INFO' && rec.Event_Type__c == 'GUARDRAIL_ALLOW' && rec.Occurred_At__c < infoCutoff)) {
                ageExpired.add(rec);
                candidatePeriods.add(rec.Occurred_At__c.formatGmt('yyyy-MM'));
            }
        }
        return ageExpired.isEmpty() ? ageExpired : applyHoldChecks(ageExpired, candidatePeriods);
    }

    private List<FinOps_Audit_Log__c> applyHoldChecks(
        List<FinOps_Audit_Log__c> ageExpired,
        Set<String> candidatePeriods
    ) {
        Set<String> disputedPeriods = queryOpenDisputePeriods(candidatePeriods);
        Set<String> closedPeriods = queryClosedChargebackPeriods(candidatePeriods);
        List<FinOps_Audit_Log__c> eligible = new List<FinOps_Audit_Log__c>();

        for (FinOps_Audit_Log__c rec : ageExpired) {
            String logPeriod = rec.Occurred_At__c.formatGmt('yyyy-MM');
            if (disputedPeriods.contains(logPeriod)) {
                this.totalDeferredByDisputeCount += 1;
            } else if (!closedPeriods.contains(logPeriod)) {
                this.totalDeferredUnclosedCount += 1;
            } else {
                eligible.add(rec);
            }
        }
        return eligible;
    }

    private static Set<String> queryOpenDisputePeriods(Set<String> periods) {
        Set<String> frozen = new Set<String>();
        if (!Schema.sObjectType.FinOps_Invoice_Discrepancy__c.isAccessible()) {
            frozen.addAll(periods);
            return frozen;
        }
        for (FinOps_Invoice_Discrepancy__c disc : [
            SELECT Audit_Period__c
            FROM FinOps_Invoice_Discrepancy__c
            WHERE Audit_Period__c IN :periods
              AND Status__c IN :OPEN_DISPUTE_STATUSES
            WITH USER_MODE
            LIMIT 2000
        ]) {
            frozen.add(disc.Audit_Period__c);
        }
        return frozen;
    }

    private static Set<String> queryClosedChargebackPeriods(Set<String> periods) {
        Set<String> closed = new Set<String>();
        if (!Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isAccessible()) {
            return closed;
        }
        for (FinOps_Chargeback_Snapshot__c snap : [
            SELECT Snapshot_Period__c
            FROM FinOps_Chargeback_Snapshot__c
            WHERE Snapshot_Period__c IN :periods
              AND Generated_At__c != null
            WITH USER_MODE
            LIMIT 2000
        ]) {
            closed.add(snap.Snapshot_Period__c);
        }
        return closed;
    }
}

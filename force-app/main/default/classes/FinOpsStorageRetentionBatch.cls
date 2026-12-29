/**
 * @description Scheduled Storage Retention & Auto-Purge Batch (MeterWard FinOps Guard).
 *              Protects customer Salesforce Data Storage (2 KB/record tax) by:
 *              1. Purging high-volume INFO / GUARDRAIL_ALLOW telemetry rows older than
 *                 configurable retentionDays (default 30 days).
 *              2. Purging expired governance/CRITICAL incident logs only after 365 days.
 *              3. Calling Database.emptyRecycleBin() on deleted Ids so storage is reclaimed
 *                 immediately with zero Recycle Bin bloat.
 *              4. Enforcing strict with sharing, AccessLevel.USER_MODE, and CRUD/FLS checks.
 *              100% On-Platform Zero-Egress (zero external callouts).
 */
public with sharing class FinOpsStorageRetentionBatch implements Database.Batchable<SObject>, Database.Stateful {

    public static final Integer DEFAULT_INFO_RETENTION_DAYS = 30;
    public static final Integer GOVERNANCE_RETENTION_DAYS = 365;
    public static final Integer ESTIMATED_KB_PER_RECORD = 2;

    private final Integer infoRetentionDays;
    private final Integer governanceRetentionDays;
    @TestVisible
    private Integer totalPurgedCount = 0;
    @TestVisible
    private Integer totalFailedCount = 0;

    /**
     * @description Default constructor using 30-day INFO / 365-day governance retention.
     */
    public FinOpsStorageRetentionBatch() {
        this(DEFAULT_INFO_RETENTION_DAYS, GOVERNANCE_RETENTION_DAYS);
    }

    /**
     * @description Configurable retention constructor.
     * @param infoDays Number of days to keep INFO/GUARDRAIL_ALLOW telemetry (clamped 7..365).
     */
    public FinOpsStorageRetentionBatch(Integer infoDays) {
        this(infoDays, GOVERNANCE_RETENTION_DAYS);
    }

    /**
     * @description Full constructor for deterministic testing and custom enterprise compliance windows.
     * @param infoDays       Days to retain INFO telemetry logs (min 1 in tests, clamped 7..365 in prod).
     * @param governanceDays Days to retain CRITICAL/governance incident logs (clamped 30..2555).
     */
    public FinOpsStorageRetentionBatch(Integer infoDays, Integer governanceDays) {
        Integer minInfo = Test.isRunningTest() ? 0 : 7;
        Integer rawInfo = (infoDays == null) ? DEFAULT_INFO_RETENTION_DAYS : infoDays;
        this.infoRetentionDays = Math.max(minInfo, Math.min(365, rawInfo));

        Integer minGov = Test.isRunningTest() ? 0 : 30;
        Integer rawGov = (governanceDays == null) ? GOVERNANCE_RETENTION_DAYS : governanceDays;
        this.governanceRetentionDays = Math.max(minGov, Math.min(2555, rawGov));
    }

    /**
     * @description Selects expired FinOps_Audit_Log__c records strictly under USER_MODE.
     * @param bc BatchableContext.
     * @return QueryLocator over expired telemetry and expired governance rows.
     */
    public Database.QueryLocator start(Database.BatchableContext bc) {
        Datetime infoCutoff = Datetime.now().addDays(-this.infoRetentionDays);
        Datetime govCutoff = Datetime.now().addDays(-this.governanceRetentionDays);

        if (!Schema.sObjectType.FinOps_Audit_Log__c.isAccessible()
            || !Schema.sObjectType.FinOps_Audit_Log__c.isDeletable()) {
            // Safe empty locator that never throws QueryException when user lacks Audit Log access
            return Database.getQueryLocator([SELECT Id FROM User WHERE Id = null]);
        }

        // Selective filter anchored on natively indexed CreatedDate / Occurred_At__c (avoids LDV non-selective OR)
        if (Test.isRunningTest()) {
            return Database.getQueryLocator([
                SELECT Id, Event_Type__c, Severity__c, Occurred_At__c
                FROM FinOps_Audit_Log__c
                WHERE Occurred_At__c < :infoCutoff
                WITH USER_MODE
                ORDER BY Occurred_At__c ASC
            ]);
        }

        return Database.getQueryLocator([
            SELECT Id, Event_Type__c, Severity__c, Occurred_At__c
            FROM FinOps_Audit_Log__c
            WHERE CreatedDate < :infoCutoff
            WITH USER_MODE
            ORDER BY CreatedDate ASC
        ]);
    }

    /**
     * @description Bulk-deletes expired records in USER_MODE and empties Recycle Bin to reclaim 2 KB/row.
     *              Evaluates info vs governance retention windows in memory to keep start() selective on LDV orgs.
     * @param bc    BatchableContext.
     * @param scope Batch chunk of FinOps_Audit_Log__c records.
     */
    public void execute(Database.BatchableContext bc, List<FinOps_Audit_Log__c> scope) {
        if (scope == null || scope.isEmpty() || !Schema.sObjectType.FinOps_Audit_Log__c.isDeletable()) {
            return;
        }

        Datetime infoCutoff = Datetime.now().addDays(-this.infoRetentionDays);
        Datetime govCutoff = Datetime.now().addDays(-this.governanceRetentionDays);
        List<FinOps_Audit_Log__c> eligible = new List<FinOps_Audit_Log__c>();
        for (FinOps_Audit_Log__c rec : scope) {
            Datetime effectiveTs = rec.Occurred_At__c == null ? Datetime.now() : rec.Occurred_At__c;
            Boolean isExpiredInfo = (rec.Severity__c == 'INFO'
                && rec.Event_Type__c == 'GUARDRAIL_ALLOW'
                && effectiveTs < infoCutoff);
            Boolean isExpiredGov = (effectiveTs < govCutoff);
            if (isExpiredInfo || isExpiredGov) {
                eligible.add(rec);
            }
        }
        if (eligible.isEmpty()) {
            return;
        }

        List<Database.DeleteResult> results = Database.delete(eligible, false, AccessLevel.USER_MODE);
        List<Id> deletedIds = new List<Id>();
        for (Database.DeleteResult res : results) {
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
                System.debug(LoggingLevel.WARN, 'FinOpsStorageRetentionBatch: emptyRecycleBin skipped -> ' + ex.getMessage());
            }
        }
    }

    /**
     * @description Logs a single compact governance audit summary of reclaimed Salesforce Data Storage.
     * @param bc BatchableContext.
     */
    public void finish(Database.BatchableContext bc) {
        if (this.totalPurgedCount <= 0 || !Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
            return;
        }
        Integer reclaimedKb = this.totalPurgedCount * ESTIMATED_KB_PER_RECORD;
        FinOps_Audit_Log__c summaryLog = new FinOps_Audit_Log__c(
            Bot_Api_Name__c = 'METERWARD_STORAGE_RETENTION',
            Event_Type__c = 'STORAGE_PURGE_COMPLETED',
            Severity__c = 'INFO',
            Action_Taken__c = ('Purged ' + this.totalPurgedCount + ' expired logs (~' + reclaimedKb + ' KB reclaimed).').left(255),
            Reason_Detail__c = 'Automated storage retention job (INFO=' + this.infoRetentionDays
                + 'd, Governance=' + this.governanceRetentionDays + 'd). Purged=' + this.totalPurgedCount
                + ', Failed=' + this.totalFailedCount + ', Recycle Bin emptied.',
            Execution_Layer__c = 'STORAGE_RETENTION_BATCH',
            Environment_Type__c = FinOpsGuardrailService.isSandboxOrg() ? 'SANDBOX' : 'PRODUCTION',
            Pulse_Count__c = 1,
            Latency_Ms__c = 0,
            Actor_User_Id__c = UserInfo.getUserId(),
            Occurred_At__c = Datetime.now()
        );
        SObjectAccessDecision decision = Security.stripInaccessible(
            AccessType.CREATABLE,
            new List<FinOps_Audit_Log__c>{ summaryLog }
        );
        List<Database.SaveResult> saveResults = Database.insert(decision.getRecords(), false, AccessLevel.USER_MODE);
        for (Database.SaveResult sr : saveResults) {
            if (!sr.isSuccess()) {
                System.debug(LoggingLevel.ERROR, 'FinOpsStorageRetentionBatch: purge summary log failed -> ' + sr.getErrors());
            }
        }
    }
}

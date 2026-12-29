/**
 * @description Zero-Touch 2GP Post-Install Handler for MeterWard FinOps Guard.
 *              On fresh installation, initializes a safe Observe-Only org default
 *              FinOps_Circuit_State__c record (Is_Tripped__c = false) and idempotently
 *              schedules nightly storage retention pruning in a fail-soft manner so
 *              package installation never fails on restricted customer orgs.
 */
public with sharing class FinOpsPostInstallHandler implements InstallHandler {

    @TestVisible
    private static String lastRunOutcome;
    @TestVisible
    private static String lastHandledError;
    @TestVisible
    private static Boolean testForceScheduleFailure = false;

    /**
     * @description Executes automated safe-default initialization during 2GP package installation.
     * @param context Salesforce InstallContext supplying org metadata and previous package version.
     */
    public void onInstall(InstallContext context) {
        if (context != null && context.previousVersion() != null) {
            lastRunOutcome = 'UPGRADE_PRESERVED';
            return;
        }
        ensureSafeOrgDefaultCircuitState();
        scheduleNightlyRetentionSafely();
        lastRunOutcome = 'FRESH_INSTALL_INITIALIZED';
    }

    private static void ensureSafeOrgDefaultCircuitState() {
        try {
            FinOps_Circuit_State__c orgDefault = FinOps_Circuit_State__c.getOrgDefaults();
            if ((orgDefault != null && orgDefault.Id != null)
                || !Schema.sObjectType.FinOps_Circuit_State__c.isCreateable()) {
                return;
            }
            FinOps_Circuit_State__c safeState = new FinOps_Circuit_State__c(
                SetupOwnerId = UserInfo.getOrganizationId(),
                Is_Tripped__c = false,
                Active_Bot_Api_Name__c = 'OBSERVE_ONLY_READY',
                Hourly_Counter_Snapshot__c = 0,
                Daily_Credits_Snapshot__c = 0
            );
            SObjectAccessDecision decision = Security.stripInaccessible(
                AccessType.CREATABLE,
                new List<FinOps_Circuit_State__c>{ safeState }
            );
            Database.insert(decision.getRecords(), false, AccessLevel.USER_MODE);
        } catch (Exception ex) {
            lastHandledError = ex.getMessage();
        }
    }

    private static void scheduleNightlyRetentionSafely() {
        try {
            if (Test.isRunningTest() && testForceScheduleFailure == true) {
                throw new IllegalArgumentException('Simulated restricted scheduler environment.');
            }
            if (hasActiveRetentionJob()) {
                return;
            }
            FinOpsStorageRetentionScheduler.scheduleNightly(
                FinOpsStorageRetentionBatch.DEFAULT_INFO_RETENTION_DAYS
            );
        } catch (Exception ex) {
            lastHandledError = ex.getMessage();
        }
    }

    private static Boolean hasActiveRetentionJob() {
        if (!Schema.sObjectType.CronTrigger.isAccessible()) {
            return false;
        }
        List<CronTrigger> existing = [
            SELECT Id
            FROM CronTrigger
            WHERE CronJobDetail.Name = 'MeterWard_Nightly_Storage_Retention'
              AND State NOT IN ('DELETED', 'COMPLETE')
            WITH USER_MODE
            LIMIT 1
        ];
        return !existing.isEmpty();
    }
}

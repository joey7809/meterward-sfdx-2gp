/**
 * @description 2GP Post-Install Handler for MeterWard FinOps Guard (public with sharing per
 *              Code Analyzer AvoidGlobalInstallUninstallHandlers). On fresh installation,
 *              initializes a safe Observe-Only org default FinOps_Circuit_State__c record
 *              (inspecting Database.SaveResult explicitly) and idempotently schedules nightly
 *              storage retention pruning (verifying real CronTrigger registration).
 *              Sets lastRunOutcome = 'FRESH_INSTALL_DEGRADED' if ANY step fails, while staying
 *              fail-soft so package installation is never aborted on restricted customer orgs.
 */
public with sharing class FinOpsPostInstallHandler implements InstallHandler {

    @TestVisible
    private static String lastRunOutcome;
    @TestVisible
    private static String lastHandledError;
    @TestVisible
    private static Boolean testForceStateInsertFailure = false;
    @TestVisible
    private static Boolean testForceScheduleFailure = false;

    /**
     * @description Executes automated safe-default initialization during 2GP package installation.
     * @param context Salesforce InstallContext supplying org metadata and previous package version.
     */
    public void onInstall(InstallContext context) {
        lastHandledError = null;
        if (context != null && context.previousVersion() != null) {
            lastRunOutcome = 'UPGRADE_PRESERVED';
            return;
        }
        Boolean stateReady = ensureSafeOrgDefaultCircuitState();
        Boolean scheduleReady = scheduleNightlyRetentionSafely();
        lastRunOutcome = (stateReady && scheduleReady)
            ? 'FRESH_INSTALL_INITIALIZED'
            : 'FRESH_INSTALL_DEGRADED';
    }

    private static Boolean ensureSafeOrgDefaultCircuitState() {
        try {
            if (Test.isRunningTest() && testForceStateInsertFailure == true) {
                lastHandledError = 'Simulated FinOps_Circuit_State__c insert failure.';
                return false;
            }
            FinOps_Circuit_State__c orgDefault = FinOps_Circuit_State__c.getOrgDefaults();
            if (orgDefault != null && orgDefault.Id != null) {
                return true;
            }
            if (!Schema.sObjectType.FinOps_Circuit_State__c.isCreateable()) {
                lastHandledError = 'FinOps_Circuit_State__c is not creatable for install user.';
                return false;
            }
            return insertDefaultCircuitState();
        } catch (Exception ex) {
            lastHandledError = ex.getMessage();
            return false;
        }
    }

    private static Boolean insertDefaultCircuitState() {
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
        List<SObject> sanitized = decision.getRecords();
        if (sanitized.isEmpty()) {
            lastHandledError = 'FinOps_Circuit_State__c record stripped by FLS check.';
            return false;
        }
        List<Database.SaveResult> results = Database.insert(sanitized, false, AccessLevel.USER_MODE);
        if (results.isEmpty() || !results[0].isSuccess()) {
            lastHandledError = extractFirstError(results);
            return false;
        }
        return true;
    }

    private static Boolean scheduleNightlyRetentionSafely() {
        try {
            if (Test.isRunningTest() && testForceScheduleFailure == true) {
                throw new IllegalArgumentException('Simulated restricted scheduler environment.');
            }
            if (hasActiveRetentionJob()) {
                return true;
            }
            Id jobId = FinOpsStorageRetentionScheduler.scheduleNightly(
                FinOpsStorageRetentionBatch.DEFAULT_INFO_RETENTION_DAYS
            );
            Boolean verified = (jobId != null) && hasActiveRetentionJob();
            if (!verified) {
                lastHandledError = 'Nightly retention CronTrigger could not be verified after scheduling.';
            }
            return verified;
        } catch (Exception ex) {
            lastHandledError = ex.getMessage();
            return false;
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

    private static String extractFirstError(List<Database.SaveResult> results) {
        if (results == null || results.isEmpty() || results[0].getErrors().isEmpty()) {
            return 'FinOps_Circuit_State__c insert failed without error detail.';
        }
        return results[0].getErrors()[0].getMessage();
    }
}

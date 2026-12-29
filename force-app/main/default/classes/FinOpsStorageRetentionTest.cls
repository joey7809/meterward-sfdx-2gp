/**
 * @description Unit and bulk (200+ record) verification tests for FinOpsStorageRetentionBatch
 *              and FinOpsStorageRetentionScheduler.
 */
@IsTest
private class FinOpsStorageRetentionTest {

    @IsTest
    static void testPurgesExpiredInfoAndPreservesRecentAndCriticalLogs() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('ret1', 'FinOps_Guard_Admin');
        System.runAs(adminUser) {
            Datetime nowUtc = Datetime.now();
            List<FinOps_Audit_Log__c> seed = new List<FinOps_Audit_Log__c>();

            // 205 expired INFO / GUARDRAIL_ALLOW rows (45 days old -> must be purged at 30d window)
            for (Integer i = 0; i < 205; i++) {
                seed.add(new FinOps_Audit_Log__c(
                    Bot_Api_Name__c = 'Bulk_Test_Agent',
                    Event_Type__c = 'GUARDRAIL_ALLOW',
                    Severity__c = 'INFO',
                    Action_Taken__c = 'Bulk INFO log #' + i,
                    Credits_Observed__c = 20,
                    Estimated_Cost_USD__c = 0.10,
                    Execution_Layer__c = 'LAYER_1_INLINE_CACHE',
                    Environment_Type__c = 'PRODUCTION',
                    Pulse_Count__c = 5,
                    Occurred_At__c = nowUtc.addDays(-45)
                ));
            }

            // 2 recent INFO rows (5 days old -> must survive)
            for (Integer j = 0; j < 2; j++) {
                seed.add(new FinOps_Audit_Log__c(
                    Bot_Api_Name__c = 'Bulk_Test_Agent',
                    Event_Type__c = 'GUARDRAIL_ALLOW',
                    Severity__c = 'INFO',
                    Action_Taken__c = 'Recent INFO log #' + j,
                    Credits_Observed__c = 20,
                    Estimated_Cost_USD__c = 0.10,
                    Execution_Layer__c = 'LAYER_1_INLINE_CACHE',
                    Environment_Type__c = 'PRODUCTION',
                    Pulse_Count__c = 1,
                    Occurred_At__c = nowUtc.addDays(-5)
                ));
            }

            // 1 CRITICAL circuit trip log from 60 days ago -> must survive (< 365d governance window)
            seed.add(new FinOps_Audit_Log__c(
                Bot_Api_Name__c = 'Bulk_Test_Agent',
                Event_Type__c = 'BOT_DEACTIVATED',
                Severity__c = 'CRITICAL',
                Action_Taken__c = 'Layer 2 Kill Switch engaged.',
                Credits_Observed__c = 60000,
                Estimated_Cost_USD__c = 300,
                Execution_Layer__c = 'LAYER_2_KILL_SWITCH',
                Environment_Type__c = 'PRODUCTION',
                Pulse_Count__c = 1,
                Occurred_At__c = nowUtc.addDays(-60)
            ));

            // 1 expired governance log from 400 days ago -> must be purged (> 365d)
            seed.add(new FinOps_Audit_Log__c(
                Bot_Api_Name__c = 'Legacy_Agent',
                Event_Type__c = 'CIRCUIT_RESET',
                Severity__c = 'CRITICAL',
                Action_Taken__c = 'Old governance record beyond 365 days.',
                Credits_Observed__c = 0,
                Estimated_Cost_USD__c = 0,
                Execution_Layer__c = 'UI_COMMAND_CENTER',
                Environment_Type__c = 'PRODUCTION',
                Pulse_Count__c = 1,
                Occurred_At__c = nowUtc.addDays(-400)
            ));

            insert seed;

            Test.startTest();
            Database.executeBatch(new FinOpsStorageRetentionBatch(30, 365), 250);
            Test.stopTest();

            List<FinOps_Audit_Log__c> remaining = [
                SELECT Event_Type__c, Severity__c, Bot_Api_Name__c
                FROM FinOps_Audit_Log__c
            ];

            Integer infoRemaining = 0;
            Integer criticalRemaining = 0;
            Integer summaryLogged = 0;
            for (FinOps_Audit_Log__c rec : remaining) {
                if (rec.Event_Type__c == 'GUARDRAIL_ALLOW') {
                    infoRemaining += 1;
                } else if (rec.Event_Type__c == 'BOT_DEACTIVATED') {
                    criticalRemaining += 1;
                } else if (rec.Event_Type__c == 'STORAGE_PURGE_COMPLETED') {
                    summaryLogged += 1;
                }
            }

            System.assertEquals(2, infoRemaining, 'Only the 2 recent INFO rows should remain.');
            System.assertEquals(1, criticalRemaining, 'CRITICAL 60-day governance row must be preserved.');
            System.assertEquals(1, summaryLogged, 'Batch finish must write 1 compact purge audit summary.');
        }
    }

    @IsTest
    static void testSchedulerEnqueuesRetentionBatch() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('ret2', 'FinOps_Guard_Admin');
        System.runAs(adminUser) {
            Test.startTest();
            Id jobId = FinOpsStorageRetentionScheduler.scheduleNightly(30);
            Test.stopTest();

            System.assertNotEquals(null, jobId, 'Nightly retention scheduler should return a CronTrigger Id.');
            CronTrigger ct = [SELECT Id, CronExpression, State FROM CronTrigger WHERE Id = :jobId LIMIT 1];
            System.assertEquals(
                FinOpsStorageRetentionScheduler.DEFAULT_NIGHTLY_CRON,
                ct.CronExpression,
                'Cron expression must match default nightly schedule.'
            );
        }
    }
}

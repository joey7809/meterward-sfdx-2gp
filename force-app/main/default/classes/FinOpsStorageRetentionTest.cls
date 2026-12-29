/**
 * @description Unit and bulk (200+ record) verification tests for FinOpsStorageRetentionBatch
 *              and FinOpsStorageRetentionScheduler, proving the 35-day INFO minimum floor
 *              (31-day month protection) and purge suspension on open disputes or unclosed
 *              chargeback periods (MW-18).
 */
@IsTest
private class FinOpsStorageRetentionTest {

    private static FinOps_Chargeback_Snapshot__c buildClosedSnapshot(String period, String botName) {
        return new FinOps_Chargeback_Snapshot__c(
            Snapshot_Period__c = period,
            Department_Cost_Center__c = 'CC-2100-SERVICE',
            Business_Unit__c = 'Customer Operations',
            Bot_Api_Name__c = botName,
            Total_Actions__c = 100,
            Total_Flex_Credits__c = 2000,
            Allocated_Cost_USD__c = 10.00,
            Budget_USD__c = 100.00,
            Variance_USD__c = -90.00,
            Recommended_Contract_Model__c = 'FLEX_CREDITS_PAYGO',
            Focus_Export_Key__c = period + '|CC-2100-SERVICE|' + botName,
            Generated_At__c = Datetime.now()
        );
    }

    @IsTest
    static void testPurgesExpiredInfoInClosedPeriodsAndPreservesRecentAndCriticalLogs() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('ret1', 'FinOps_Guard_Admin');
        System.runAs(adminUser) {
            Datetime nowUtc = Datetime.now();
            Datetime expiredInfoTs = nowUtc.addDays(-45);
            Datetime expiredGovTs = nowUtc.addDays(-400);

            insert new List<FinOps_Chargeback_Snapshot__c>{
                buildClosedSnapshot(expiredInfoTs.formatGmt('yyyy-MM'), 'Bulk_Test_Agent'),
                buildClosedSnapshot(expiredGovTs.formatGmt('yyyy-MM'), 'Legacy_Agent')
            };

            List<FinOps_Audit_Log__c> seed = new List<FinOps_Audit_Log__c>();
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
                    Occurred_At__c = expiredInfoTs
                ));
            }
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
                Occurred_At__c = expiredGovTs
            ));
            insert seed;

            Test.startTest();
            Database.executeBatch(new FinOpsStorageRetentionBatch(35, 365), 250);
            Test.stopTest();

            Integer infoRemaining = 0;
            Integer criticalRemaining = 0;
            Integer summaryLogged = 0;
            for (FinOps_Audit_Log__c rec : [
                SELECT Event_Type__c, Severity__c, Bot_Api_Name__c
                FROM FinOps_Audit_Log__c
                WITH USER_MODE
            ]) {
                if (rec.Event_Type__c == 'GUARDRAIL_ALLOW') {
                    infoRemaining += 1;
                } else if (rec.Event_Type__c == 'BOT_DEACTIVATED') {
                    criticalRemaining += 1;
                } else if (rec.Event_Type__c == 'STORAGE_PURGE_COMPLETED') {
                    summaryLogged += 1;
                }
            }

            Assert.areEqual(2, infoRemaining, 'Only the 2 recent INFO rows should remain.');
            Assert.areEqual(1, criticalRemaining, 'CRITICAL 60-day governance row must be preserved.');
            Assert.areEqual(1, summaryLogged, 'Batch finish must write 1 compact purge audit summary.');
        }
    }

    @IsTest
    static void testEnforces35DayFloorProtecting31DayMonthClose() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('ret3', 'FinOps_Guard_Admin');
        System.runAs(adminUser) {
            Datetime nowUtc = Datetime.now();
            Datetime day31Ts = nowUtc.addDays(-31);
            Datetime day34Ts = nowUtc.addDays(-34);

            Set<String> periods = new Set<String>{
                day31Ts.formatGmt('yyyy-MM'),
                day34Ts.formatGmt('yyyy-MM')
            };
            List<FinOps_Chargeback_Snapshot__c> closedSnaps = new List<FinOps_Chargeback_Snapshot__c>();
            for (String p : periods) {
                closedSnaps.add(buildClosedSnapshot(p, 'Month_Close_Bot'));
            }
            insert closedSnaps;

            insert new List<FinOps_Audit_Log__c>{
                new FinOps_Audit_Log__c(
                    Bot_Api_Name__c = 'Month_Close_Bot',
                    Event_Type__c = 'GUARDRAIL_ALLOW',
                    Severity__c = 'INFO',
                    Action_Taken__c = 'Day 1 of 31-day month',
                    Credits_Observed__c = 40,
                    Execution_Layer__c = 'LAYER_1_INLINE_CACHE',
                    Occurred_At__c = day31Ts
                ),
                new FinOps_Audit_Log__c(
                    Bot_Api_Name__c = 'Month_Close_Bot',
                    Event_Type__c = 'GUARDRAIL_ALLOW',
                    Severity__c = 'INFO',
                    Action_Taken__c = 'Day 34 pre-floor log',
                    Credits_Observed__c = 40,
                    Execution_Layer__c = 'LAYER_1_INLINE_CACHE',
                    Occurred_At__c = day34Ts
                )
            };

            FinOpsStorageRetentionBatch batchJob = new FinOpsStorageRetentionBatch(30, 365);
            Assert.areEqual(
                35,
                batchJob.getEffectiveInfoRetentionDays(),
                'Requested 30-day INFO retention must be clamped to the 35-day minimum floor.'
            );

            Test.startTest();
            Database.executeBatch(batchJob, 200);
            Test.stopTest();

            Integer remainingCount = [
                SELECT COUNT()
                FROM FinOps_Audit_Log__c
                WHERE Bot_Api_Name__c = 'Month_Close_Bot'
                WITH USER_MODE
            ];
            Assert.areEqual(
                2,
                remainingCount,
                '35-day floor must prevent purging Day 1 of a 31-day month even when 30 days is requested.'
            );
        }
    }

    @IsTest
    static void testSuspendsPurgeOnOpenDisputeAndUnclosedChargebackPeriod() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('ret4', 'FinOps_Guard_Admin');
        System.runAs(adminUser) {
            Datetime disputedPeriodTs = Datetime.newInstanceGmt(2025, 10, 15, 12, 0, 0);
            Datetime unclosedPeriodTs = Datetime.newInstanceGmt(2025, 11, 15, 12, 0, 0);
            Datetime cleanClosedTs = Datetime.newInstanceGmt(2025, 12, 15, 12, 0, 0);

            // 2025-10 closed + OPEN dispute -> HOLD
            // 2025-11 NOT closed -> HOLD
            // 2025-12 closed + RESOLVED dispute -> PURGE
            insert new List<FinOps_Chargeback_Snapshot__c>{
                buildClosedSnapshot('2025-10', 'Dispute_Hold_Bot'),
                buildClosedSnapshot('2025-12', 'Clean_Closed_Bot')
            };

            insert new List<FinOps_Invoice_Discrepancy__c>{
                new FinOps_Invoice_Discrepancy__c(
                    Audit_Period__c = '2025-10',
                    Discrepancy_Type__c = 'DATA360_REGRESSION',
                    Severity__c = 'HIGH',
                    Status__c = 'UNDER_REVIEW',
                    Resource_Api_Name__c = 'Dispute_Hold_Bot',
                    Disputed_Amount_USD__c = 500.00,
                    Detected_At__c = disputedPeriodTs
                ),
                new FinOps_Invoice_Discrepancy__c(
                    Audit_Period__c = '2025-12',
                    Discrepancy_Type__c = 'DATA360_REGRESSION',
                    Severity__c = 'LOW',
                    Status__c = 'RESOLVED_CREDITED',
                    Resource_Api_Name__c = 'Clean_Closed_Bot',
                    Disputed_Amount_USD__c = 50.00,
                    Detected_At__c = cleanClosedTs
                )
            };

            insert new List<FinOps_Audit_Log__c>{
                new FinOps_Audit_Log__c(
                    Bot_Api_Name__c = 'Dispute_Hold_Bot',
                    Event_Type__c = 'GUARDRAIL_ALLOW',
                    Severity__c = 'INFO',
                    Action_Taken__c = 'Disputed period log',
                    Credits_Observed__c = 100,
                    Execution_Layer__c = 'LAYER_1_INLINE_CACHE',
                    Occurred_At__c = disputedPeriodTs
                ),
                new FinOps_Audit_Log__c(
                    Bot_Api_Name__c = 'Unclosed_Period_Bot',
                    Event_Type__c = 'GUARDRAIL_ALLOW',
                    Severity__c = 'INFO',
                    Action_Taken__c = 'Unclosed period log',
                    Credits_Observed__c = 100,
                    Execution_Layer__c = 'LAYER_1_INLINE_CACHE',
                    Occurred_At__c = unclosedPeriodTs
                ),
                new FinOps_Audit_Log__c(
                    Bot_Api_Name__c = 'Clean_Closed_Bot',
                    Event_Type__c = 'GUARDRAIL_ALLOW',
                    Severity__c = 'INFO',
                    Action_Taken__c = 'Closed non-disputed log',
                    Credits_Observed__c = 100,
                    Execution_Layer__c = 'LAYER_1_INLINE_CACHE',
                    Occurred_At__c = cleanClosedTs
                )
            };

            Test.startTest();
            Database.executeBatch(new FinOpsStorageRetentionBatch(35, 365), 200);
            Test.stopTest();

            Set<String> survivingBots = new Set<String>();
            for (FinOps_Audit_Log__c rec : [
                SELECT Bot_Api_Name__c
                FROM FinOps_Audit_Log__c
                WHERE Event_Type__c = 'GUARDRAIL_ALLOW'
                WITH USER_MODE
            ]) {
                survivingBots.add(rec.Bot_Api_Name__c);
            }

            Assert.isTrue(survivingBots.contains('Dispute_Hold_Bot'), 'Open UNDER_REVIEW discrepancy must suspend purge for 2025-10.');
            Assert.isTrue(survivingBots.contains('Unclosed_Period_Bot'), 'Missing chargeback snapshot must suspend purge for 2025-11.');
            Assert.isFalse(survivingBots.contains('Clean_Closed_Bot'), 'Closed 2025-12 period with only RESOLVED_CREDITED discrepancy must be purged.');
        }
    }

    @IsTest
    static void testSchedulerEnqueuesRetentionBatch() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('ret2', 'FinOps_Guard_Admin');
        System.runAs(adminUser) {
            Test.startTest();
            Id jobId = FinOpsStorageRetentionScheduler.scheduleNightly(30);
            Test.stopTest();

            Assert.isNotNull(jobId, 'Nightly retention scheduler should return a CronTrigger Id.');
            CronTrigger ct = [SELECT Id, CronExpression, State FROM CronTrigger WHERE Id = :jobId LIMIT 1];
            Assert.areEqual(
                FinOpsStorageRetentionScheduler.DEFAULT_NIGHTLY_CRON,
                ct.CronExpression,
                'Cron expression must match default nightly schedule.'
            );
        }
    }
}

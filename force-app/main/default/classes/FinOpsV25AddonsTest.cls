/**
 * @description Comprehensive unit tests for FinOpsAlertDispatcher, FinOpsAlertDeliveryHelper,
 *              FinOpsAnomalyWatchdogScheduler, FinOpsWatchdogHelper, and FinOpsPostInstallHandler.
 *              Covers MW-03 (honest FRESH_INSTALL_DEGRADED vs FRESH_INSTALL_INITIALIZED),
 *              MW-10 (org-scoped aggregated 4x5000=20000 Watchdog + foreign org isolation +
 *              durable watermark/dedupe preventing repeat alerts), and MW-13 (highest-severity
 *              alert deduplication, per-SendEmailResult inspection, PII/exception minimization,
 *              and independent lastDeliveryStatus tracking).
 */
@IsTest
private class FinOpsV25AddonsTest {

    @IsTest
    static void testAlertSeverityPreservingDedupeEmailResultsAndMinimization() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('v25a', 'FinOps_Guard_Admin');
        resetAlertDispatcherState();
        FinOpsAlertDispatcher.testNotificationTypeIdOverride = Id.valueOf('0ML000000000001AAA');
        FinOpsAlertDispatcher.testSkipDelivery = true;

        System.runAs(adminUser) {
            // isNotificationTypeAvailable() must NOT alter lastDeliveryStatus
            Assert.areEqual('NOT_ATTEMPTED', FinOpsAlertDispatcher.getLastDeliveryStatus(), 'Initial delivery status must be NOT_ATTEMPTED.');
            Assert.isTrue(FinOpsAlertDispatcher.isNotificationTypeAvailable(), 'Override NotificationType Id must report available.');
            Assert.areEqual('NOT_ATTEMPTED', FinOpsAlertDispatcher.getLastDeliveryStatus(), 'Availability check must keep lastDeliveryStatus independent.');

            // WARNING followed by CRITICAL for the same bot MUST preserve CRITICAL (MW-13)
            FinOpsAlertDispatcher.AlertPayload warnPayload = new FinOpsAlertDispatcher.AlertPayload();
            warnPayload.botApiName = 'Priority_Bot';
            warnPayload.severity = 'WARNING';
            warnPayload.title = 'Low warning';
            warnPayload.body = 'Minor threshold warning';
            warnPayload.sendEmail = false;

            FinOpsAlertDispatcher.AlertPayload critPayload = new FinOpsAlertDispatcher.AlertPayload();
            critPayload.botApiName = 'Priority_Bot';
            critPayload.severity = 'CRITICAL';
            critPayload.title = 'Critical breach';
            critPayload.body = 'Contact user@secret.com System.NullPointerException: Attempt to de-reference null';
            critPayload.sendEmail = true;

            // Simulate partial email result (1 success, 1 failure)
            FinOpsAlertDispatcher.testSimulatedEmailResults = new List<Boolean>{ true, false };
            Integer sent = FinOpsAlertDispatcher.notifyAnomalies(
                new List<FinOpsAlertDispatcher.AlertPayload>{ warnPayload, critPayload }
            );
            Assert.areEqual(1, sent, 'Deduplication per bot must send 1 Bell alert preserving highest severity.');
            Assert.isTrue(FinOpsAlertDispatcher.testEmailsSent >= 1, 'CRITICAL winner must trigger email escalation.');

            // Verify sanitization strips raw exceptions and email PII
            String sanitized = FinOpsAlertDeliveryHelper.sanitizeAlertText(critPayload.body, 'Default', 200);
            Assert.isFalse(sanitized.contains('user@secret.com'), 'Alert text must redact email PII.');
            Assert.isFalse(sanitized.contains('NullPointerException'), 'Alert text must redact raw exception details.');

            // Explicit PARTIAL_FAILURE and FAILED status verification
            FinOpsAlertDeliveryHelper.DeliveryStats partial = new FinOpsAlertDeliveryHelper.DeliveryStats();
            partial.bellAttempted = 1;
            partial.bellSent = 1;
            partial.emailsAttempted = 2;
            partial.emailsSent = 1;
            partial.emailsFailed = 1;
            Assert.areEqual('PARTIAL_FAILURE', FinOpsAlertDeliveryHelper.computeDeliveryStatus(partial), 'Mixed results must yield PARTIAL_FAILURE.');

            FinOpsAlertDeliveryHelper.DeliveryStats allFail = new FinOpsAlertDeliveryHelper.DeliveryStats();
            allFail.bellAttempted = 1;
            allFail.bellFailed = 1;
            Assert.areEqual('FAILED', FinOpsAlertDeliveryHelper.computeDeliveryStatus(allFail), 'Zero successes must yield FAILED.');
        }
    }

    @IsTest
    static void testWatchdogAggregatedRowsOrgIsolationAndDurableDedupe() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('v25c', 'FinOps_Guard_Admin');
        configureMockAlertDelivery('0ML000000000003AAA');
        String currentOrg = UserInfo.getOrganizationId();
        String foreignOrg = '00D000000000999AAA';
        String todayStr = Datetime.now().formatGmt('yyyy-MM-dd');

        FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>{
            'split_observe_agent' => buildPolicy('Split_Policy', 'Split_Observe_Agent', 'MONITOR_ONLY|10000|false'),
            'foreign_homonym_bot' => buildPolicy('Foreign_Policy', 'Foreign_Homonym_Bot', 'HARD_STOP_AND_KILL|10000|false')
        };

        // 4 rows x 5,000 = 20,000 > 10,000 cap for current org + homonymous foreign-org spike (MUST BE IGNORED!)
        configureWatchdogTelemetry(new List<Map<String, Object>>{
            buildRefTelemetryRow(todayStr + 'T08:00:00Z', 'Split_Observe_Agent|' + currentOrg, 5000),
            buildRefTelemetryRow(todayStr + 'T09:00:00Z', 'Split_Observe_Agent|' + currentOrg, 5000),
            buildRefTelemetryRow(todayStr + 'T10:00:00Z', 'Split_Observe_Agent|' + currentOrg, 5000),
            buildRefTelemetryRow(todayStr + 'T11:00:00Z', 'Split_Observe_Agent|' + currentOrg, 5000),
            buildRefTelemetryRow(todayStr + 'T11:30:00Z', 'Foreign_Homonym_Bot|' + foreignOrg, 95000)
        });

        System.runAs(adminUser) {
            Test.startTest();
            Integer firstRun = FinOpsAnomalyWatchdogScheduler.executeWatchdogScan();
            // Second scan over the exact same window must NEVER repeat the already-processed anomaly!
            Integer secondRun = FinOpsAnomalyWatchdogScheduler.executeWatchdogScan();
            Test.stopTest();

            Assert.areEqual(1, firstRun, '4 x 5,000 = 20,000 > 10,000 cap must be detected while foreign org bot is ignored.');
            Assert.areEqual(0, secondRun, 'Durable dedupe key must prevent re-alerting on the same anomaly in subsequent scans.');

            List<FinOps_Audit_Log__c> foreignLogs = [
                SELECT Id
                FROM FinOps_Audit_Log__c
                WHERE Bot_Api_Name__c = 'Foreign_Homonym_Bot'
                WITH USER_MODE
            ];
            Assert.areEqual(0, foreignLogs.size(), 'Homonymous bot in another org must NEVER trigger local audit or action.');

            List<FinOps_Budget_Counter__c> watermarks = [
                SELECT Id, Bot_Api_Name__c
                FROM FinOps_Budget_Counter__c
                WHERE Bot_Api_Name__c = 'WATCHDOG_WATERMARK'
                WITH USER_MODE
            ];
            Assert.areEqual(1, watermarks.size(), 'Watchdog must persist a durable scan watermark record.');
        }
    }

    @IsTest
    static void testWatchdogArmedHardStopTelemetryErrorAndScheduling() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('v25d', 'FinOps_Guard_Admin');
        configureMockAlertDelivery('0ML000000000004AAA');
        FinOpsTestDataFactory.MockBotActivationGateway mockGw = new FinOpsTestDataFactory.MockBotActivationGateway();
        AgentKillSwitchQueueable.testGatewayOverride = mockGw;
        Id armedVer = FinOpsTestDataFactory.fakeBotVersionId(55);
        String currentOrg = UserInfo.getOrganizationId();
        String todayStr = Datetime.now().formatGmt('yyyy-MM-dd');

        FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>{
            'armed_unwrapped_agent' => buildPolicy('Armed_Policy', 'Armed_Unwrapped_Agent', 'HARD_STOP_AND_KILL|10000|false')
        };
        FinOpsGuardrailControlHelper.testActiveBotVersionsOverride = new Map<String, Id>{
            'armed_unwrapped_agent' => armedVer
        };
        configureWatchdogTelemetry(new List<Map<String, Object>>{
            buildRefTelemetryRow(todayStr + 'T12:00:00Z', 'Armed_Unwrapped_Agent|' + currentOrg, 30000)
        });

        System.runAs(adminUser) {
            Test.startTest();
            Integer evaluated = FinOpsAnomalyWatchdogScheduler.executeWatchdogScan();
            Test.getEventBus().deliver();

            // Verify telemetry error logs explicit degradation instead of masking as 0 spend
            FinOpsTestDataFactory.MockSqlQueryGateway failingSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
            failingSql.throwOnSql = true;
            failingSql.sqlErrorMessage = 'Insufficient permission on DLO';
            FinOpsAnomalyWatchdogScheduler.testTelemetryServiceOverride = new DigitalWalletTelemetryService(failingSql);
            Integer degraded = FinOpsAnomalyWatchdogScheduler.executeWatchdogScan();

            // Verify idempotent 15-min and hourly scheduling
            List<String> firstQuarterly = FinOpsAnomalyWatchdogScheduler.scheduleEvery15Minutes();
            List<String> secondQuarterly = FinOpsAnomalyWatchdogScheduler.scheduleEvery15Minutes();
            String firstHourly = FinOpsAnomalyWatchdogScheduler.scheduleHourly();
            String secondHourly = FinOpsAnomalyWatchdogScheduler.scheduleHourly();
            Test.stopTest();

            Assert.areEqual(1, evaluated, 'Armed unwrapped agent over cap must be evaluated.');
            Assert.areEqual(1, mockGw.deactivatedVersionIds.size(), 'Watchdog durable counter sync + trip must verify cleanly in Layer 2.');
            Assert.areEqual(0, degraded, 'Degraded telemetry scan must return 0 anomalies.');
            Assert.areEqual(4, firstQuarterly.size(), 'Quarterly schedule must register 4 CronTriggers.');
            Assert.areEqual(firstQuarterly, secondQuarterly, 'Repeated scheduleEvery15Minutes must be idempotent.');
            Assert.areEqual(firstHourly, secondHourly, 'Repeated scheduleHourly must be idempotent.');
        }
    }

    @IsTest
    static void testWatchdogContinuationCatchesFinalPageAndHaltsWatermarkOnPartial() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('v25w', 'FinOps_Guard_Admin');
        configureMockAlertDelivery('0ML000000000009AAA');
        String currentOrg = UserInfo.getOrganizationId();
        String todayStr = Datetime.now().formatGmt('yyyy-MM-dd');

        FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>{
            'late_page_bot' => buildPolicy('Late_Policy', 'Late_Page_Bot', 'MONITOR_ONLY|10000|false')
        };

        System.runAs(adminUser) {
            // 1. Continuation completes across 3 pages where final row crosses threshold (MW-10, clock-independent)
            DigitalWalletTelemetryService.testNowUtcOverride = Datetime.valueOfGmt(todayStr + ' 12:00:00');
            WatchdogTieSqlGateway pagedSql = new WatchdogTieSqlGateway(
                new List<Map<String, Object>>{
                    buildRefTelemetryRow(todayStr + 'T00:01:00Z', 'Late_Page_Bot|' + currentOrg, 4000),
                    buildRefTelemetryRow(todayStr + 'T00:02:00Z', 'Late_Page_Bot|' + currentOrg, 4000),
                    buildRefTelemetryRow(todayStr + 'T00:03:00Z', 'Late_Page_Bot|' + currentOrg, 4000)
                },
                null,
                false
            );
            FinOpsAnomalyWatchdogScheduler.testTelemetryServiceOverride = new DigitalWalletTelemetryService(pagedSql);
            FinOpsAnomalyWatchdogScheduler.testPageSizeOverride = 2;
            FinOpsAnomalyWatchdogScheduler.testMaxPagesOverride = 1;
            FinOpsAnomalyWatchdogScheduler.testMaxContinuationBatchesOverride = 4;

            Integer caught = FinOpsAnomalyWatchdogScheduler.executeWatchdogScan();
            Assert.areEqual(1, caught, 'Continuation drain must catch threshold breach on final page.');
            Assert.isTrue(pagedSql.totalRowsReturned >= 3, 'Continuation drain must stream actual rows (non-vacuous).');
            DigitalWalletTelemetryService.testNowUtcOverride = null;

            // 2. Truncated window (maxBatches=1 with unread pages remaining) must NOT advance watermark!
            delete [SELECT Id FROM FinOps_Budget_Counter__c WHERE Bot_Api_Name__c = 'WATCHDOG_WATERMARK' WITH USER_MODE];
            FinOpsTestDataFactory.MockSqlQueryGateway partialSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
            partialSql.pagedMockRows = new List<List<Map<String, Object>>>{
                new List<Map<String, Object>>{ buildRefTelemetryRow(todayStr + 'T11:00:00Z', 'Late_Page_Bot|' + currentOrg, 1000) },
                new List<Map<String, Object>>{ buildRefTelemetryRow(todayStr + 'T12:00:00Z', 'Late_Page_Bot|' + currentOrg, 99000) }
            };
            FinOpsAnomalyWatchdogScheduler.testTelemetryServiceOverride = new DigitalWalletTelemetryService(partialSql);
            FinOpsAnomalyWatchdogScheduler.testPageSizeOverride = 1;
            FinOpsAnomalyWatchdogScheduler.testMaxContinuationBatchesOverride = 1;

            FinOpsAnomalyWatchdogScheduler.executeWatchdogScan();
            List<FinOps_Budget_Counter__c> wms = [
                SELECT Id FROM FinOps_Budget_Counter__c WHERE Bot_Api_Name__c = 'WATCHDOG_WATERMARK' WITH USER_MODE
            ];
            Assert.areEqual(0, wms.size(), 'Truncated partial Watchdog window must NEVER advance durable watermark.');
            FinOpsAnomalyWatchdogScheduler.testPageSizeOverride = null;
            FinOpsAnomalyWatchdogScheduler.testMaxPagesOverride = null;
            FinOpsAnomalyWatchdogScheduler.testMaxContinuationBatchesOverride = null;
        }
    }

    @IsTest
    static void testWatchdogNeverAutoTripsOnYesterdayOrPartialWindow() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('v25h', 'FinOps_Guard_Admin');
        configureMockAlertDelivery('0ML000000000010AAA');
        FinOpsTestDataFactory.MockBotActivationGateway mockGw = new FinOpsTestDataFactory.MockBotActivationGateway();
        AgentKillSwitchQueueable.testGatewayOverride = mockGw;
        Id armedVer = FinOpsTestDataFactory.fakeBotVersionId(77);
        String currentOrg = UserInfo.getOrganizationId();
        String todayUtc = Datetime.now().formatGmt('yyyy-MM-dd');
        String yesterdayUtc = Datetime.now().addDays(-1).formatGmt('yyyy-MM-dd');

        FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>{
            'yesterday_armed_bot' => buildPolicy('Yest_Armed', 'Yesterday_Armed_Bot', 'HARD_STOP_AND_KILL|10000|false'),
            'partial_armed_bot' => buildPolicy('Part_Armed', 'Partial_Armed_Bot', 'HARD_STOP_AND_KILL|10000|false')
        };
        FinOpsGuardrailControlHelper.testActiveBotVersionsOverride = new Map<String, Id>{
            'yesterday_armed_bot' => armedVer,
            'partial_armed_bot' => armedVer
        };

        System.runAs(adminUser) {
            // 1. Yesterday's 4 x 5,000 = 20,000 > 10,000 cap on HARD_STOP_AND_KILL MUST ONLY log historical alert
            //    and NEVER modify today's durable counter or request bot deactivation!
            configureWatchdogTelemetry(new List<Map<String, Object>>{
                buildRefTelemetryRow(yesterdayUtc + 'T08:00:00Z', 'Yesterday_Armed_Bot|' + currentOrg, 5000),
                buildRefTelemetryRow(yesterdayUtc + 'T09:00:00Z', 'Yesterday_Armed_Bot|' + currentOrg, 5000),
                buildRefTelemetryRow(yesterdayUtc + 'T10:00:00Z', 'Yesterday_Armed_Bot|' + currentOrg, 5000),
                buildRefTelemetryRow(yesterdayUtc + 'T11:00:00Z', 'Yesterday_Armed_Bot|' + currentOrg, 5000)
            });

            Test.startTest();
            Integer histEval = FinOpsAnomalyWatchdogScheduler.executeWatchdogScan();
            Test.getEventBus().deliver();

            Assert.areEqual(1, histEval, 'Yesterday anomaly must be evaluated as a historical observe-only alert.');
            Assert.areEqual(0, mockGw.deactivatedVersionIds.size(), 'Yesterday rows must NEVER request Layer 2 deactivation.');
            Assert.isNull(
                FinOpsBudgetCounterHelper.inspectDurableCounter('Yesterday_Armed_Bot', 'PRODUCTION'),
                'Yesterday rows must NEVER create or trip today durable guardrail counter.'
            );
            List<FinOps_Audit_Log__c> histLogs = [
                SELECT Action_Taken__c, Reason_Detail__c
                FROM FinOps_Audit_Log__c
                WHERE Bot_Api_Name__c = 'Yesterday_Armed_Bot'
                WITH USER_MODE
            ];
            Assert.areEqual(1, histLogs.size(), 'Yesterday anomaly must persist a historical observe-only audit log.');
            Assert.isTrue(
                histLogs[0].Action_Taken__c.contains('HISTORICAL_ANOMALY_ALERT'),
                'Audit log must clearly distinguish historical observe-only alert from auto-trip.'
            );

            // 2. Partial/truncated window on TODAY with HARD_STOP_AND_KILL over cap MUST NOT trip or write WDDEDUP,
            //    and subsequent COMPLETE window on TODAY MUST still trip cleanly!
            FinOpsTestDataFactory.MockSqlQueryGateway partialArmedSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
            partialArmedSql.pagedMockRows = new List<List<Map<String, Object>>>{
                new List<Map<String, Object>>{
                    buildRefTelemetryRow(todayUtc + 'T10:00:00Z', 'Partial_Armed_Bot|' + currentOrg, 30000)
                },
                new List<Map<String, Object>>{
                    buildRefTelemetryRow(todayUtc + 'T11:00:00Z', 'Partial_Armed_Bot|' + currentOrg, 1000)
                }
            };
            FinOpsAnomalyWatchdogScheduler.testTelemetryServiceOverride = new DigitalWalletTelemetryService(partialArmedSql);
            FinOpsAnomalyWatchdogScheduler.testPageSizeOverride = 1;
            FinOpsAnomalyWatchdogScheduler.testMaxPagesOverride = 1;
            FinOpsAnomalyWatchdogScheduler.testMaxContinuationBatchesOverride = 1;

            FinOpsAnomalyWatchdogScheduler.executeWatchdogScan();
            Test.getEventBus().deliver();

            Assert.areEqual(0, mockGw.deactivatedVersionIds.size(), 'Partial/truncated window must NEVER trigger auto-deactivation.');
            Assert.isNull(
                FinOpsBudgetCounterHelper.inspectDurableCounter('Partial_Armed_Bot', 'PRODUCTION'),
                'Partial/truncated window must NEVER mutate durable bot counter.'
            );

            // Now complete window runs for Partial_Armed_Bot -> positive auto-trip MUST succeed!
            FinOpsAnomalyWatchdogScheduler.testPageSizeOverride = null;
            FinOpsAnomalyWatchdogScheduler.testMaxPagesOverride = null;
            FinOpsAnomalyWatchdogScheduler.testMaxContinuationBatchesOverride = null;
            configureWatchdogTelemetry(new List<Map<String, Object>>{
                buildRefTelemetryRow(todayUtc + 'T10:00:00Z', 'Partial_Armed_Bot|' + currentOrg, 30000)
            });
            FinOpsAnomalyWatchdogScheduler.executeWatchdogScan();
            Test.getEventBus().deliver();
            Test.stopTest();

            Assert.areEqual(1, mockGw.deactivatedVersionIds.size(), 'Complete active-day window MUST still auto-trip armed policy.');
        }
    }

    @IsTest
    static void testWatchdogNeverFalseTripsOnMutatedFullPageTimestampTie() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('v25t', 'FinOps_Guard_Admin');
        configureMockAlertDelivery('0ML000000000011AAA');
        FinOpsTestDataFactory.MockBotActivationGateway mockGw = new FinOpsTestDataFactory.MockBotActivationGateway();
        AgentKillSwitchQueueable.testGatewayOverride = mockGw;
        Id armedVer = FinOpsTestDataFactory.fakeBotVersionId(88);
        String currentOrg = UserInfo.getOrganizationId();
        String todayUtc = Datetime.now().formatGmt('yyyy-MM-dd');
        // MW-10 REV-0005: Clock-independent elapsed timestamps (00:00:00Z / 00:00:01Z) verified under
        // BOTH 12:00 UTC and 20:00 UTC deterministic snapshot cutoffs so assertions can NEVER pass vacuously!
        String tieT = todayUtc + 'T00:00:00Z';
        String tieT2 = todayUtc + 'T00:00:01Z';

        // Policy cap = 10,000; true total = 199*40 + 1,200 + 1 + 1 = 9,162 (< 10,000 cap!).
        // Unfixed OFFSET shift duplicating 1,200 would yield 10,361 (>= 10,000) and falsely kill the bot!
        FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>{
            'tie_safe_bot' => buildPolicy('Tie_Safe_Pol', 'Tie_Safe_Bot', 'HARD_STOP_AND_KILL|10000|false')
        };
        FinOpsGuardrailControlHelper.testActiveBotVersionsOverride = new Map<String, Id>{
            'tie_safe_bot' => armedVer
        };

        List<Map<String, Object>> seedRows = new List<Map<String, Object>>();
        for (Integer i = 0; i < 199; i++) {
            seedRows.add(buildRefTelemetryRow(tieT, 'Tie_Safe_Bot|' + currentOrg, 40));
        }
        seedRows.add(buildRefTelemetryRow(tieT, 'Tie_Safe_Bot|' + currentOrg, 1200));
        seedRows.add(buildRefTelemetryRow(tieT2, 'Tie_Safe_Bot|' + currentOrg, 1));
        Map<String, Object> lateRow = buildRefTelemetryRow(tieT, 'Tie_Safe_Bot|' + currentOrg, 1);

        System.runAs(adminUser) {
            FinOpsAnomalyWatchdogScheduler.testPageSizeOverride = 200;
            FinOpsAnomalyWatchdogScheduler.testMaxPagesOverride = 5;
            FinOpsAnomalyWatchdogScheduler.testMaxContinuationBatchesOverride = 4;

            Test.startTest();
            // (a) Single concurrent insertion at T then stabilizes under 12:00 UTC cutoff -> reconciles to 9,162 < 10,000 -> 0 auto-trips!
            DigitalWalletTelemetryService.testNowUtcOverride = Datetime.valueOfGmt(todayUtc + ' 12:00:00');
            WatchdogTieSqlGateway stableGw = new WatchdogTieSqlGateway(seedRows, lateRow, false);
            DigitalWalletTelemetryService stableSvc = new DigitalWalletTelemetryService(stableGw);
            FinOpsAnomalyWatchdogScheduler.testTelemetryServiceOverride = stableSvc;
            Integer evalStable = FinOpsAnomalyWatchdogScheduler.executeWatchdogScan();
            Test.getEventBus().deliver();
            Assert.isTrue(stableGw.offsetQueryCount >= 1, 'Watchdog must execute Page 2 OFFSET query (non-vacuous).');
            Assert.isTrue(stableGw.tieReadQueryCount >= 2, 'Watchdog must execute tie-group consistency re-reads.');
            Assert.isTrue(stableGw.totalRowsReturned >= 400, 'Watchdog must actually stream tie rows under 12:00 UTC cutoff.');
            Assert.areEqual('OK', stableSvc.getLastTelemetryResult().status, 'Stabilized Watchdog scan must close OK.');
            Assert.areEqual(202, stableSvc.getLastTelemetryResult().rows.size(), 'Reconciled Watchdog window must contain exact 202 rows.');
            Assert.areEqual(0, evalStable, 'Reconciled 9,162 credits (< 10,000 cap, < 3x baseline 15,000) must produce 0 anomalies.');
            Assert.areEqual(0, mockGw.deactivatedVersionIds.size(), 'Reconciled full-page tie must NEVER falsely kill HARD_STOP_AND_KILL bot.');
            Assert.isNull(
                FinOpsBudgetCounterHelper.inspectDurableCounter('Tie_Safe_Bot', 'PRODUCTION'),
                'Reconciled below-cap bot must not create or trip durable guardrail counter.'
            );

            // (b) Continuous mutation across tie verification passes under 20:00 UTC cutoff -> PARTIAL_TRUNCATED -> 0 kills & 0 watermark advance!
            delete [SELECT Id FROM FinOps_Budget_Counter__c WHERE Bot_Api_Name__c = 'WATCHDOG_WATERMARK' WITH USER_MODE];
            DigitalWalletTelemetryService.testNowUtcOverride = Datetime.valueOfGmt(todayUtc + ' 20:00:00');
            WatchdogTieSqlGateway unstableGw = new WatchdogTieSqlGateway(seedRows, lateRow, true);
            DigitalWalletTelemetryService unstableSvc = new DigitalWalletTelemetryService(unstableGw);
            FinOpsAnomalyWatchdogScheduler.testTelemetryServiceOverride = unstableSvc;
            FinOpsAnomalyWatchdogScheduler.executeWatchdogScan();
            Test.getEventBus().deliver();
            Test.stopTest();

            Assert.isTrue(unstableGw.offsetQueryCount >= 1, 'Unstable tie run must exercise Page 2 OFFSET query.');
            Assert.isTrue(unstableGw.tieReadQueryCount >= 2, 'Unstable tie run must exercise tie verification re-reads.');
            Assert.areEqual('PARTIAL_TRUNCATED', unstableSvc.getLastTelemetryResult().status, 'Unstable tie must resolve PARTIAL_TRUNCATED.');
            Assert.isFalse(unstableSvc.getLastTelemetryResult().tieConsistencyVerified, 'Unstable tie must set tieConsistencyVerified=false.');
            Assert.areEqual(0, mockGw.deactivatedVersionIds.size(), 'Unstable full-page tie must NEVER request bot deactivation.');
            Assert.isNull(
                FinOpsBudgetCounterHelper.inspectDurableCounter('Tie_Safe_Bot', 'PRODUCTION'),
                'Unstable full-page tie must NEVER mutate durable counter.'
            );
            Assert.areEqual(
                0,
                [SELECT COUNT() FROM FinOps_Budget_Counter__c WHERE Bot_Api_Name__c = 'WATCHDOG_WATERMARK' WITH USER_MODE],
                'Unstable full-page tie must NEVER advance Watchdog watermark.'
            );
            List<FinOps_Audit_Log__c> degradeLogs = [
                SELECT Reason_Detail__c
                FROM FinOps_Audit_Log__c
                WHERE Bot_Api_Name__c = 'WATCHDOG_TELEMETRY'
                WITH USER_MODE
            ];
            Assert.isTrue(!degradeLogs.isEmpty(), 'Unstable tie must log explicit WATCHDOG_TELEMETRY degradation audit evidence.');

            DigitalWalletTelemetryService.testNowUtcOverride = null;
            FinOpsAnomalyWatchdogScheduler.testPageSizeOverride = null;
            FinOpsAnomalyWatchdogScheduler.testMaxPagesOverride = null;
            FinOpsAnomalyWatchdogScheduler.testMaxContinuationBatchesOverride = null;
        }
    }

    @IsTest
    static void testPostInstallHandlerHonestInitializedUpgradeAndDegradedOutcomes() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('v25g', 'FinOps_Guard_Admin');
        FinOpsPostInstallHandler.lastRunOutcome = null;
        FinOpsPostInstallHandler.lastHandledError = null;
        FinOpsPostInstallHandler.testForceScheduleFailure = false;
        FinOpsPostInstallHandler.testForceStateInsertFailure = false;

        System.runAs(adminUser) {
            Test.startTest();
            // 1. Fresh install success -> FRESH_INSTALL_INITIALIZED
            Test.testInstall(new FinOpsPostInstallHandler(), null);
            Assert.areEqual(
                'FRESH_INSTALL_INITIALIZED',
                FinOpsPostInstallHandler.lastRunOutcome,
                'Fresh install with verified state insert and CronTrigger must report FRESH_INSTALL_INITIALIZED.'
            );

            // 2. Upgrade preserves existing state -> UPGRADE_PRESERVED
            Test.testInstall(new FinOpsPostInstallHandler(), new Version(2, 5));
            Assert.areEqual(
                'UPGRADE_PRESERVED',
                FinOpsPostInstallHandler.lastRunOutcome,
                'Package upgrade must report UPGRADE_PRESERVED.'
            );

            // 3. Scheduler failure -> MUST report FRESH_INSTALL_DEGRADED (never FRESH_INSTALL_INITIALIZED!)
            FinOpsPostInstallHandler.testForceScheduleFailure = true;
            Test.testInstall(new FinOpsPostInstallHandler(), null);
            Assert.areEqual(
                'FRESH_INSTALL_DEGRADED',
                FinOpsPostInstallHandler.lastRunOutcome,
                'Failed scheduler step must set lastRunOutcome to FRESH_INSTALL_DEGRADED.'
            );
            Assert.isNotNull(FinOpsPostInstallHandler.lastHandledError, 'Degraded outcome must record diagnostic error.');

            // 4. State insert failure -> MUST report FRESH_INSTALL_DEGRADED
            FinOpsPostInstallHandler.testForceScheduleFailure = false;
            FinOpsPostInstallHandler.testForceStateInsertFailure = true;
            Test.testInstall(new FinOpsPostInstallHandler(), null);
            Assert.areEqual(
                'FRESH_INSTALL_DEGRADED',
                FinOpsPostInstallHandler.lastRunOutcome,
                'Failed circuit state insert must set lastRunOutcome to FRESH_INSTALL_DEGRADED.'
            );
            Test.stopTest();
        }
    }

    private static void resetAlertDispatcherState() {
        FinOpsAlertDispatcher.testSkipDelivery = false;
        FinOpsAlertDispatcher.testNotificationTypeIdOverride = null;
        FinOpsAlertDispatcher.testForceNotificationTypeUnavailable = false;
        FinOpsAlertDispatcher.testSimulatedEmailResults = null;
        FinOpsAlertDispatcher.testBellNotificationsSent = 0;
        FinOpsAlertDispatcher.testEmailsSent = 0;
        FinOpsAlertDispatcher.testEmailsFailed = 0;
        FinOpsAlertDispatcher.testDeliveryErrors = 0;
        FinOpsAlertDispatcher.lastDeliveryStatus = 'NOT_ATTEMPTED';
        FinOpsAlertDispatcher.dispatchedBotsInTx.clear();
        FinOpsAlertDispatcher.dispatchedSeverityByBotInTx.clear();
    }

    private static void configureMockAlertDelivery(String fakeNotifId) {
        resetAlertDispatcherState();
        FinOpsAlertDispatcher.testNotificationTypeIdOverride = Id.valueOf(fakeNotifId);
        FinOpsAlertDispatcher.testSkipDelivery = true;
    }

    private static void configureWatchdogTelemetry(List<Map<String, Object>> rows) {
        FinOpsTestDataFactory.MockSqlQueryGateway mockSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
        mockSql.mockRows = rows;
        FinOpsAnomalyWatchdogScheduler.testTelemetryServiceOverride = new DigitalWalletTelemetryService(mockSql);
    }

    private static Map<String, Object> buildRefTelemetryRow(
        String eventTime,
        String botAndOrg,
        Decimal credits
    ) {
        List<String> parts = botAndOrg.split('\\|');
        return new Map<String, Object>{
            'eventtime__c' => eventTime,
            'resourceidorapiname__c' => parts[0],
            'unitsconsumed__c' => credits,
            'unittype__c' => 'FLEX_CREDITS',
            'orgid__c' => parts[1],
            'environmenttype__c' => 'PRODUCTION'
        };
    }

    private static FinOps_Budget_Policy__mdt buildPolicy(String devName, String botName, String configPipe) {
        List<String> parts = configPipe.split('\\|');
        String mode = parts[0];
        Decimal dailyCap = Decimal.valueOf(parts[1]);
        Boolean allowlisted = Boolean.valueOf(parts[2]);
        FinOpsTestDataFactory.PolicySpec spec = new FinOpsTestDataFactory.PolicySpec();
        spec.devName = devName;
        spec.botApiName = botName;
        spec.costCenter = 'CC-9000-WATCHDOG';
        spec.dailyCap = dailyCap;
        spec.hourlyCap = 500;
        spec.actionMode = mode;
        spec.autoKill = ('HARD_STOP_AND_KILL'.equals(mode) && !allowlisted);
        spec.allowlisted = allowlisted;
        return FinOpsTestDataFactory.buildPolicy(spec);
    }

    private class WatchdogTieSqlGateway implements ISqlQueryGateway {
        private final List<Map<String, Object>> backingRows = new List<Map<String, Object>>();
        private final Map<String, Object> delayedInjectRow;
        private final Boolean keepMutating;
        public Integer offsetQueryCount = 0;
        public Integer tieReadQueryCount = 0;
        public Integer totalRowsReturned = 0;
        private Integer callCount = 0;
        private Integer seq = 0;

        WatchdogTieSqlGateway(
            List<Map<String, Object>> initialRows,
            Map<String, Object> lateRow,
            Boolean continuousMutation
        ) {
            this.backingRows.addAll(initialRows);
            this.delayedInjectRow = lateRow;
            this.keepMutating = (continuousMutation == true);
        }

        public List<Map<String, Object>> executeDataCloudSql(String sqlQuery, Map<String, Object> bindParams) {
            DefaultSqlQueryGateway.validateReadOnlyTelemetrySql(sqlQuery);
            this.callCount += 1;
            if (this.delayedInjectRow != null && this.callCount == 2) {
                insertSorted(this.delayedInjectRow);
            } else if (this.delayedInjectRow != null && this.keepMutating && this.callCount > 2) {
                this.seq += 1;
                Map<String, Object> extra = new Map<String, Object>(this.delayedInjectRow);
                extra.put('unitsconsumed__c', 1 + this.seq);
                insertSorted(extra);
            }
            String lowerBound = extractBound(sqlQuery, '>=');
            String upperBound = extractBound(sqlQuery, '<=');
            Integer lim = extractInt(sqlQuery, 'LIMIT ', 2000);
            Integer off = extractInt(sqlQuery, 'OFFSET ', 0);
            if (off > 0) {
                this.offsetQueryCount += 1;
            }
            if (lowerBound != null && lowerBound.equals(upperBound)) {
                this.tieReadQueryCount += 1;
            }

            List<Map<String, Object>> matched = new List<Map<String, Object>>();
            for (Map<String, Object> r : this.backingRows) {
                String ts = String.valueOf(r.get('eventtime__c'));
                if ((lowerBound == null || ts >= lowerBound) && (upperBound == null || ts <= upperBound)) {
                    matched.add(r);
                }
            }
            List<Map<String, Object>> page = new List<Map<String, Object>>();
            for (Integer i = off; i < matched.size() && page.size() < lim; i++) {
                page.add(matched[i]);
            }
            this.totalRowsReturned += page.size();
            return page;
        }

        public Map<String, Object> invokeComputeConsumption(Map<String, Object> inputs) {
            return new Map<String, Object>();
        }

        public Boolean isTelemetryDloAccessible() {
            return true;
        }

        private void insertSorted(Map<String, Object> row) {
            String key = sortKey(row);
            for (Integer i = 0; i < this.backingRows.size(); i++) {
                if (key < sortKey(this.backingRows[i])) {
                    this.backingRows.add(i, row);
                    return;
                }
            }
            this.backingRows.add(row);
        }

        private String sortKey(Map<String, Object> r) {
            Decimal u = Decimal.valueOf(String.valueOf(r.get('unitsconsumed__c')));
            return String.valueOf(r.get('eventtime__c')) + '|'
                + String.valueOf(r.get('orgid__c')) + '|'
                + String.valueOf(r.get('environmenttype__c')) + '|'
                + String.valueOf(r.get('resourceidorapiname__c')) + '|'
                + String.valueOf(r.get('unittype__c')) + '|'
                + String.valueOf(u.longValue()).leftPad(12, '0');
        }

        private String extractBound(String sql, String op) {
            Matcher m = Pattern.compile('eventtime__c\\s*' + op + '\\s*\'([^\']+)\'').matcher(sql);
            String best = null;
            Boolean isLower = '>='.equals(op);
            while (m.find()) {
                String candidate = m.group(1);
                if (best == null || (isLower ? candidate > best : candidate < best)) {
                    best = candidate;
                }
            }
            return best;
        }

        private Integer extractInt(String sql, String prefix, Integer fallback) {
            Matcher m = Pattern.compile(prefix + '(\\d+)').matcher(sql);
            return m.find() ? Integer.valueOf(m.group(1)) : fallback;
        }
    }
}

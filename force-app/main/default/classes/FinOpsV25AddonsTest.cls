/**
 * @description Comprehensive unit and bulk (200-record) test suite for MeterWard v2.5.0
 *              Zero-Touch add-ons: FinOpsAlertDispatcher, FinOpsAnomalyWatchdogScheduler,
 *              FinOpsWatchdogHelper, FinOpsCircuitTripTriggerHandler native alert wiring,
 *              and FinOpsPostInstallHandler fresh install, upgrade, and fail-soft paths.
 */
@IsTest
private class FinOpsV25AddonsTest {

    @IsTest
    static void testAlertDispatcherAvailabilityChecks() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('v25a', 'FinOps_Guard_Admin');
        resetAlertDispatcherState();
        System.runAs(adminUser) {
            FinOpsAlertDispatcher.testForceNotificationTypeUnavailable = true;
            Assert.isFalse(
                FinOpsAlertDispatcher.isNotificationTypeAvailable(),
                'Forced unavailable flag must report notification type as unavailable.'
            );
            FinOpsAlertDispatcher.testForceNotificationTypeUnavailable = false;
            FinOpsAlertDispatcher.testNotificationTypeIdOverride = Id.valueOf('0ML000000000001AAA');
            Assert.isTrue(
                FinOpsAlertDispatcher.isNotificationTypeAvailable(),
                'Override NotificationType Id must report notification type as available.'
            );
            Assert.areEqual(0, FinOpsAlertDispatcher.notifyTrips(null), 'Null trip list must return zero alerts.');
            Assert.areEqual(
                0,
                FinOpsAlertDispatcher.notifyAnomalies(new List<FinOpsAlertDispatcher.AlertPayload>()),
                'Empty anomaly list must return zero alerts.'
            );
        }
    }

    @IsTest
    static void testAlertDispatcherTripDeduplicationAndEmailEscalation() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('v25h', 'FinOps_Guard_Admin');
        resetAlertDispatcherState();
        FinOpsAlertDispatcher.testNotificationTypeIdOverride = Id.valueOf('0ML000000000001AAA');
        FinOpsAlertDispatcher.testSkipDelivery = true;

        System.runAs(adminUser) {
            List<FinOps_Circuit_Trip__e> trips = new List<FinOps_Circuit_Trip__e>{
                buildTripEvent('Agent_Dup_Bot', 'HARD_STOP_AND_KILL', 'FGD-A1'),
                buildTripEvent('Agent_Dup_Bot', 'HARD_STOP_AND_KILL', 'FGD-A2'),
                buildTripEvent('Agent_Warn_Bot', 'MONITOR_ONLY', 'FGD-A3')
            };
            Integer sent = FinOpsAlertDispatcher.notifyTrips(trips);
            Assert.areEqual(2, sent, 'Duplicate bot trips in one transaction must deduplicate to 2 alerts.');
            Assert.areEqual(2, FinOpsAlertDispatcher.testBellNotificationsSent, 'Two Bell notifications must be counted.');
            Assert.isTrue(FinOpsAlertDispatcher.testEmailsSent >= 1, 'Critical hard-stop trip must queue admin email.');
        }
    }

    @IsTest
    static void testAlertDispatcherFailSoftLiveDeliveryPath() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('v25b', 'FinOps_Guard_Admin');
        resetAlertDispatcherState();
        FinOpsAlertDispatcher.testNotificationTypeIdOverride = Id.valueOf('0ML000000000002AAA');
        FinOpsAlertDispatcher.testSkipDelivery = false;

        System.runAs(adminUser) {
            FinOpsAlertDispatcher.AlertPayload payload = new FinOpsAlertDispatcher.AlertPayload();
            payload.botApiName = 'Live_Path_Bot';
            payload.severity = 'CRITICAL';
            payload.title = 'Live Path Alert';
            payload.body = 'Verifying fail-soft live notification and email path in test context.';
            payload.sendEmail = true;

            Integer sent = FinOpsAlertDispatcher.notifyAnomalies(
                new List<FinOpsAlertDispatcher.AlertPayload>{ payload }
            );
            Assert.isTrue(
                sent >= 0 && (FinOpsAlertDispatcher.testBellNotificationsSent + FinOpsAlertDispatcher.testDeliveryErrors) >= 1,
                'Live delivery path must either succeed or capture errors without throwing exceptions.'
            );
        }
    }

    @IsTest
    static void testWatchdogObserveOnlyAndAllowlistPreserveAgents() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('v25c', 'FinOps_Guard_Admin');
        resetAlertDispatcherState();
        FinOpsAlertDispatcher.testNotificationTypeIdOverride = Id.valueOf('0ML000000000003AAA');
        FinOpsAlertDispatcher.testSkipDelivery = true;

        FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>{
            'observe_agent' => buildPolicy('Observe_Policy', 'Observe_Agent', 'MONITOR_ONLY|10000|false'),
            'allowlist_agent' => buildPolicy('Allowlist_Policy', 'Allowlist_Agent', 'HARD_STOP_AND_KILL|10000|true')
        };

        FinOpsTestDataFactory.MockSqlQueryGateway mockSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
        mockSql.mockRows = new List<Map<String, Object>>{
            buildTelemetryRow('Observe_Agent', 30000, 1500),
            buildTelemetryRow('Allowlist_Agent', 35000, 1750)
        };
        FinOpsAnomalyWatchdogScheduler.testTelemetryServiceOverride = new DigitalWalletTelemetryService(mockSql);

        System.runAs(adminUser) {
            Test.startTest();
            Integer evaluated = FinOpsAnomalyWatchdogScheduler.executeWatchdogScan();
            Test.stopTest();

            Assert.areEqual(2, evaluated, 'Watchdog scan must evaluate both observe-only and allowlisted anomalies.');
            Assert.areEqual(2, FinOpsAlertDispatcher.testBellNotificationsSent, 'Both anomalies must dispatch native Bell alerts.');

            Map<String, FinOps_Audit_Log__c> logsByBot = queryLogsByBot(new Set<String>{ 'Observe_Agent', 'Allowlist_Agent' });
            Assert.areEqual('TELEMETRY_SYNC', logsByBot.get('Observe_Agent').Event_Type__c, 'Observe-only anomaly must log TELEMETRY_SYNC.');
            Assert.areEqual(
                'GUARDRAIL_ALLOWLIST_BYPASS',
                logsByBot.get('Allowlist_Agent').Event_Type__c,
                'Allowlisted agent must log GUARDRAIL_ALLOWLIST_BYPASS and never be stopped.'
            );
        }
    }

    @IsTest
    static void testWatchdogArmedHardStopAutoTripsCircuitAndRespectsDailyCap() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('v25d', 'FinOps_Guard_Admin');
        configureMockAlertDelivery('0ML000000000004AAA');
        AgentKillSwitchQueueable.testGatewayOverride = new FinOpsTestDataFactory.MockBotActivationGateway();

        FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>{
            'armed_unwrapped_agent' => buildPolicy('Armed_Policy', 'Armed_Unwrapped_Agent', 'HARD_STOP_AND_KILL|10000|false'),
            'below_cap_armed_agent' => buildPolicy('BelowCap_Policy', 'Below_Cap_Armed_Agent', 'HARD_STOP_AND_KILL|100000|false')
        };
        configureWatchdogTelemetry(new List<Map<String, Object>>{
            buildTelemetryRow('Armed_Unwrapped_Agent', 30000, 1500),
            buildTelemetryRow('Below_Cap_Armed_Agent', 20000, 1000)
        });

        System.runAs(adminUser) {
            Test.startTest();
            Integer evaluated = FinOpsAnomalyWatchdogScheduler.executeWatchdogScan();
            Test.getEventBus().deliver();
            Test.stopTest();

            Assert.areEqual(2, evaluated, 'Watchdog scan must evaluate both armed agent anomalies.');
            Map<String, FinOps_Audit_Log__c> logs = queryLogsByBot(
                new Set<String>{ 'Armed_Unwrapped_Agent', 'Below_Cap_Armed_Agent' }
            );
            Assert.areEqual('LAYER_2_KILL_SWITCH', logs.get('Armed_Unwrapped_Agent').Execution_Layer__c, 'Armed unwrapped agent over cap must auto-trip Layer 2.');
            Assert.areEqual('LAYER_3_FORENSIC_AUDIT', logs.get('Below_Cap_Armed_Agent').Execution_Layer__c, 'Armed agent below cap must warn without premature kill.');
            Assert.isTrue(FinOpsAlertDispatcher.testBellNotificationsSent >= 2, 'Both circuit trip and warning must trigger Bell alerts.');
        }
    }

    @IsTest
    static void testWatchdogBulk200AnomaliesWithinGovernorLimits() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('v25e', 'FinOps_Guard_Admin');
        resetAlertDispatcherState();
        FinOpsAlertDispatcher.testNotificationTypeIdOverride = Id.valueOf('0ML000000000005AAA');
        FinOpsAlertDispatcher.testSkipDelivery = true;
        FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>();

        FinOpsTestDataFactory.MockSqlQueryGateway mockSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
        for (Integer i = 0; i < 200; i++) {
            mockSql.mockRows.add(buildTelemetryRow('Unwrapped_Bulk_Bot_' + i, 25000, 1250));
        }
        FinOpsAnomalyWatchdogScheduler.testTelemetryServiceOverride = new DigitalWalletTelemetryService(mockSql);

        System.runAs(adminUser) {
            Test.startTest();
            Integer evaluated = FinOpsAnomalyWatchdogScheduler.executeWatchdogScan();
            Test.stopTest();

            Assert.areEqual(200, evaluated, 'Bulk watchdog scan must evaluate all 200 anomalies.');
            Assert.areEqual(200, FinOpsAlertDispatcher.testBellNotificationsSent, 'All 200 unique bots must dispatch alerts.');
            Integer insertedLogs = [
                SELECT COUNT()
                FROM FinOps_Audit_Log__c
                WHERE Execution_Layer__c = 'LAYER_3_FORENSIC_AUDIT'
                WITH USER_MODE
            ];
            Assert.areEqual(200, insertedLogs, 'All 200 observe-only anomalies must persist in bulk audit logs.');
        }
    }

    @IsTest
    static void testWatchdogSchedules15MinAndHourlyIdempotently() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('v25f', 'FinOps_Guard_Admin');
        FinOpsTestDataFactory.MockSqlQueryGateway emptySql = new FinOpsTestDataFactory.MockSqlQueryGateway();
        FinOpsAnomalyWatchdogScheduler.testTelemetryServiceOverride = new DigitalWalletTelemetryService(emptySql);

        System.runAs(adminUser) {
            Test.startTest();
            List<String> firstQuarterly = FinOpsAnomalyWatchdogScheduler.scheduleEvery15Minutes();
            List<String> secondQuarterly = FinOpsAnomalyWatchdogScheduler.scheduleEvery15Minutes();
            String firstHourly = FinOpsAnomalyWatchdogScheduler.scheduleHourly();
            String secondHourly = FinOpsAnomalyWatchdogScheduler.scheduleHourly();
            new FinOpsAnomalyWatchdogScheduler().execute(null);
            Test.stopTest();

            Assert.areEqual(4, firstQuarterly.size(), 'Quarterly schedule must create exactly 4 CronTrigger jobs.');
            Assert.areEqual(firstQuarterly, secondQuarterly, 'Repeated scheduleEvery15Minutes must be idempotent.');
            Assert.isNotNull(firstHourly, 'Hourly schedule must return a valid CronTrigger Id.');
            Assert.areEqual(firstHourly, secondHourly, 'Repeated scheduleHourly must return the same CronTrigger Id.');
        }
    }

    @IsTest
    static void testPostInstallHandlerFreshUpgradeAndFailSoftPaths() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('v25g', 'FinOps_Guard_Admin');
        FinOpsPostInstallHandler.lastRunOutcome = null;
        FinOpsPostInstallHandler.lastHandledError = null;
        FinOpsPostInstallHandler.testForceScheduleFailure = false;

        System.runAs(adminUser) {
            Test.startTest();
            Test.testInstall(new FinOpsPostInstallHandler(), null);
            Assert.areEqual(
                'FRESH_INSTALL_INITIALIZED',
                FinOpsPostInstallHandler.lastRunOutcome,
                'Fresh install must initialize default org circuit state and retention schedule.'
            );

            FinOps_Circuit_State__c orgDefault = FinOps_Circuit_State__c.getOrgDefaults();
            Assert.isNotNull(orgDefault.Id, 'Fresh install must create org default FinOps_Circuit_State__c.');
            Assert.isFalse(orgDefault.Is_Tripped__c, 'Initial org default circuit state must be Observe-Only (not tripped).');

            Test.testInstall(new FinOpsPostInstallHandler(), null);
            Test.testInstall(new FinOpsPostInstallHandler(), new Version(2, 4));
            Assert.areEqual(
                'UPGRADE_PRESERVED',
                FinOpsPostInstallHandler.lastRunOutcome,
                'Package upgrade must preserve existing org state without re-initializing.'
            );

            FinOpsPostInstallHandler.testForceScheduleFailure = true;
            Test.testInstall(new FinOpsPostInstallHandler(), null);
            Test.stopTest();

            Assert.isNotNull(
                FinOpsPostInstallHandler.lastHandledError,
                'Fail-soft scheduler exception must be captured cleanly without aborting installation.'
            );
        }
    }

    private static void resetAlertDispatcherState() {
        FinOpsAlertDispatcher.testSkipDelivery = false;
        FinOpsAlertDispatcher.testNotificationTypeIdOverride = null;
        FinOpsAlertDispatcher.testForceNotificationTypeUnavailable = false;
        FinOpsAlertDispatcher.testBellNotificationsSent = 0;
        FinOpsAlertDispatcher.testEmailsSent = 0;
        FinOpsAlertDispatcher.testDeliveryErrors = 0;
        FinOpsAlertDispatcher.dispatchedBotsInTx.clear();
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

    private static FinOps_Circuit_Trip__e buildTripEvent(String botName, String mode, String corrId) {
        return new FinOps_Circuit_Trip__e(
            Bot_Api_Name__c = botName,
            Policy_Developer_Name__c = 'Test_Policy',
            Trip_Reason__c = 'Runaway spike threshold exceeded.',
            Action_Mode__c = mode,
            Auto_Kill_Requested__c = ('HARD_STOP_AND_KILL'.equals(mode)),
            Observed_Credits__c = 32000,
            Credit_Cap__c = 10000,
            Correlation_Id__c = corrId,
            Triggered_By_User_Id__c = UserInfo.getUserId(),
            Tripped_At__c = Datetime.now()
        );
    }

    private static Map<String, Object> buildTelemetryRow(String botName, Decimal credits, Decimal actions) {
        return new Map<String, Object>{
            'EventDate__c' => String.valueOf(Date.today()),
            'ResourceApiName__c' => botName,
            'ActionType__c' => 'STANDARD_ACTION',
            'CostCenter__c' => 'CC-9000-WATCHDOG',
            'UsageCategory__c' => 'AGENTFORCE_FLEX',
            'EnvironmentType__c' => 'PRODUCTION',
            'CorrelationKey__c' => 'WD-' + botName,
            'TotalActions' => actions,
            'TotalCredits' => credits,
            'UnitPriceUsd' => 0.005,
            'TriggeredFlow' => false
        };
    }

    private static FinOps_Budget_Policy__mdt buildPolicy(String devName, String botName, String configPipe) {
        List<String> parts = configPipe.split('\\|');
        String mode = parts[0];
        Decimal dailyCap = Decimal.valueOf(parts[1]);
        Boolean allowlisted = Boolean.valueOf(parts[2]);
        Map<String, Object> raw = new Map<String, Object>{
            'DeveloperName' => devName,
            'MasterLabel' => devName,
            'Target_Bot_Api_Name__c' => botName,
            'Department_Cost_Center__c' => 'CC-9000-WATCHDOG',
            'Daily_Credit_Cap__c' => dailyCap,
            'Hourly_Action_Cap__c' => 500,
            'Action_Mode__c' => mode,
            'Auto_Kill_Enabled__c' => ('HARD_STOP_AND_KILL'.equals(mode) && !allowlisted),
            'Is_Active__c' => true,
            'Is_Allowlisted__c' => allowlisted,
            'Monthly_Budget_USD__c' => 5000.00,
            'Warning_Threshold_Pct__c' => 80.00
        };
        return (FinOps_Budget_Policy__mdt) JSON.deserialize(
            JSON.serialize(raw),
            FinOps_Budget_Policy__mdt.class
        );
    }

    private static Map<String, FinOps_Audit_Log__c> queryLogsByBot(Set<String> botNames) {
        Map<String, FinOps_Audit_Log__c> byBot = new Map<String, FinOps_Audit_Log__c>();
        if (botNames == null || botNames.isEmpty()) {
            return byBot;
        }
        for (FinOps_Audit_Log__c rec : [
            SELECT Bot_Api_Name__c, Event_Type__c, Execution_Layer__c, Severity__c
            FROM FinOps_Audit_Log__c
            WHERE Bot_Api_Name__c IN :botNames
            WITH USER_MODE
        ]) {
            byBot.put(rec.Bot_Api_Name__c, rec);
        }
        return byBot;
    }
}

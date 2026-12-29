/**
 * @description Unit tests for Layer 2 AgentKillSwitchQueueable, FinOpsCircuitTripTrigger,
 *              FinOpsCircuitTripTriggerHandler, and ConnectApiBotActivationGateway defensive paths.
 *              Validates Manage Bots permission checks, deduplication, audit persistence,
 *              fallback Custom Setting snapshot, and least-privilege execution via System.runAs.
 */
@IsTest
private class AgentKillSwitchQueueableTest {

    @IsTest
    static void testLayer2BotDeactivationSuccessViaPlatformEvent() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('ks01', 'FinOps_Guard_Admin');
        FinOpsTestDataFactory.MockBotActivationGateway mockGateway = new FinOpsTestDataFactory.MockBotActivationGateway();
        mockGateway.allowManageBots = true;
        mockGateway.shouldSucceed = true;
        AgentKillSwitchQueueable.testGatewayOverride = mockGateway;

        Id targetVersionId = FinOpsTestDataFactory.fakeBotVersionId(42);

        System.runAs(adminUser) {
            Test.startTest();
            // Publish duplicate trip events for the same bot/version to verify deduplication
            List<FinOps_Circuit_Trip__e> trips = new List<FinOps_Circuit_Trip__e>{
                new FinOps_Circuit_Trip__e(
                    Bot_Api_Name__c = 'Agentforce_Service_Agent',
                    Bot_Version_Id__c = String.valueOf(targetVersionId),
                    Policy_Developer_Name__c = 'Service_Agent_Production',
                    Trip_Reason__c = 'Daily cap breached (52,000 / 50,000)',
                    Action_Mode__c = 'HARD_STOP_AND_KILL',
                    Auto_Kill_Requested__c = true,
                    Observed_Credits__c = 52000,
                    Credit_Cap__c = 50000,
                    Correlation_Id__c = 'FGD-TEST-DEDUP-1',
                    Triggered_By_User_Id__c = adminUser.Id,
                    Tripped_At__c = Datetime.now()
                ),
                new FinOps_Circuit_Trip__e(
                    Bot_Api_Name__c = 'Agentforce_Service_Agent',
                    Bot_Version_Id__c = String.valueOf(targetVersionId),
                    Policy_Developer_Name__c = 'Service_Agent_Production',
                    Trip_Reason__c = 'Duplicate concurrent breach',
                    Action_Mode__c = 'HARD_STOP_AND_KILL',
                    Auto_Kill_Requested__c = true,
                    Observed_Credits__c = 52020,
                    Credit_Cap__c = 50000,
                    Correlation_Id__c = 'FGD-TEST-DEDUP-2',
                    Triggered_By_User_Id__c = adminUser.Id,
                    Tripped_At__c = Datetime.now()
                )
            };
            EventBus.publish(trips);
            Test.getEventBus().deliver();
            Test.stopTest();

            Assert.areEqual(1, mockGateway.deactivatedVersionIds.size(), 'Duplicate events must deduplicate to 1 deactivation call.');
            Assert.areEqual(targetVersionId, mockGateway.deactivatedVersionIds[0], 'Deactivated BotVersion Id must match the tripped event target.');

            List<FinOps_Audit_Log__c> logs = [
                SELECT Event_Type__c, Severity__c, Execution_Layer__c, Bot_Version_Id__c, Latency_Ms__c
                FROM FinOps_Audit_Log__c
                WHERE Event_Type__c = 'BOT_DEACTIVATED'
                WITH USER_MODE
            ];
            Assert.areEqual(1, logs.size(), 'BOT_DEACTIVATED audit record must be created.');
            Assert.areEqual('CRITICAL', logs[0].Severity__c, 'Successful kill-switch audit log must have CRITICAL severity.');
            Assert.areEqual('LAYER_2_KILL_SWITCH', logs[0].Execution_Layer__c, 'Audit log must record LAYER_2_KILL_SWITCH execution layer.');
            Assert.areEqual(String.valueOf(targetVersionId), logs[0].Bot_Version_Id__c, 'Audit log must record the deactivated BotVersion Id.');

            FinOps_Circuit_State__c orgState = FinOps_Circuit_State__c.getOrgDefaults();
            Assert.isTrue(orgState.Is_Tripped__c, 'Fallback Hierarchy Custom Setting must be marked tripped.');
            Assert.areEqual(String.valueOf(targetVersionId), orgState.Last_Bot_Version_Id__c, 'Org default circuit state must persist the last deactivated BotVersion Id.');
        }
    }

    @IsTest
    static void testManageBotsPermissionMissingLogsCleanSkippedAudit() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('ks02', 'FinOps_Guard_Admin');
        FinOpsTestDataFactory.MockBotActivationGateway mockGateway = new FinOpsTestDataFactory.MockBotActivationGateway();
        mockGateway.allowManageBots = false;

        System.runAs(adminUser) {
            AgentKillSwitchQueueable.KillSwitchRequest req = new AgentKillSwitchQueueable.KillSwitchRequest();
            req.botApiName = 'Agentforce_SDR_Outbound';
            req.botVersionId = String.valueOf(FinOpsTestDataFactory.fakeBotVersionId(99));
            req.tripReason = 'Hourly cap breached';
            req.autoKillRequested = true;
            req.correlationId = 'FGD-NOPERM-1';

            Test.startTest();
            System.enqueueJob(new AgentKillSwitchQueueable(
                new List<AgentKillSwitchQueueable.KillSwitchRequest>{ req },
                mockGateway
            ));
            Test.stopTest();

            Assert.areEqual(0, mockGateway.deactivatedVersionIds.size(), 'Gateway must NOT be invoked without Manage Bots permission.');

            List<FinOps_Audit_Log__c> logs = [
                SELECT Event_Type__c, Severity__c, Action_Taken__c
                FROM FinOps_Audit_Log__c
                WHERE Correlation_Id__c = 'FGD-NOPERM-1'
                WITH USER_MODE
            ];
            Assert.areEqual(1, logs.size(), 'Missing Manage Bots permission must write exactly one skipped audit log.');
            Assert.areEqual('BOT_DEACTIVATION_SKIPPED', logs[0].Event_Type__c, 'Event type must be BOT_DEACTIVATION_SKIPPED when Manage Bots is missing.');
            Assert.isTrue(logs[0].Action_Taken__c.contains('Manage Bots'), 'Action summary must reference the missing Manage Bots permission.');
        }
    }

    @IsTest
    static void testGatewayFailureInvalidIdAndAutoKillDisabledBranches() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('ks03', 'FinOps_Guard_Admin');
        FinOpsTestDataFactory.MockBotActivationGateway failingGateway = new FinOpsTestDataFactory.MockBotActivationGateway();
        failingGateway.allowManageBots = true;
        failingGateway.shouldSucceed = false;
        failingGateway.errorMessage = 'ConnectApi transient error';

        System.runAs(adminUser) {
            AgentKillSwitchQueueable.KillSwitchRequest r1 = new AgentKillSwitchQueueable.KillSwitchRequest();
            r1.botApiName = 'Bot_Gateway_Fail';
            r1.botVersionId = String.valueOf(FinOpsTestDataFactory.fakeBotVersionId(101));
            r1.tripReason = 'Daily cap exceeded';
            r1.autoKillRequested = true;
            r1.correlationId = 'FGD-FAIL-1';

            AgentKillSwitchQueueable.KillSwitchRequest r2 = new AgentKillSwitchQueueable.KillSwitchRequest();
            r2.botApiName = 'Bot_Missing_Id';
            r2.botVersionId = 'NOT_A_VALID_ID';
            r2.tripReason = 'Daily cap exceeded';
            r2.autoKillRequested = true;
            r2.correlationId = 'FGD-FAIL-2';

            AgentKillSwitchQueueable.KillSwitchRequest r3 = new AgentKillSwitchQueueable.KillSwitchRequest();
            r3.botApiName = 'Bot_AutoKill_Off';
            r3.botVersionId = String.valueOf(FinOpsTestDataFactory.fakeBotVersionId(102));
            r3.tripReason = 'Hard stop only';
            r3.autoKillRequested = false;
            r3.correlationId = 'FGD-FAIL-3';

            Test.startTest();
            System.enqueueJob(new AgentKillSwitchQueueable(
                new List<AgentKillSwitchQueueable.KillSwitchRequest>{ r1, r2, r3 },
                failingGateway
            ));
            Test.stopTest();

            Map<String, FinOps_Audit_Log__c> byCorr = new Map<String, FinOps_Audit_Log__c>();
            for (FinOps_Audit_Log__c logRec : [
                SELECT Correlation_Id__c, Event_Type__c
                FROM FinOps_Audit_Log__c
                WHERE Correlation_Id__c IN ('FGD-FAIL-1', 'FGD-FAIL-2', 'FGD-FAIL-3')
                WITH USER_MODE
            ]) {
                byCorr.put(logRec.Correlation_Id__c, logRec);
            }

            Assert.areEqual('BOT_DEACTIVATION_FAILED', byCorr.get('FGD-FAIL-1').Event_Type__c, 'Failed gateway call must log BOT_DEACTIVATION_FAILED.');
            Assert.areEqual('BOT_DEACTIVATION_SKIPPED', byCorr.get('FGD-FAIL-2').Event_Type__c, 'Invalid BotVersion Id must log BOT_DEACTIVATION_SKIPPED.');
            Assert.areEqual('CIRCUIT_TRIPPED', byCorr.get('FGD-FAIL-3').Event_Type__c, 'Auto-kill disabled request must log CIRCUIT_TRIPPED.');
        }
    }

    @IsTest
    static void testConnectApiGatewayDefensiveNullAndLeastPrivilegePaths() {
        User auditorUser = FinOpsTestDataFactory.createUserWithPermissionSet('aud2', 'FinOps_Guard_Auditor');
        ConnectApiBotActivationGateway prodGateway = new ConnectApiBotActivationGateway();

        System.runAs(auditorUser) {
            BotActivationResult nullIdRes = prodGateway.deactivateBotVersion(null, 'NullBot');
            Assert.isFalse(nullIdRes.success, 'Null BotVersionId must fail safely without exception.');

            // Calling ConnectApi in unit test catches ConnectApiException gracefully
            BotActivationResult testCtxRes = prodGateway.deactivateBotVersion(
                FinOpsTestDataFactory.fakeBotVersionId(77),
                'TestCtxBot'
            );
            Assert.isFalse(testCtxRes.success, 'Live ConnectApi invocation in test context must return handled failure.');
            Assert.isNotNull(testCtxRes.errorMessage, 'Handled ConnectApi failure must populate a diagnostic errorMessage.');

            Assert.isFalse(prodGateway.hasManageBotsPermission(null), 'Null user id must return false.');
            Boolean auditorHasBots = prodGateway.hasManageBotsPermission(auditorUser.Id);
            Assert.isFalse(auditorHasBots, 'Minimum-access Auditor user must not possess Manage Bots permission.');
        }
    }
}

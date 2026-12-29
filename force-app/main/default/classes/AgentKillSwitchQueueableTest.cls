/**
 * @description Unit tests for Layer 2 AgentKillSwitchQueueable, AgentKillSwitchVerifier,
 *              FinOpsCircuitTripTriggerHandler, and ConnectApiBotActivationGateway.
 *              Covers MW-06 (positive verified trips AND negative security tests rejecting forged,
 *              unauthorized, allowlisted, observe-only, stale, and mismatched-version events),
 *              MW-11 (real before/after BotVersion.Status verification and already-inactive handling),
 *              and MW-12 (DEFERRED_QUEUEABLE_LIMIT audit persistence).
 */
@IsTest
private class AgentKillSwitchQueueableTest {

    private static FinOps_Budget_Policy__mdt buildKillPolicy(
        String botName,
        String mode,
        Boolean allowlisted
    ) {
        FinOpsTestDataFactory.PolicySpec spec = new FinOpsTestDataFactory.PolicySpec();
        spec.devName = botName + '_Policy';
        spec.botApiName = botName;
        spec.costCenter = 'CC-2100-SERVICE';
        spec.dailyCap = 50000;
        spec.hourlyCap = 500;
        spec.actionMode = mode;
        spec.autoKill = ('HARD_STOP_AND_KILL'.equals(mode) && !allowlisted);
        spec.allowlisted = allowlisted;
        return FinOpsTestDataFactory.buildPolicy(spec);
    }

    private static void seedDurableBreachCounter(String botName, Decimal reservedCredits) {
        Datetime nowUtc = Datetime.now();
        insert new FinOps_Budget_Counter__c(
            Counter_Key__c = FinOpsBudgetCounterHelper.buildCounterKey(
                UserInfo.getOrganizationId(),
                'PRODUCTION',
                botName
            ),
            Org_Id__c = UserInfo.getOrganizationId(),
            Environment_Type__c = 'PRODUCTION',
            Bot_Api_Name__c = botName,
            Utc_Day_Bucket__c = nowUtc.formatGmt('yyyyMMdd'),
            Utc_Hour_Bucket__c = nowUtc.formatGmt('yyyyMMddHH'),
            Daily_Credits_Reserved__c = reservedCredits,
            Hourly_Actions_Reserved__c = 10,
            Is_Tripped__c = true,
            Tripped_Reason__c = 'Daily cap breached',
            Tripped_At__c = nowUtc
        );
    }

    private static void resetVerificationHooks() {
        FinOpsGuardrailService.testSandboxOverride = false;
        FinOpsGuardrailControlHelper.testActiveBotVersionsOverride = null;
        AgentKillSwitchVerifier.testAuthorizedManualUserIds = null;
        FinOpsCircuitTripTriggerHandler.testForceQueueableLimitExhausted = false;
        ConnectApiBotActivationGateway.testObservedStatuses = null;
        ConnectApiBotActivationGateway.testSkipConnectApiInvoke = false;
    }

    @IsTest
    static void testVerifiedAutomatedTripDeduplicatesAndDeactivates() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('ks01', 'FinOps_Guard_Admin');
        FinOpsTestDataFactory.MockBotActivationGateway mockGateway = new FinOpsTestDataFactory.MockBotActivationGateway();
        AgentKillSwitchQueueable.testGatewayOverride = mockGateway;
        Id targetVersionId = FinOpsTestDataFactory.fakeBotVersionId(42);

        System.runAs(adminUser) {
            resetVerificationHooks();
            FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>{
                'agentforce_service_agent' => buildKillPolicy('Agentforce_Service_Agent', 'HARD_STOP_AND_KILL', false)
            };
            FinOpsGuardrailControlHelper.testActiveBotVersionsOverride = new Map<String, Id>{
                'agentforce_service_agent' => targetVersionId
            };
            seedDurableBreachCounter('Agentforce_Service_Agent', 52000);

            Test.startTest();
            List<FinOps_Circuit_Trip__e> trips = new List<FinOps_Circuit_Trip__e>{
                new FinOps_Circuit_Trip__e(
                    Bot_Api_Name__c = 'Agentforce_Service_Agent',
                    Bot_Version_Id__c = String.valueOf(targetVersionId),
                    Policy_Developer_Name__c = 'Agentforce_Service_Agent_Policy',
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
                    Policy_Developer_Name__c = 'Agentforce_Service_Agent_Policy',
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

            Assert.areEqual(1, mockGateway.deactivatedVersionIds.size(), 'Duplicate verified events must deduplicate to 1 deactivation call.');
            Assert.areEqual(targetVersionId, mockGateway.deactivatedVersionIds[0], 'Deactivated BotVersion Id must match verified active version.');

            List<FinOps_Audit_Log__c> logs = [
                SELECT Event_Type__c, Severity__c, Bot_Version_Id__c
                FROM FinOps_Audit_Log__c
                WHERE Event_Type__c = 'BOT_DEACTIVATED'
                WITH USER_MODE
            ];
            Assert.areEqual(1, logs.size(), 'BOT_DEACTIVATED audit record must be created.');
            Assert.areEqual('CRITICAL', logs[0].Severity__c, 'Deactivation audit log must have CRITICAL severity.');
        }
    }

    @IsTest
    static void testRejectsForgedUnauthorizedAllowlistedObserveStaleAndMismatchedTrips() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('ks02', 'FinOps_Guard_Admin');
        User auditorUser = FinOpsTestDataFactory.createUserWithPermissionSet('ks2a', 'FinOps_Guard_Auditor');
        FinOpsTestDataFactory.MockBotActivationGateway mockGateway = new FinOpsTestDataFactory.MockBotActivationGateway();

        Id activeVerA = FinOpsTestDataFactory.fakeBotVersionId(10);
        Id activeVerB = FinOpsTestDataFactory.fakeBotVersionId(20);

        System.runAs(adminUser) {
            resetVerificationHooks();
            FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>{
                'armed_bot' => buildKillPolicy('Armed_Bot', 'HARD_STOP_AND_KILL', false),
                'allowlisted_bot' => buildKillPolicy('Allowlisted_Bot', 'HARD_STOP_AND_KILL', true),
                'observe_bot' => buildKillPolicy('Observe_Bot', 'MONITOR_ONLY', false)
            };
            FinOpsGuardrailControlHelper.testActiveBotVersionsOverride = new Map<String, Id>{
                'armed_bot' => activeVerA,
                'allowlisted_bot' => activeVerB,
                'observe_bot' => activeVerB
            };
            AgentKillSwitchVerifier.testAuthorizedManualUserIds = new Set<Id>{ adminUser.Id };

            // 1. Stale trip (>15 min old)
            AgentKillSwitchQueueable.KillSwitchRequest staleReq = buildReq('Armed_Bot', activeVerA, 'FGD-NEG-STALE');
            staleReq.trippedAt = Datetime.now().addMinutes(-30);

            // 2. Allowlisted bot
            AgentKillSwitchQueueable.KillSwitchRequest allowReq = buildReq('Allowlisted_Bot', activeVerB, 'FGD-NEG-ALLOW');

            // 3. Observe-only bot with forged Auto_Kill_Requested = true
            AgentKillSwitchQueueable.KillSwitchRequest obsReq = buildReq('Observe_Bot', activeVerB, 'FGD-NEG-OBS');

            // 4. Forged automated trip without durable breach counter
            AgentKillSwitchQueueable.KillSwitchRequest forgedAuto = buildReq('Armed_Bot', activeVerA, 'FGD-NEG-NOBREACH');

            // 5. Unauthorized MANUAL_OVERRIDE triggered by Auditor
            AgentKillSwitchQueueable.KillSwitchRequest unauthManual = buildReq('Armed_Bot', activeVerA, 'FGD-NEG-UNAUTH');
            unauthManual.policyDeveloperName = 'MANUAL_OVERRIDE';
            unauthManual.triggeredByUserId = auditorUser.Id;

            // 6. Authorized MANUAL_OVERRIDE with mismatched BotVersion Id (tries to kill Bot B via Bot A event!)
            AgentKillSwitchQueueable.KillSwitchRequest mismatchVer = buildReq('Armed_Bot', activeVerB, 'FGD-NEG-MISMATCH');
            mismatchVer.policyDeveloperName = 'MANUAL_OVERRIDE';
            mismatchVer.triggeredByUserId = adminUser.Id;

            Test.startTest();
            System.enqueueJob(new AgentKillSwitchQueueable(
                new List<AgentKillSwitchQueueable.KillSwitchRequest>{
                    staleReq, allowReq, obsReq, forgedAuto, unauthManual, mismatchVer
                },
                mockGateway
            ));
            Test.stopTest();

            Assert.areEqual(0, mockGateway.deactivatedVersionIds.size(), 'All 6 forged/invalid/stale/unauthorized trip requests must be REJECTED without deactivating any bot.');

            Map<String, FinOps_Audit_Log__c> logsByCorr = new Map<String, FinOps_Audit_Log__c>();
            for (FinOps_Audit_Log__c l : [
                SELECT Correlation_Id__c, Event_Type__c, Reason_Detail__c
                FROM FinOps_Audit_Log__c
                WHERE Correlation_Id__c LIKE 'FGD-NEG-%'
                WITH USER_MODE
            ]) {
                logsByCorr.put(l.Correlation_Id__c, l);
            }
            Assert.isTrue(logsByCorr.get('FGD-NEG-STALE').Reason_Detail__c.contains('REJECTED_STALE_EVENT'), 'Stale event must log REJECTED_STALE_EVENT.');
            Assert.isTrue(logsByCorr.get('FGD-NEG-ALLOW').Reason_Detail__c.contains('REJECTED_ALLOWLISTED_BOT'), 'Allowlisted bot must log REJECTED_ALLOWLISTED_BOT.');
            Assert.isTrue(logsByCorr.get('FGD-NEG-OBS').Reason_Detail__c.contains('REJECTED_POLICY_NOT_HARD_KILL'), 'Observe-only bot must log REJECTED_POLICY_NOT_HARD_KILL.');
            Assert.isTrue(logsByCorr.get('FGD-NEG-NOBREACH').Reason_Detail__c.contains('REJECTED_UNCONFIRMED_BREACH'), 'Unconfirmed breach must log REJECTED_UNCONFIRMED_BREACH.');
            Assert.isTrue(logsByCorr.get('FGD-NEG-UNAUTH').Reason_Detail__c.contains('REJECTED_UNAUTHORIZED_MANUAL_KILL'), 'Unauthorized manual kill must log REJECTED_UNAUTHORIZED_MANUAL_KILL.');
            Assert.isTrue(logsByCorr.get('FGD-NEG-MISMATCH').Reason_Detail__c.contains('REJECTED_BOT_VERSION_MISMATCH'), 'Mismatched version must log REJECTED_BOT_VERSION_MISMATCH.');
        }
    }

    @IsTest
    static void testManageBotsMissingAndDeferredQueueableLimit() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('ks03', 'FinOps_Guard_Admin');
        FinOpsTestDataFactory.MockBotActivationGateway noPermGateway = new FinOpsTestDataFactory.MockBotActivationGateway();
        noPermGateway.allowManageBots = false;
        Id targetVer = FinOpsTestDataFactory.fakeBotVersionId(99);

        System.runAs(adminUser) {
            resetVerificationHooks();
            FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>{
                'agentforce_sdr_outbound' => buildKillPolicy('Agentforce_SDR_Outbound', 'HARD_STOP_AND_KILL', false)
            };
            FinOpsGuardrailControlHelper.testActiveBotVersionsOverride = new Map<String, Id>{
                'agentforce_sdr_outbound' => targetVer
            };
            AgentKillSwitchVerifier.testAuthorizedManualUserIds = new Set<Id>{ adminUser.Id };

            AgentKillSwitchQueueable.KillSwitchRequest req = buildReq('Agentforce_SDR_Outbound', targetVer, 'FGD-NOPERM-1');
            req.policyDeveloperName = 'MANUAL_OVERRIDE';
            req.triggeredByUserId = adminUser.Id;

            Test.startTest();
            System.enqueueJob(new AgentKillSwitchQueueable(
                new List<AgentKillSwitchQueueable.KillSwitchRequest>{ req },
                noPermGateway
            ));

            // Test DEFERRED_QUEUEABLE_LIMIT when queueable limit is exhausted (MW-12)
            FinOpsCircuitTripTriggerHandler.testForceQueueableLimitExhausted = true;
            FinOpsCircuitTripTriggerHandler.handleAfterInsert(new List<FinOps_Circuit_Trip__e>{
                new FinOps_Circuit_Trip__e(
                    Bot_Api_Name__c = 'Agentforce_SDR_Outbound',
                    Bot_Version_Id__c = String.valueOf(targetVer),
                    Policy_Developer_Name__c = 'MANUAL_OVERRIDE',
                    Trip_Reason__c = 'Manual kill while queueable full',
                    Action_Mode__c = 'HARD_STOP_AND_KILL',
                    Correlation_Id__c = 'FGD-DEFERRED-1',
                    Triggered_By_User_Id__c = adminUser.Id,
                    Tripped_At__c = Datetime.now()
                )
            });
            Test.stopTest();

            Assert.areEqual(0, noPermGateway.deactivatedVersionIds.size(), 'Gateway must NOT run without Manage Bots permission.');
            List<FinOps_Audit_Log__c> deferredLogs = [
                SELECT Action_Taken__c
                FROM FinOps_Audit_Log__c
                WHERE Correlation_Id__c = 'FGD-DEFERRED-1'
                WITH USER_MODE
            ];
            Assert.areEqual(1, deferredLogs.size(), 'Queueable exhaustion must log a DEFERRED_QUEUEABLE_LIMIT audit entry.');
            Assert.isTrue(
                deferredLogs[0].Action_Taken__c.contains('DEFERRED_QUEUEABLE_LIMIT'),
                'Audit entry must explicitly record DEFERRED_QUEUEABLE_LIMIT.'
            );
        }
    }

    @IsTest
    static void testConnectApiGatewayBeforeAfterStatusVerification() {
        User auditorUser = FinOpsTestDataFactory.createUserWithPermissionSet('aud2', 'FinOps_Guard_Auditor');
        ConnectApiBotActivationGateway prodGateway = new ConnectApiBotActivationGateway();
        Id fakeVer = FinOpsTestDataFactory.fakeBotVersionId(77);

        System.runAs(auditorUser) {
            resetVerificationHooks();

            // 1. Null BotVersionId fails cleanly
            Assert.isFalse(prodGateway.deactivateBotVersion(null, 'NullBot').success, 'Null BotVersionId must fail safely.');

            // 2. Already Inactive short-circuits cleanly (MW-11)
            ConnectApiBotActivationGateway.testObservedStatuses = new List<String>{ 'Inactive' };
            BotActivationResult alreadyOff = prodGateway.deactivateBotVersion(fakeVer, 'AlreadyOffBot');
            Assert.isTrue(alreadyOff.success, 'Already-inactive BotVersion must succeed cleanly.');
            Assert.areEqual('ALREADY_INACTIVE', alreadyOff.transitionState, 'Must report ALREADY_INACTIVE state.');
            Assert.areEqual('Inactive', alreadyOff.previousStatus, 'previousStatus must reflect observed status, never hardcoded Active.');

            // 3. Verified Active -> Inactive transition
            ConnectApiBotActivationGateway.testSkipConnectApiInvoke = true;
            ConnectApiBotActivationGateway.testObservedStatuses = new List<String>{ 'Active', 'Inactive' };
            BotActivationResult verified = prodGateway.deactivateBotVersion(fakeVer, 'VerifiedBot');
            Assert.isTrue(verified.success, 'Verified Active -> Inactive transition must succeed.');
            Assert.areEqual('DEACTIVATED', verified.transitionState, 'Verified transition must report DEACTIVATED.');

            // 4. Still Active after call -> must NOT falsely claim success!
            ConnectApiBotActivationGateway.testObservedStatuses = new List<String>{ 'Active', 'Active' };
            BotActivationResult stillActive = prodGateway.deactivateBotVersion(fakeVer, 'StuckBot');
            Assert.isFalse(stillActive.success, 'BotVersion remaining Active must report failure.');
            Assert.areEqual('STILL_ACTIVE', stillActive.transitionState, 'Must report STILL_ACTIVE when post-check stays Active.');

            // 5. Live ConnectApi invocation in unit test catches exception cleanly
            ConnectApiBotActivationGateway.testSkipConnectApiInvoke = false;
            ConnectApiBotActivationGateway.testObservedStatuses = new List<String>{ 'Active', 'Active' };
            BotActivationResult liveRes = prodGateway.deactivateBotVersion(fakeVer, 'LiveCtxBot');
            Assert.isFalse(liveRes.success, 'Live ConnectApi invocation in test context must return handled failure.');
            Assert.isFalse(prodGateway.hasManageBotsPermission(null), 'Null user id must return false.');
            Assert.isFalse(prodGateway.hasManageBotsPermission(auditorUser.Id), 'Auditor user must not hold Manage Bots.');
        }
    }

    private static AgentKillSwitchQueueable.KillSwitchRequest buildReq(String botName, Id versionId, String corrId) {
        AgentKillSwitchQueueable.KillSwitchRequest req = new AgentKillSwitchQueueable.KillSwitchRequest();
        req.botApiName = botName;
        req.botVersionId = String.valueOf(versionId);
        req.policyDeveloperName = botName + '_Policy';
        req.tripReason = 'Cap exceeded';
        req.actionMode = 'HARD_STOP_AND_KILL';
        req.autoKillRequested = true;
        req.observedCredits = 60000;
        req.creditCap = 50000;
        req.correlationId = corrId;
        req.triggeredByUserId = UserInfo.getUserId();
        req.trippedAt = Datetime.now();
        return req;
    }
}

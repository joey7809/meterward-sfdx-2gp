/**
 * @description Comprehensive unit tests for Layer 1 FinOpsGuardrailService and
 *              FinOpsUsagePulseTriggerHandler covering Platform Cache, Hierarchy Custom Setting
 *              fallback, 10x trigger multiplier detection, 200-record bulkification,
 *              Invocable Flow entry point, and least-privilege System.runAs enforcement.
 */
@IsTest
private class FinOpsGuardrailServiceTest {

    private static FinOpsTestDataFactory.PolicySpec newPolicySpec(
        String name,
        String costCenter,
        String actionMode
    ) {
        FinOpsTestDataFactory.PolicySpec spec = new FinOpsTestDataFactory.PolicySpec();
        spec.devName = name;
        spec.botApiName = name;
        spec.costCenter = costCenter;
        spec.actionMode = actionMode;
        return spec;
    }

    private static FinOpsTestDataFactory.RateCardSpec newRateCardSpec(
        String devName,
        String actionType,
        Decimal creditsPerUnit
    ) {
        FinOpsTestDataFactory.RateCardSpec spec = new FinOpsTestDataFactory.RateCardSpec();
        spec.devName = devName;
        spec.actionType = actionType;
        spec.creditsPerUnit = creditsPerUnit;
        spec.unitPriceUsd = 0.005;
        spec.triggerMultiplier = 1.0;
        spec.isSandbox = false;
        return spec;
    }

    private static void seedInMemoryPoliciesAndRates() {
        FinOpsGuardrailService.testInMemoryCache.clear();
        FinOpsGuardrailService.forceCacheFallbackInTest = false;
        FinOpsGuardrailService.testEmergencyKillPermissionOverride = null;
        FinOpsGuardrailService.testSandboxOverride = false;

        FinOpsTestDataFactory.PolicySpec serviceSpec = newPolicySpec('Service_Bot', 'CC-2100-SERVICE', 'HARD_STOP_AND_KILL');
        serviceSpec.dailyCap = 100;
        serviceSpec.hourlyCap = 5;
        serviceSpec.autoKill = true;

        FinOpsTestDataFactory.PolicySpec throttleSpec = newPolicySpec('Throttle_Bot', 'CC-1100-SALES', 'SOFT_THROTTLE');
        throttleSpec.dailyCap = 500;
        throttleSpec.hourlyCap = 2;

        FinOpsTestDataFactory.PolicySpec monitorSpec = newPolicySpec('Monitor_Bot', 'CC-4100-REVOPS', 'MONITOR_ONLY');
        monitorSpec.dailyCap = 30;
        monitorSpec.hourlyCap = 1;

        FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>{
            'service_bot' => FinOpsTestDataFactory.buildPolicy(serviceSpec),
            'throttle_bot' => FinOpsTestDataFactory.buildPolicy(throttleSpec),
            'monitor_bot' => FinOpsTestDataFactory.buildPolicy(monitorSpec)
        };

        FinOpsTestDataFactory.RateCardSpec standardRate = newRateCardSpec('Standard', 'STANDARD_ACTION', 20);
        FinOpsTestDataFactory.RateCardSpec simpleTrapRate = newRateCardSpec('Simple_Trap', 'SIMPLE_TOPIC_FLOW', 2);
        simpleTrapRate.triggerMultiplier = 10.0;

        FinOpsGuardrailService.testRateCardsByType = new Map<String, Flex_Credit_Rate_Card__mdt>{
            'standard_action' => FinOpsTestDataFactory.buildRateCard(standardRate),
            'simple_topic_flow' => FinOpsTestDataFactory.buildRateCard(simpleTrapRate)
        };
    }

    @IsTest
    static void testAllowWithinBudgetAnd10xMultiplierTrip() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('admn', 'FinOps_Guard_Admin');
        FinOpsTestDataFactory.MockBotActivationGateway mockGateway = new FinOpsTestDataFactory.MockBotActivationGateway();
        AgentKillSwitchQueueable.testGatewayOverride = mockGateway;

        System.runAs(adminUser) {
            seedInMemoryPoliciesAndRates();

            // 1. Standard action allowed (20 credits <= 100 daily cap)
            FinOpsGuardrailService.GuardrailRequest req1 = new FinOpsGuardrailService.GuardrailRequest();
            req1.botApiName = 'Service_Bot';
            req1.botVersionId = String.valueOf(FinOpsTestDataFactory.fakeBotVersionId(1));
            req1.actionType = 'STANDARD_ACTION';
            req1.actionUnits = 1;

            FinOpsGuardrailService.GuardrailDecision d1 = FinOpsGuardrailService.checkBudget(req1);
            Assert.isTrue(d1.allowed, 'First action within budget must be allowed.');
            Assert.areEqual('ALLOWED', d1.decision, 'Allowed request must return ALLOWED decision code.');
            Assert.areEqual(20, d1.estimatedCredits, 'Single standard action must estimate 20 Flex Credits.');
            Assert.areEqual(80, d1.remainingDailyCredits, 'Remaining daily credits must drop from 100 to 80.');

            // 2. Flow/Trigger 10x multiplier trap: 5 units * 2 base * 10x = 100 credits -> total 120 > 100 cap -> TRIP!
            FinOpsGuardrailService.GuardrailRequest req2 = new FinOpsGuardrailService.GuardrailRequest();
            req2.botApiName = 'Service_Bot';
            req2.botVersionId = String.valueOf(FinOpsTestDataFactory.fakeBotVersionId(1));
            req2.actionType = 'SIMPLE_TOPIC_FLOW';
            req2.actionUnits = 5;
            req2.triggersFlowOrApex = true;

            Test.startTest();
            FinOpsGuardrailService.GuardrailDecision d2 = FinOpsGuardrailService.checkBudget(req2);
            Test.getEventBus().deliver();
            Test.stopTest();

            Assert.isFalse(d2.allowed, 'Breaching daily cap via 10x trigger multiplier must block.');
            Assert.areEqual('BLOCKED', d2.decision, 'Daily cap breach under HARD_STOP_AND_KILL must return BLOCKED.');
            Assert.isTrue(d2.circuitTripped, 'Circuit must be flagged tripped.');
            Assert.areEqual(100, d2.estimatedCredits, '5 * 2 * 10x multiplier must equal 100 credits.');

            // Subsequent call sees already-tripped circuit in Layer 1 cache
            FinOpsGuardrailService.GuardrailDecision d3 = FinOpsGuardrailService.checkBudget(req1);
            Assert.isFalse(d3.allowed, 'Subsequent requests after trip must stay blocked.');
            Assert.isTrue(d3.circuitTripped, 'Subsequent blocked response must report circuitTripped as true.');

            // Verify Platform Events fired both Usage Pulse audit rollup and Layer 2 Kill Switch
            List<FinOps_Audit_Log__c> logs = [
                SELECT Event_Type__c, Bot_Api_Name__c
                FROM FinOps_Audit_Log__c
                WHERE Bot_Api_Name__c = 'Service_Bot'
                WITH USER_MODE
            ];
            Assert.isTrue(!logs.isEmpty(), 'Async Platform Event triggers must persist FinOps_Audit_Log__c.');
        }
    }

    @IsTest
    static void testSoftThrottleMonitorOnlyAndFallbackCustomSetting() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('adm2', 'FinOps_Guard_Admin');

        System.runAs(adminUser) {
            seedInMemoryPoliciesAndRates();

            // Soft throttle after 2 hourly actions
            FinOpsGuardrailService.GuardrailRequest tReq = new FinOpsGuardrailService.GuardrailRequest();
            tReq.botApiName = 'Throttle_Bot';
            tReq.actionType = 'STANDARD_ACTION';

            Assert.isTrue(FinOpsGuardrailService.checkBudget(tReq).allowed, 'First hourly action for Throttle_Bot must be allowed.');
            Assert.isTrue(FinOpsGuardrailService.checkBudget(tReq).allowed, 'Second hourly action for Throttle_Bot must be allowed.');
            FinOpsGuardrailService.GuardrailDecision throttled = FinOpsGuardrailService.checkBudget(tReq);
            Assert.isFalse(throttled.allowed, '3rd hourly action must trigger SOFT_THROTTLE.');
            Assert.areEqual('THROTTLED', throttled.decision, 'Soft-throttled request must return THROTTLED decision code.');

            // Monitor-only logs warning without blocking
            FinOpsGuardrailService.GuardrailRequest mReq = new FinOpsGuardrailService.GuardrailRequest();
            mReq.botApiName = 'Monitor_Bot';
            mReq.actionUnits = 2; // 40 credits > 30 cap
            FinOpsGuardrailService.GuardrailDecision monitored = FinOpsGuardrailService.checkBudget(mReq);
            Assert.isTrue(monitored.allowed, 'MONITOR_ONLY must never block execution.');
            Assert.areEqual('MONITOR_WARNING', monitored.decision, 'MONITOR_ONLY breach must return MONITOR_WARNING decision code.');

            // Fallback to Hierarchy Custom Setting when Platform Cache is unavailable
            insert new FinOps_Circuit_State__c(
                SetupOwnerId = UserInfo.getOrganizationId(),
                Is_Tripped__c = true,
                Tripped_Reason__c = 'Custom Setting Emergency Override',
                Active_Bot_Api_Name__c = 'Unlisted_Bot',
                Hourly_Counter_Snapshot__c = 99,
                Daily_Credits_Snapshot__c = 9999
            );

            FinOpsGuardrailService.forceCacheFallbackInTest = true;
            FinOpsGuardrailService.GuardrailRequest fallbackReq = new FinOpsGuardrailService.GuardrailRequest();
            fallbackReq.botApiName = 'Unlisted_Bot';
            FinOpsGuardrailService.GuardrailDecision fallbackDec = FinOpsGuardrailService.checkBudget(fallbackReq);
            Assert.isFalse(fallbackDec.allowed, 'Fallback Custom Setting tripped flag must block unlisted bot.');
            Assert.areEqual('CUSTOM_SETTING_FALLBACK', fallbackDec.cacheSource, 'Cache-evicted fallback must report CUSTOM_SETTING_FALLBACK.');
        }
    }

    @IsTest
    static void testBulk200InvocableAndFailClosedEdgeCases() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('blk1', 'FinOps_Guard_Admin');

        System.runAs(adminUser) {
            seedInMemoryPoliciesAndRates();
            // High cap bot for clean 200-record bulk test
            FinOpsTestDataFactory.PolicySpec bulkSpec = newPolicySpec('Bulk_Bot', 'CC-2100-SERVICE', 'HARD_STOP');
            bulkSpec.dailyCap = 100000;
            bulkSpec.hourlyCap = 500;
            FinOpsGuardrailService.testPoliciesByBot.put('bulk_bot', FinOpsTestDataFactory.buildPolicy(bulkSpec));

            List<FinOpsGuardrailService.GuardrailRequest> bulkReqs = new List<FinOpsGuardrailService.GuardrailRequest>();
            for (Integer i = 0; i < 200; i++) {
                FinOpsGuardrailService.GuardrailRequest r = new FinOpsGuardrailService.GuardrailRequest();
                r.botApiName = 'Bulk_Bot';
                r.actionType = 'STANDARD_ACTION';
                r.actionUnits = 1;
                bulkReqs.add(r);
            }

            Test.startTest();
            List<FinOpsGuardrailService.GuardrailDecision> results =
                FinOpsGuardrailService.evaluateGuardrail(bulkReqs);
            Test.stopTest();

            Assert.areEqual(200, results.size(), 'Bulk invocable call must return 200 decisions.');
            Assert.isTrue(results[199].allowed, '200th call within bulk cap must be allowed.');
            Assert.areEqual(96000, results[199].remainingDailyCredits, '200 * 20 = 4000 credits deducted from 100000.');

            // Null and blank fail-closed checks
            Assert.isFalse(FinOpsGuardrailService.checkBudget(null).allowed, 'Null request must fail closed.');
            FinOpsGuardrailService.GuardrailRequest blankReq = new FinOpsGuardrailService.GuardrailRequest();
            blankReq.botApiName = '';
            Assert.isFalse(FinOpsGuardrailService.checkBudget(blankReq).allowed, 'Blank botApiName must fail closed.');
        }
    }

    @IsTest
    static void testManualTripAndResetEnforceLeastPrivilege() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('adm3', 'FinOps_Guard_Admin');
        User auditorUser = FinOpsTestDataFactory.createUserWithPermissionSet('aud1', 'FinOps_Guard_Auditor');

        // Least-privilege Auditor cannot trip or reset circuits
        System.runAs(auditorUser) {
            seedInMemoryPoliciesAndRates();
            Boolean tripDenied = false;
            try {
                FinOpsGuardrailService.tripCircuitManually('Service_Bot', null, 'Unauthorized attempt');
            } catch (SecurityException ex) {
                tripDenied = true;
            }
            Assert.isTrue(tripDenied, 'Auditor without Emergency Kill custom permission must be blocked from tripping.');

            Boolean resetDenied = false;
            try {
                FinOpsGuardrailService.resetCircuit('Service_Bot', 'Unauthorized reset');
            } catch (SecurityException ex) {
                resetDenied = true;
            }
            Assert.isTrue(resetDenied, 'Auditor without Emergency Kill custom permission must be blocked from resetting.');
        }

        // Admin user can trip and reset cleanly
        System.runAs(adminUser) {
            seedInMemoryPoliciesAndRates();
            Test.startTest();
            String tripCorr = FinOpsGuardrailService.tripCircuitManually(
                'Service_Bot',
                String.valueOf(FinOpsTestDataFactory.fakeBotVersionId(7)),
                'Runaway loop detected'
            );
            String resetCorr = FinOpsGuardrailService.resetCircuit('Service_Bot', 'Root cause fixed in Flow.');
            Test.stopTest();

            Assert.isNotNull(tripCorr, 'Admin manual circuit trip must return a correlation identifier.');
            Assert.isNotNull(resetCorr, 'Admin circuit reset must return a correlation identifier.');
            FinOpsGuardrailService.CacheReadResult afterReset = FinOpsGuardrailService.inspectCounterState('Service_Bot');
            Assert.isFalse(afterReset.state.isTripped, 'Circuit must be armed after admin reset.');
        }
    }

    @IsTest
    static void testSafeObserveOnlyDefaultAndAllowlistBypass() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('sbx1', 'FinOps_Guard_Admin');

        System.runAs(adminUser) {
            seedInMemoryPoliciesAndRates();

            // 1. Blank Action_Mode__c must default strictly to MONITOR_ONLY (Observe & Alert)
            FinOpsTestDataFactory.PolicySpec blankSpec = newPolicySpec('Default_Safe_Bot', 'CC-3100-OPS', null);
            blankSpec.dailyCap = 10;
            blankSpec.hourlyCap = 1;
            FinOpsGuardrailService.testPoliciesByBot.put('default_safe_bot', FinOpsTestDataFactory.buildPolicy(blankSpec));

            FinOpsGuardrailService.GuardrailRequest safeReq = new FinOpsGuardrailService.GuardrailRequest();
            safeReq.botApiName = 'Default_Safe_Bot';
            safeReq.actionType = 'STANDARD_ACTION';
            FinOpsGuardrailService.GuardrailDecision safeDec = FinOpsGuardrailService.checkBudget(safeReq);
            Assert.isTrue(safeDec.allowed, 'Blank Action_Mode__c must default safely to MONITOR_ONLY.');
            Assert.areEqual('MONITOR_WARNING', safeDec.decision, 'Blank Action_Mode__c over cap must emit MONITOR_WARNING.');

            // 2. Allowlisted critical workflow bypasses HARD_STOP cleanly
            FinOpsTestDataFactory.PolicySpec allowSpec = newPolicySpec('Checkout_Critical_Bot', 'CC-1000-REV', 'HARD_STOP_AND_KILL');
            allowSpec.dailyCap = 10;
            allowSpec.hourlyCap = 1;
            allowSpec.autoKill = true;
            FinOps_Budget_Policy__mdt allowlistPolicy = FinOpsTestDataFactory.buildPolicy(allowSpec);
            allowlistPolicy.Is_Allowlisted__c = true;
            FinOpsGuardrailService.testPoliciesByBot.put('checkout_critical_bot', allowlistPolicy);

            FinOpsGuardrailService.GuardrailRequest critReq = new FinOpsGuardrailService.GuardrailRequest();
            critReq.botApiName = 'Checkout_Critical_Bot';
            critReq.actionType = 'STANDARD_ACTION';
            FinOpsGuardrailService.GuardrailDecision critDec = FinOpsGuardrailService.checkBudget(critReq);
            Assert.isTrue(critDec.allowed, 'Allowlisted workflow must bypass hard stops.');
            Assert.areEqual('ALLOWLIST_BYPASS', critDec.decision, 'Allowlisted bypass must return ALLOWLIST_BYPASS decision code.');
            Assert.isTrue(critDec.isAllowlisted, 'Allowlisted bypass decision must flag isAllowlisted as true.');
        }
    }

    @IsTest
    static void testSandboxAutoDetectionCreditRates() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('sbx2', 'FinOps_Guard_Admin');

        System.runAs(adminUser) {
            seedInMemoryPoliciesAndRates();

            FinOpsTestDataFactory.PolicySpec sbxSpec = newPolicySpec('Default_Safe_Bot', 'CC-3100-OPS', null);
            sbxSpec.dailyCap = 10;
            sbxSpec.hourlyCap = 1;
            FinOpsGuardrailService.testPoliciesByBot.put('default_safe_bot', FinOpsTestDataFactory.buildPolicy(sbxSpec));

            // Zero-SOQL Sandbox auto-detection applies 16 credits (Standard) and 24 credits (Voice)
            FinOpsGuardrailService.testSandboxOverride = true;
            FinOpsGuardrailService.GuardrailRequest sbxStd = new FinOpsGuardrailService.GuardrailRequest();
            sbxStd.botApiName = 'Default_Safe_Bot';
            sbxStd.actionType = 'STANDARD_ACTION';
            FinOpsGuardrailService.GuardrailDecision sbxStdDec = FinOpsGuardrailService.checkBudget(sbxStd);
            Assert.areEqual('SANDBOX', sbxStdDec.environmentType, 'Sandbox override must tag environmentType as SANDBOX.');
            Assert.areEqual(16, sbxStdDec.estimatedCredits, 'Sandbox standard action must meter at 16 credits.');

            FinOpsGuardrailService.GuardrailRequest sbxVoice = new FinOpsGuardrailService.GuardrailRequest();
            sbxVoice.botApiName = 'Default_Safe_Bot';
            sbxVoice.actionType = 'VOICE_TURN';
            FinOpsGuardrailService.GuardrailDecision sbxVoiceDec = FinOpsGuardrailService.checkBudget(sbxVoice);
            Assert.areEqual(24, sbxVoiceDec.estimatedCredits, 'Sandbox voice action must meter at 24 credits.');
        }
    }
}

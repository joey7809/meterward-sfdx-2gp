/**
 * @description Comprehensive unit tests for Layer 1 FinOpsGuardrailService, FinOpsGuardrailFacade,
 *              FinOpsBudgetCounterHelper, FinOpsGuardrailCacheHelper, and FinOpsUsagePulseTriggerHandler.
 *              Covers MW-02 (1-entry and 200-entry @InvocableMethod ordering), MW-03 (global Facade),
 *              MW-04 (Observe-Only fault/null/missing-policy safety), MW-05 (durable FOR UPDATE
 *              concurrent reservation + idempotency), MW-09 (namespace-safe cache & bot isolation),
 *              MW-11 (counter reset vs bot reactivation), MW-12 (publish failure logging & DECISION_ATTEMPT),
 *              and MW-14 (full-path latency measurement).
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
        FinOpsGuardrailCacheHelper.testNamespaceOverride = null;
        FinOpsGuardrailCacheHelper.testSimulateCacheReadFailure = false;
        FinOpsGuardrailCacheHelper.testSimulateCacheWriteFailure = false;
        FinOpsBudgetCounterHelper.testForceDurableUnavailable = false;
        FinOpsBudgetCounterStore.testForceInsertFailure = false;
        FinOpsBudgetCounterStore.testForceUpdateFailure = false;
        FinOpsBudgetCounterHelper.invalidateInspectCache();
        FinOpsGuardrailRuntimeHelper.testSimulatedPublishFailures = 0;
        FinOpsGuardrailControlHelper.testActiveBotVersionsOverride = null;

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
    static void testDurableReservationConcurrencyAndIdempotency() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('dur1', 'FinOps_Guard_Admin');

        System.runAs(adminUser) {
            seedInMemoryPoliciesAndRates();
            Datetime nowUtc = Datetime.now();
            insert new FinOps_Budget_Counter__c(
                Counter_Key__c = FinOpsBudgetCounterHelper.buildCounterKey(
                    UserInfo.getOrganizationId(),
                    'PRODUCTION',
                    'Service_Bot'
                ),
                Org_Id__c = UserInfo.getOrganizationId(),
                Environment_Type__c = 'PRODUCTION',
                Bot_Api_Name__c = 'Service_Bot',
                Utc_Day_Bucket__c = nowUtc.formatGmt('yyyyMMdd'),
                Utc_Hour_Bucket__c = nowUtc.formatGmt('yyyyMMddHH'),
                Daily_Credits_Reserved__c = 80,
                Hourly_Actions_Reserved__c = 1,
                Is_Tripped__c = false
            );

            // First 20-credit request against 80/100 succeeds atomically
            FinOpsGuardrailService.GuardrailRequest req1 = new FinOpsGuardrailService.GuardrailRequest();
            req1.botApiName = 'Service_Bot';
            req1.actionType = 'STANDARD_ACTION';
            req1.operationId = 'OP-CONCURRENT-1';
            FinOpsGuardrailService.GuardrailDecision d1 = FinOpsGuardrailService.checkBudget(req1);

            Assert.isTrue(d1.allowed, 'First 20-credit request against 80/100 must succeed.');
            Assert.areEqual('DURABLE_COUNTER_LOCKED', d1.cacheSource, 'Enforced policy must report DURABLE_COUNTER_LOCKED.');
            Assert.areEqual(0, d1.remainingDailyCredits, 'Remaining credits must drop to 0 after reserving 100/100.');

            // Retry with the exact same operationId must be idempotent (no double charge)
            FinOpsGuardrailService.GuardrailDecision retryDec = FinOpsGuardrailService.checkBudget(req1);
            Assert.isTrue(retryDec.allowed, 'Idempotent retry of OP-CONCURRENT-1 must be allowed without double-charging.');
            Assert.isTrue(retryDec.reason.contains('Idempotent'), 'Retry reason must confirm idempotent handling.');

            // Clear Platform Cache completely and send second 20-credit request -> durable FOR UPDATE blocks it!
            FinOpsGuardrailService.testInMemoryCache.clear();
            FinOpsGuardrailService.GuardrailRequest req2 = new FinOpsGuardrailService.GuardrailRequest();
            req2.botApiName = 'Service_Bot';
            req2.actionType = 'STANDARD_ACTION';
            req2.operationId = 'OP-CONCURRENT-2';
            FinOpsGuardrailService.GuardrailDecision d2 = FinOpsGuardrailService.checkBudget(req2);

            Assert.isFalse(d2.allowed, 'Second 20-credit request against 100/100 must be blocked even after cache clear.');
            Assert.areEqual('BLOCKED', d2.decision, 'Second concurrent request must return BLOCKED.');
            Assert.isTrue(d2.circuitTripped, 'Breaching daily cap must trip durable circuit.');

            // MW-05 REV-0002 regression: interleaved A -> B -> A must reserve 40 unique credits (NOT 60!)
            FinOpsTestDataFactory.PolicySpec abaSpec = newPolicySpec('Aba_Bot', 'CC-2100-SERVICE', 'HARD_STOP');
            abaSpec.dailyCap = 100;
            abaSpec.hourlyCap = 50;
            FinOpsGuardrailService.testPoliciesByBot.put('aba_bot', FinOpsTestDataFactory.buildPolicy(abaSpec));

            FinOpsGuardrailService.GuardrailRequest reqA1 = new FinOpsGuardrailService.GuardrailRequest();
            reqA1.botApiName = 'Aba_Bot';
            reqA1.actionType = 'STANDARD_ACTION';
            reqA1.operationId = 'OP-A';
            FinOpsGuardrailService.GuardrailRequest reqB = new FinOpsGuardrailService.GuardrailRequest();
            reqB.botApiName = 'Aba_Bot';
            reqB.actionType = 'STANDARD_ACTION';
            reqB.operationId = 'OP-B';
            FinOpsGuardrailService.GuardrailRequest reqA2 = new FinOpsGuardrailService.GuardrailRequest();
            reqA2.botApiName = 'Aba_Bot';
            reqA2.actionType = 'STANDARD_ACTION';
            reqA2.operationId = 'OP-A';

            FinOpsGuardrailService.checkBudget(reqA1);
            FinOpsGuardrailService.checkBudget(reqB);
            FinOpsGuardrailService.GuardrailDecision abaDup = FinOpsGuardrailService.checkBudget(reqA2);
            Assert.isTrue(abaDup.allowed, 'Duplicate interleaved OP-A must succeed idempotently.');
            Assert.isTrue(abaDup.reason.contains('Idempotent'), 'Interleaved A-B-A must report idempotent retry.');
            Assert.areEqual(60, abaDup.remainingDailyCredits, 'A(20) + B(20) + dup A must reserve 40 unique credits (60 remaining of 100).');

            // MW-05 UTC day rollover must NOT restore prior UTC day lastOperationId
            FinOps_Budget_Counter__c priorDayRec = new FinOps_Budget_Counter__c(
                Utc_Day_Bucket__c = '20260101',
                Utc_Hour_Bucket__c = '2026010100',
                Daily_Credits_Reserved__c = 80,
                Hourly_Actions_Reserved__c = 4,
                Last_Operation_Id__c = 'OP-YESTERDAY'
            );
            FinOpsGuardrailService.CounterState rolled =
                FinOpsBudgetCounterHelper.toCounterState(priorDayRec, nowUtc.formatGmt('yyyyMMdd'), nowUtc.formatGmt('yyyyMMddHH'));
            Assert.areEqual(0, rolled.dailyCredits, 'UTC day rollover must reset dailyCredits to 0.');
            Assert.isNull(rolled.lastOperationId, 'UTC day rollover must clear prior UTC day lastOperationId.');

            // MW-05 REV-0003 regression: atomic rollback when counter update fails leaves 0 OPDEDUP rows,
            // reflects DURABLE_WRITE_FAILED + BLOCKED, and allows retry to reserve cleanly!
            FinOpsTestDataFactory.PolicySpec atomicSpec = newPolicySpec('Atomic_Bot', 'CC-2100-SERVICE', 'HARD_STOP');
            atomicSpec.dailyCap = 100;
            atomicSpec.hourlyCap = 50;
            FinOpsGuardrailService.testPoliciesByBot.put('atomic_bot', FinOpsTestDataFactory.buildPolicy(atomicSpec));
            insert new FinOps_Budget_Counter__c(
                Counter_Key__c = FinOpsBudgetCounterHelper.buildCounterKey(
                    UserInfo.getOrganizationId(),
                    'PRODUCTION',
                    'Atomic_Bot'
                ),
                Org_Id__c = UserInfo.getOrganizationId(),
                Environment_Type__c = 'PRODUCTION',
                Bot_Api_Name__c = 'Atomic_Bot',
                Utc_Day_Bucket__c = nowUtc.formatGmt('yyyyMMdd'),
                Utc_Hour_Bucket__c = nowUtc.formatGmt('yyyyMMddHH'),
                Daily_Credits_Reserved__c = 80,
                Hourly_Actions_Reserved__c = 1,
                Is_Tripped__c = false
            );

            FinOpsGuardrailService.GuardrailRequest atomicReq = new FinOpsGuardrailService.GuardrailRequest();
            atomicReq.botApiName = 'Atomic_Bot';
            atomicReq.actionType = 'STANDARD_ACTION';
            atomicReq.operationId = 'OP-ATOMIC-ROLLBACK-1';

            FinOpsBudgetCounterStore.testForceUpdateFailure = true;
            FinOpsGuardrailService.GuardrailDecision failedUpdate = FinOpsGuardrailService.checkBudget(atomicReq);
            FinOpsBudgetCounterStore.testForceUpdateFailure = false;

            Assert.isFalse(failedUpdate.allowed, 'Enforced policy must fail-closed when atomic durable update rolls back.');
            Assert.areEqual('BLOCKED', failedUpdate.decision, 'Atomic rollback under HARD_STOP must return BLOCKED.');
            Assert.areEqual('DURABLE_WRITE_FAILED', failedUpdate.cacheSource, 'Cache source must report DURABLE_WRITE_FAILED.');
            Assert.areEqual(
                1,
                [SELECT COUNT() FROM FinOps_Budget_Counter__c WHERE Bot_Api_Name__c = 'Atomic_Bot' WITH USER_MODE],
                'Rollback must prevent orphaned OPDEDUP row when counter update fails (only original counter row exists).'
            );

            // Retry with exact same operationId after failure clears MUST NOT be falsely deduplicated and MUST reserve 20!
            FinOpsGuardrailService.GuardrailDecision retryAfterRollback = FinOpsGuardrailService.checkBudget(atomicReq);
            Assert.isTrue(retryAfterRollback.allowed, 'Retry after rolled-back commit must succeed cleanly.');
            Assert.areEqual(0, retryAfterRollback.remainingDailyCredits, 'Retry must actually reserve 20 credits (80 -> 100/100).');

            // Insert failure rollback on MONITOR_ONLY preserves Observe-Only bypass without blocking
            FinOpsBudgetCounterStore.testForceInsertFailure = true;
            FinOpsGuardrailService.GuardrailRequest monFailReq = new FinOpsGuardrailService.GuardrailRequest();
            monFailReq.botApiName = 'Monitor_Bot';
            monFailReq.actionType = 'STANDARD_ACTION';
            monFailReq.operationId = 'OP-MON-ROLLBACK-1';
            FinOpsGuardrailService.GuardrailDecision monRollback = FinOpsGuardrailService.checkBudget(monFailReq);
            FinOpsBudgetCounterStore.testForceInsertFailure = false;
            Assert.isTrue(monRollback.allowed, 'Observe-Only MONITOR_ONLY must bypass safely on durable insert rollback.');
            Assert.areEqual('OBSERVE_ERROR_BYPASS', monRollback.decision, 'Observe-Only rollback must return OBSERVE_ERROR_BYPASS.');
            Assert.areEqual('DURABLE_WRITE_FAILED', monRollback.cacheSource, 'Observe-Only rollback must report DURABLE_WRITE_FAILED.');

            // MW-05 REV-0004 regression: >120-char operationIds sharing an identical 120-char prefix
            // MUST NOT collide ('X'*120 + 'A' vs 'X'*120 + 'B'), while exact retry of A MUST deduplicate!
            FinOpsTestDataFactory.PolicySpec longBotSpec = newPolicySpec('LongOp_Bot', 'CC-2100-SERVICE', 'HARD_STOP');
            longBotSpec.dailyCap = 100;
            longBotSpec.hourlyCap = 50;
            FinOpsGuardrailService.testPoliciesByBot.put('longop_bot', FinOpsTestDataFactory.buildPolicy(longBotSpec));

            String shared120 = 'X'.repeat(120);
            String longOpA = shared120 + 'A';
            String longOpB = shared120 + 'B';
            Assert.areNotEqual(
                FinOpsBudgetCounterHelper.toStoredOperationToken(longOpA),
                FinOpsBudgetCounterHelper.toStoredOperationToken(longOpB),
                '121-char operationIds sharing a 120-char prefix must produce distinct stored tokens.'
            );
            Assert.areNotEqual(
                FinOpsBudgetCounterHelper.toStoredOperationToken(longOpA),
                FinOpsBudgetCounterHelper.toStoredOperationToken(
                    FinOpsBudgetCounterHelper.toStoredOperationToken(longOpA)
                ),
                'Literal SHA256: prefixed input must not collide with hashed long operationId token.'
            );

            FinOpsGuardrailService.GuardrailRequest longReqA = new FinOpsGuardrailService.GuardrailRequest();
            longReqA.botApiName = 'LongOp_Bot';
            longReqA.actionType = 'STANDARD_ACTION';
            longReqA.operationId = longOpA;
            FinOpsGuardrailService.GuardrailRequest longReqB = new FinOpsGuardrailService.GuardrailRequest();
            longReqB.botApiName = 'LongOp_Bot';
            longReqB.actionType = 'STANDARD_ACTION';
            longReqB.operationId = longOpB;

            FinOpsGuardrailService.GuardrailDecision decLongA = FinOpsGuardrailService.checkBudget(longReqA);
            Assert.isTrue(decLongA.allowed, 'First 121-char operationId A must succeed.');
            Assert.areEqual(80, decLongA.remainingDailyCredits, 'Operation A must reserve 20 credits (80 remaining).');

            FinOpsGuardrailService.GuardrailDecision decLongB = FinOpsGuardrailService.checkBudget(longReqB);
            Assert.isTrue(decLongB.allowed, 'Distinct 121-char operationId B must succeed.');
            Assert.isFalse(decLongB.reason.contains('Idempotent'), 'Distinct 121-char operationId B must NOT falsely deduplicate against A.');
            Assert.areEqual(60, decLongB.remainingDailyCredits, 'Operation B must reserve its own 20 credits (60 remaining).');

            FinOpsGuardrailService.GuardrailDecision decLongARetry = FinOpsGuardrailService.checkBudget(longReqA);
            Assert.isTrue(decLongARetry.allowed, 'Exact retry of 121-char operationId A must succeed idempotently.');
            Assert.isTrue(decLongARetry.reason.contains('Idempotent'), 'Retry of A after B must detect A-B-A idempotency cleanly.');
            Assert.areEqual(60, decLongARetry.remainingDailyCredits, 'Retry of A must NOT double-charge (still 60 remaining).');
        }
    }

    @IsTest
    static void testAllowWithinBudget10xTripAndDecisionAttemptTag() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('admn', 'FinOps_Guard_Admin');
        FinOpsTestDataFactory.MockBotActivationGateway mockGateway = new FinOpsTestDataFactory.MockBotActivationGateway();
        AgentKillSwitchQueueable.testGatewayOverride = mockGateway;
        Id botVerId = FinOpsTestDataFactory.fakeBotVersionId(1);

        System.runAs(adminUser) {
            seedInMemoryPoliciesAndRates();
            FinOpsGuardrailControlHelper.testActiveBotVersionsOverride = new Map<String, Id>{
                'service_bot' => botVerId
            };

            FinOpsGuardrailService.GuardrailRequest req1 = new FinOpsGuardrailService.GuardrailRequest();
            req1.botApiName = 'Service_Bot';
            req1.botVersionId = String.valueOf(botVerId);
            req1.actionType = 'STANDARD_ACTION';
            req1.actionUnits = 1;

            FinOpsGuardrailService.GuardrailDecision d1 = FinOpsGuardrailService.checkBudget(req1);
            Assert.isTrue(d1.allowed, 'First action within budget must be allowed.');
            Assert.areEqual('ALLOWED', d1.decision, 'Allowed request must return ALLOWED decision code.');
            Assert.areEqual(20, d1.estimatedCredits, 'Single standard action must estimate 20 Flex Credits.');
            Assert.areEqual(80, d1.remainingDailyCredits, 'Remaining daily credits must drop from 100 to 80.');
            Assert.isTrue(d1.latencyMs >= 0, 'Full-path latencyMs must be non-negative.');

            FinOpsGuardrailService.GuardrailRequest req2 = new FinOpsGuardrailService.GuardrailRequest();
            req2.botApiName = 'Service_Bot';
            req2.botVersionId = String.valueOf(botVerId);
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

            List<FinOps_Audit_Log__c> logs = [
                SELECT Event_Type__c, Action_Taken__c
                FROM FinOps_Audit_Log__c
                WHERE Bot_Api_Name__c = 'Service_Bot' AND Execution_Layer__c = 'LAYER_1_INLINE_CACHE'
                WITH USER_MODE
            ];
            Assert.isTrue(!logs.isEmpty(), 'Usage pulse trigger must persist Layer 1 audit rollup.');
            Assert.isTrue(
                logs[0].Action_Taken__c.contains('DECISION_ATTEMPT'),
                'Layer 1 pulse rollup must distinguish DECISION_ATTEMPT from BILLED_EXECUTION.'
            );
        }
    }

    @IsTest
    static void testInvocableOneAnd200OrderingAndGlobalFacade() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('blk1', 'FinOps_Guard_Admin');

        System.runAs(adminUser) {
            seedInMemoryPoliciesAndRates();
            FinOpsTestDataFactory.PolicySpec bulkSpec = newPolicySpec('Bulk_Bot', 'CC-2100-SERVICE', 'HARD_STOP');
            bulkSpec.dailyCap = 100000;
            bulkSpec.hourlyCap = 500;
            FinOpsGuardrailService.testPoliciesByBot.put('bulk_bot', FinOpsTestDataFactory.buildPolicy(bulkSpec));

            // 1-entry invocable check
            FinOpsGuardrailService.GuardrailRequest singleReq = new FinOpsGuardrailService.GuardrailRequest();
            singleReq.botApiName = 'Bulk_Bot';
            singleReq.correlationId = 'CORR-SINGLE-001';
            List<FinOpsGuardrailService.GuardrailDecision> singleOut =
                FinOpsGuardrailService.evaluateGuardrail(new List<FinOpsGuardrailService.GuardrailRequest>{ singleReq });
            Assert.areEqual(1, singleOut.size(), '1-entry evaluateGuardrail must return exactly 1 decision.');
            Assert.areEqual('CORR-SINGLE-001', singleOut[0].correlationId, '1-entry correlationId must match input.');

            // 200-entry invocable check preserving exact 1:1 count and order
            List<FinOpsGuardrailService.GuardrailRequest> bulkReqs = new List<FinOpsGuardrailService.GuardrailRequest>();
            for (Integer i = 0; i < 200; i++) {
                FinOpsGuardrailService.GuardrailRequest r = new FinOpsGuardrailService.GuardrailRequest();
                r.botApiName = 'Bulk_Bot';
                r.actionType = 'STANDARD_ACTION';
                r.actionUnits = 1;
                r.correlationId = 'CORR-ORDER-' + i;
                bulkReqs.add(r);
            }

            Test.startTest();
            List<FinOpsGuardrailService.GuardrailDecision> results =
                FinOpsGuardrailService.evaluateGuardrail(bulkReqs);
            Test.stopTest();

            Assert.areEqual(200, results.size(), 'Bulk invocable call must return exactly 200 decisions.');
            Assert.areEqual('CORR-ORDER-0', results[0].correlationId, 'First decision must preserve input index 0.');
            Assert.areEqual('CORR-ORDER-199', results[199].correlationId, '200th decision must preserve input index 199.');
            Assert.isTrue(results[199].allowed, '200th call within bulk cap must be allowed.');

            // Global subscriber facade check (MW-03)
            FinOpsGuardrailFacade.BudgetRequest facadeReq = new FinOpsGuardrailFacade.BudgetRequest();
            facadeReq.botApiName = 'Monitor_Bot';
            facadeReq.correlationId = 'FACADE-001';
            FinOpsGuardrailFacade.BudgetDecision facadeDec = FinOpsGuardrailFacade.checkBudget(facadeReq);
            Assert.isTrue(facadeDec.allowed, 'Global facade checkBudget must permit Monitor_Bot.');
            Assert.areEqual('FACADE-001', facadeDec.correlationId, 'Global facade must preserve correlationId.');
            List<FinOpsGuardrailFacade.BudgetDecision> facadeBulk = FinOpsGuardrailFacade.evaluateGuardrail(
                new List<FinOpsGuardrailFacade.BudgetRequest>{ facadeReq }
            );
            Assert.areEqual(1, facadeBulk.size(), 'Global facade evaluateGuardrail must return 1:1 list.');
        }
    }

    @IsTest
    static void testObserveOnlySafetyCacheFailuresNamespaceAndBotIsolation() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('obs1', 'FinOps_Guard_Admin');

        System.runAs(adminUser) {
            seedInMemoryPoliciesAndRates();

            // Dynamic namespace-safe partition resolution (MW-09)
            FinOpsGuardrailCacheHelper.testNamespaceOverride = 'fgd';
            Assert.areEqual('fgd.FinOpsGuard', FinOpsGuardrailService.getActiveCachePartitionName(), 'Namespaced package must resolve fgd.FinOpsGuard.');
            FinOpsGuardrailCacheHelper.testNamespaceOverride = '';
            Assert.areEqual('local.FinOpsGuard', FinOpsGuardrailService.getActiveCachePartitionName(), 'Unpackaged org must resolve local.FinOpsGuard.');
            FinOpsGuardrailCacheHelper.testNamespaceOverride = null;

            // Null and blank botApiName NEVER block in default Observe-Only mode (MW-04)
            FinOpsGuardrailService.GuardrailDecision nullDec = FinOpsGuardrailService.checkBudget(null);
            Assert.isTrue(nullDec.allowed, 'Null request in Observe-Only mode must NOT block.');
            Assert.areEqual('OBSERVE_ERROR_BYPASS', nullDec.decision, 'Null request must return OBSERVE_ERROR_BYPASS.');
            Assert.isFalse(nullDec.circuitTripped, 'Observe bypass must never trip circuits.');

            FinOpsGuardrailService.GuardrailRequest blankObserve = new FinOpsGuardrailService.GuardrailRequest();
            blankObserve.botApiName = '';
            Assert.isTrue(FinOpsGuardrailService.checkBudget(blankObserve).allowed, 'Blank botApiName defaults to Observe-Only bypass.');

            FinOpsGuardrailService.GuardrailRequest blankFailClosed = new FinOpsGuardrailService.GuardrailRequest();
            blankFailClosed.botApiName = '';
            blankFailClosed.enforceFailClosed = true;
            Assert.isFalse(FinOpsGuardrailService.checkBudget(blankFailClosed).allowed, 'Opt-in enforceFailClosed must block blank botApiName.');

            // Bot A Custom Setting fallback must NEVER contaminate Bot B or block missing-policy bots!
            insert new FinOps_Circuit_State__c(
                SetupOwnerId = UserInfo.getOrganizationId(),
                Is_Tripped__c = true,
                Tripped_Reason__c = 'Bot A tripped fallback',
                Active_Bot_Api_Name__c = 'Bot_A',
                Hourly_Counter_Snapshot__c = 99,
                Daily_Credits_Snapshot__c = 9999
            );
            FinOpsGuardrailService.forceCacheFallbackInTest = true;
            FinOpsBudgetCounterHelper.testForceDurableUnavailable = true;

            FinOpsGuardrailService.GuardrailRequest unlistedReq = new FinOpsGuardrailService.GuardrailRequest();
            unlistedReq.botApiName = 'Bot_B_Unlisted';
            FinOpsGuardrailService.GuardrailDecision unlistedDec = FinOpsGuardrailService.checkBudget(unlistedReq);
            Assert.isTrue(unlistedDec.allowed, 'Missing policy bot B must never be blocked by Bot A fallback.');
            Assert.areEqual('CACHE_UNAVAILABLE', unlistedDec.cacheSource, 'Bot B with unavailable cache and no fallback must report CACHE_UNAVAILABLE.');

            // Cache read failure must NEVER report PLATFORM_CACHE or PLATFORM_CACHE_HINT
            FinOpsGuardrailService.forceCacheFallbackInTest = false;
            FinOpsGuardrailCacheHelper.testSimulateCacheReadFailure = true;
            FinOpsGuardrailCacheHelper.testSimulateCacheWriteFailure = true;
            FinOpsGuardrailService.GuardrailRequest monitorReq = new FinOpsGuardrailService.GuardrailRequest();
            monitorReq.botApiName = 'Monitor_Bot';
            monitorReq.actionUnits = 2;
            FinOpsGuardrailService.GuardrailDecision monDec = FinOpsGuardrailService.checkBudget(monitorReq);
            Assert.isTrue(monDec.allowed, 'MONITOR_ONLY under cache outage must never block.');
            Assert.areEqual('CACHE_UNAVAILABLE', monDec.cacheSource, 'Failed cache read/write must report CACHE_UNAVAILABLE, never PLATFORM_CACHE.');
        }
    }

    @IsTest
    static void testRuntimeUserIsolationManualTripResetAndPublishFailures() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('adm3', 'FinOps_Guard_Admin');
        User auditorUser = FinOpsTestDataFactory.createUserWithPermissionSet('aud1', 'FinOps_Guard_Auditor');
        User runtimeUser = FinOpsTestDataFactory.createUserWithPermissionSet('run1', 'FinOps_Guard_Runtime_User');

        // Runtime user can run checkBudget with durable counters but cannot publish FinOps_Circuit_Trip__e
        System.runAs(runtimeUser) {
            seedInMemoryPoliciesAndRates();
            Assert.isFalse(
                Schema.sObjectType.FinOps_Circuit_Trip__e.isCreateable(),
                'FinOps_Guard_Runtime_User must NOT have create permission on FinOps_Circuit_Trip__e.'
            );
            FinOpsGuardrailService.GuardrailRequest rtReq = new FinOpsGuardrailService.GuardrailRequest();
            rtReq.botApiName = 'Service_Bot';
            rtReq.actionUnits = 6; // 120 > 100 cap
            FinOpsGuardrailService.GuardrailDecision rtDec = FinOpsGuardrailService.checkBudget(rtReq);
            Assert.isFalse(rtDec.allowed, 'Runtime user breaching HARD_STOP_AND_KILL must still be blocked at Layer 1 durably.');
        }

        // Auditor cannot trip or reset circuits
        System.runAs(auditorUser) {
            seedInMemoryPoliciesAndRates();
            Boolean tripDenied = false;
            try {
                FinOpsGuardrailService.tripCircuitManually('Service_Bot', null, 'Unauthorized attempt');
            } catch (SecurityException ex) {
                tripDenied = true;
            }
            Assert.isTrue(tripDenied, 'Auditor without Emergency Kill custom permission must be blocked from tripping.');
        }

        // Admin trip, reset (distinguishing counter reset from bot reactivation), and publish failure logging
        System.runAs(adminUser) {
            seedInMemoryPoliciesAndRates();
            FinOpsGuardrailRuntimeHelper.testSimulatedPublishFailures = 2;

            Test.startTest();
            String tripCorr = FinOpsGuardrailService.tripCircuitManually(
                'Service_Bot',
                String.valueOf(FinOpsTestDataFactory.fakeBotVersionId(7)),
                'Runaway loop detected'
            );
            Assert.areEqual(2, FinOpsGuardrailService.getLastEventPublishFailureCount(), 'Publish failures must never be discarded.');

            FinOpsGuardrailRuntimeHelper.testSimulatedPublishFailures = 0;
            String resetCorr = FinOpsGuardrailService.resetCircuit('Service_Bot', 'Root cause fixed in Flow.');
            Test.stopTest();

            Assert.isNotNull(tripCorr, 'Admin manual circuit trip must return a correlation identifier.');
            Assert.isNotNull(resetCorr, 'Admin circuit reset must return a correlation identifier.');
            FinOpsGuardrailService.CacheReadResult afterReset = FinOpsGuardrailService.inspectCounterState('Service_Bot');
            Assert.isFalse(afterReset.state.isTripped, 'Circuit must be cleared after admin reset.');

            List<FinOps_Audit_Log__c> resetLogs = [
                SELECT Action_Taken__c, Reason_Detail__c
                FROM FinOps_Audit_Log__c
                WHERE Correlation_Id__c = :resetCorr AND Event_Type__c = 'CIRCUIT_RESET'
                WITH USER_MODE
            ];
            Assert.areEqual(1, resetLogs.size(), 'Circuit reset must persist a CIRCUIT_RESET audit entry.');
            Assert.isTrue(
                resetLogs[0].Reason_Detail__c.contains('does NOT reactivate'),
                'Reset audit log must distinguish counter reset from BotVersion reactivation.'
            );
        }
    }

    @IsTest
    static void testAllowlistSoftThrottleAndSandboxAutoRates() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('sbx2', 'FinOps_Guard_Admin');

        System.runAs(adminUser) {
            seedInMemoryPoliciesAndRates();

            // Soft throttle blocks on 3rd hourly action without tripping circuit
            FinOpsGuardrailService.GuardrailRequest tReq = new FinOpsGuardrailService.GuardrailRequest();
            tReq.botApiName = 'Throttle_Bot';
            Assert.isTrue(FinOpsGuardrailService.checkBudget(tReq).allowed, '1st hourly throttle action allowed.');
            Assert.isTrue(FinOpsGuardrailService.checkBudget(tReq).allowed, '2nd hourly throttle action allowed.');
            FinOpsGuardrailService.GuardrailDecision throttled = FinOpsGuardrailService.checkBudget(tReq);
            Assert.isFalse(throttled.allowed, '3rd hourly action must trigger SOFT_THROTTLE.');
            Assert.areEqual('THROTTLED', throttled.decision, 'Soft-throttled request must return THROTTLED.');
            Assert.isFalse(throttled.circuitTripped, 'SOFT_THROTTLE must not trip circuit.');

            // Allowlisted workflow never blocks and never trips circuit
            FinOpsTestDataFactory.PolicySpec allowSpec = newPolicySpec('Checkout_Critical_Bot', 'CC-1000-REV', 'HARD_STOP_AND_KILL');
            allowSpec.dailyCap = 10;
            allowSpec.hourlyCap = 1;
            allowSpec.autoKill = true;
            allowSpec.allowlisted = true;
            FinOpsGuardrailService.testPoliciesByBot.put('checkout_critical_bot', FinOpsTestDataFactory.buildPolicy(allowSpec));

            FinOpsGuardrailService.GuardrailRequest critReq = new FinOpsGuardrailService.GuardrailRequest();
            critReq.botApiName = 'Checkout_Critical_Bot';
            FinOpsGuardrailService.GuardrailDecision critDec = FinOpsGuardrailService.checkBudget(critReq);
            Assert.isTrue(critDec.allowed, 'Allowlisted workflow must bypass hard stops.');
            Assert.isFalse(critDec.circuitTripped, 'Allowlisted workflow must never trip circuit.');
            Assert.areEqual('ALLOWLIST_BYPASS', critDec.decision, 'Allowlisted breach must return ALLOWLIST_BYPASS.');

            // Sandbox rate detection
            FinOpsGuardrailService.testSandboxOverride = true;
            FinOpsGuardrailService.GuardrailRequest sbxReq = new FinOpsGuardrailService.GuardrailRequest();
            sbxReq.botApiName = 'Monitor_Bot';
            sbxReq.actionType = 'STANDARD_ACTION';
            FinOpsGuardrailService.GuardrailDecision sbxDec = FinOpsGuardrailService.checkBudget(sbxReq);
            Assert.areEqual('SANDBOX', sbxDec.environmentType, 'Sandbox override must tag SANDBOX.');
            Assert.areEqual(16, sbxDec.estimatedCredits, 'Sandbox standard action must meter at 16 credits.');
        }
    }
}

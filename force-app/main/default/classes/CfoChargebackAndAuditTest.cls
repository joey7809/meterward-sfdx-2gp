/**
 * @description End-to-end tests for CfoChargebackQueueable (no Watchdog double-counting,
 *              UNATTRIBUTED tracking, configurable ModelAssumptions, FOCUS 1.0 BillingPeriodEnd),
 *              InvoiceDisputeAuditService (POTENTIAL_OVERLAP_NEEDS_REVIEW, canonical SHA-256 packet),
 *              and FinOpsCommandController (top-level DTOs, QTD calendar quarter, live readiness,
 *              honest async kill-switch REQUESTED state, and production runInvoiceReconciliation).
 */
@IsTest
private class CfoChargebackAndAuditTest {

    private static FinOps_Budget_Policy__mdt buildServiceAgentPolicy() {
        FinOpsTestDataFactory.PolicySpec spec = new FinOpsTestDataFactory.PolicySpec();
        spec.devName = 'Service_Agent_Production';
        spec.botApiName = 'Agentforce_Service_Agent';
        spec.costCenter = 'CC-2100-SERVICE';
        spec.dailyCap = 50000;
        spec.hourlyCap = 500;
        spec.actionMode = 'HARD_STOP_AND_KILL';
        spec.autoKill = true;
        return FinOpsTestDataFactory.buildPolicy(spec);
    }

    private static FinOps_Budget_Policy__mdt buildObservePolicy() {
        FinOpsTestDataFactory.PolicySpec spec = new FinOpsTestDataFactory.PolicySpec();
        spec.devName = 'Sales_SDR_Observe';
        spec.botApiName = 'Agentforce_SDR_Outbound';
        spec.costCenter = 'CC-1100-SALES';
        spec.dailyCap = 25000;
        spec.hourlyCap = 250;
        spec.actionMode = 'MONITOR_ONLY';
        spec.autoKill = false;
        return FinOpsTestDataFactory.buildPolicy(spec);
    }

    private static Id seedCommandControllerTestData() {
        insert new FinOps_Audit_Log__c(
            Bot_Api_Name__c = 'Agentforce_Service_Agent',
            Event_Type__c = 'GUARDRAIL_BLOCK',
            Severity__c = 'CRITICAL',
            Action_Taken__c = 'Blocked runaway loop',
            Credits_Observed__c = 12000,
            Estimated_Cost_USD__c = 60.00,
            Execution_Layer__c = 'LAYER_1_INLINE_CACHE',
            Latency_Ms__c = 14,
            Occurred_At__c = Datetime.now()
        );

        insert new FinOps_Chargeback_Snapshot__c(
            Snapshot_Period__c = '2026-03',
            Department_Cost_Center__c = 'CC-2100-SERVICE',
            Business_Unit__c = 'Customer Operations',
            Bot_Api_Name__c = 'Agentforce_Service_Agent',
            Allocation_Source__c = 'TELEMETRY_DLO',
            Total_Actions__c = 10000,
            Total_Flex_Credits__c = 200000,
            Allocated_Cost_USD__c = 1000.00,
            Budget_USD__c = 1500.00,
            Variance_USD__c = -500.00,
            Recommended_Contract_Model__c = 'FLEX_CREDITS_PAYGO',
            Focus_Export_Key__c = '2026-03|CC-2100-SERVICE|Agentforce_Service_Agent',
            Generated_At__c = Datetime.now()
        );

        FinOps_Invoice_Discrepancy__c disc = new FinOps_Invoice_Discrepancy__c(
            Audit_Period__c = '2026-03',
            Discrepancy_Type__c = 'DATA360_REGRESSION',
            Severity__c = 'HIGH',
            Status__c = 'DETECTED',
            Resource_Api_Name__c = 'Agentforce_Service_Agent',
            Department_Cost_Center__c = 'CC-2100-SERVICE',
            Contracted_Credits__c = 200000,
            Billed_Credits__c = 820000,
            Variance_Credits__c = 620000,
            Disputed_Amount_USD__c = 3100.00,
            Order_Form_Reference__c = 'OF-2026-01',
            Evidence_Summary__c = 'Possible variance pending human review',
            Detected_At__c = Datetime.now()
        );
        insert disc;
        return disc.Id;
    }

    @IsTest
    static void testChargebackQueueableModelAssumptionsAndFocusCsv() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('cfo1', 'FinOps_Guard_Admin');
        FinOpsTestDataFactory.MockSqlQueryGateway mockSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
        mockSql.mockRows = new List<Map<String, Object>>{
            new Map<String, Object>{
                'EventDate__c' => '2026-03-05',
                'ResourceApiName__c' => 'Agentforce_Service_Agent',
                'ActionType__c' => 'STANDARD_ACTION',
                'CostCenter__c' => 'CC-2100-SERVICE',
                'TotalActions' => 25000,
                'TotalCredits' => 500000,
                'UnitPriceUsd' => 0.005
            },
            new Map<String, Object>{
                'EventDate__c' => '2026-03-06',
                'ResourceApiName__c' => 'Agentforce_SDR_Outbound',
                'ActionType__c' => 'STANDARD_ACTION',
                'CostCenter__c' => '=CMD|SALES_INJECTION',
                'TotalActions' => 5000,
                'TotalCredits' => 100000,
                'UnitPriceUsd' => 0.005
            }
        };

        System.runAs(adminUser) {
            DigitalWalletTelemetryService mockTelemetry = new DigitalWalletTelemetryService(mockSql);

            Test.startTest();
            System.enqueueJob(new CfoChargebackQueueable('2026-03', 20, mockTelemetry));
            Test.stopTest();

            List<FinOps_Chargeback_Snapshot__c> snapshots = [
                SELECT Snapshot_Period__c, Department_Cost_Center__c, Business_Unit__c,
                       Bot_Api_Name__c, Total_Actions__c, Total_Flex_Credits__c,
                       Allocated_Cost_USD__c, Budget_USD__c, Variance_USD__c,
                       Flex_Model_Projected_Annual_USD__c, Profile_Pricing_Annual_USD__c,
                       AELA_Threshold_Annual_USD__c, Recommended_Contract_Model__c, Focus_Export_Key__c
                FROM FinOps_Chargeback_Snapshot__c
                WHERE Snapshot_Period__c = '2026-03'
                WITH USER_MODE
                ORDER BY Allocated_Cost_USD__c DESC
            ];

            Assert.areEqual(2, snapshots.size(), 'Two cost-center chargeback snapshots must be upserted.');
            Assert.areEqual(2500.00, snapshots[0].Allocated_Cost_USD__c, '500k credits * 0.005 = 2500 USD.');
            Assert.areEqual('Customer Operations', snapshots[0].Business_Unit__c, 'SERVICE cost center must map to Customer Operations.');

            // Verify FOCUS 1.0 aligned CSV with mandatory exclusive BillingPeriodEnd & formula defense
            String csv = CfoChargebackQueueable.generateFocusCsv(snapshots);
            Assert.isTrue(csv.contains('BillingPeriodStart,BillingPeriodEnd,ChargeCategory'), 'FOCUS 1.0 header with BillingPeriodEnd is required.');
            Assert.isTrue(csv.contains('"2026-03-01T00:00:00Z","2026-04-01T00:00:00Z"'), 'BillingPeriodEnd must be exclusive UTC start of next month.');
            Assert.isTrue(csv.contains('"\'=CMD|SALES_INJECTION"'), 'Leading = must be neutralized against CSV formula injection.');

            // Verify configurable ModelAssumptions and ILLUSTRATIVE_ESTIMATE tagging
            CfoChargebackQueueable.ModelAssumptions customCfg = new CfoChargebackQueueable.ModelAssumptions();
            customCfg.commitDiscountPct = 20.0;
            customCfg.commitAnnualCreditThreshold = 5000000;
            customCfg.profileAnnualPerSeatUsd = 2000.00;
            customCfg.activeSeats = 100;
            customCfg.aelaAnnualFloorUsd = 300000.00;
            CfoChargebackQueueable.ContractComparison customComp =
                CfoChargebackQueueable.evaluateContractModels(10000000, customCfg);
            Assert.areEqual('ILLUSTRATIVE_ESTIMATE', customComp.comparisonBasis, 'Contract comparison must be tagged ILLUSTRATIVE_ESTIMATE.');
            Assert.areEqual('FLEX_COMMIT_PACK', customComp.recommendedModel, 'Custom 20% commit discount must recommend FLEX_COMMIT_PACK.');
            Assert.areEqual(40000.00, customComp.flexCommitAnnualUsd, '10M credits * 0.005 * 0.80 must equal 40000.00 USD.');

            // Verify all 4 default Contract Optimizer regimes
            Assert.areEqual('FLEX_CREDITS_PAYGO', CfoChargebackQueueable.evaluateContractModels(1000000, 50).recommendedModel, 'Low volume must recommend FLEX_CREDITS_PAYGO.');
            Assert.areEqual('FLEX_COMMIT_PACK', CfoChargebackQueueable.evaluateContractModels(12000000, 100).recommendedModel, '12M credits / 100 seats must recommend FLEX_COMMIT_PACK.');
            Assert.areEqual('PROFILE_PRICING_UE', CfoChargebackQueueable.evaluateContractModels(15000000, 20).recommendedModel, 'High credits/seat must recommend PROFILE_PRICING_UE.');
            Assert.areEqual('AELA_ENTERPRISE', CfoChargebackQueueable.evaluateContractModels(80000000, 500).recommendedModel, 'Enterprise volume must recommend AELA_ENTERPRISE.');
        }
    }

    @IsTest
    static void testChargebackFallbackExcludesWatchdogAndTracksUnattributed() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('cfo2', 'FinOps_Guard_Admin');
        FinOpsTestDataFactory.MockSqlQueryGateway emptySql = new FinOpsTestDataFactory.MockSqlQueryGateway();
        emptySql.mockRows = new List<Map<String, Object>>();

        System.runAs(adminUser) {
            FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>();
            insert new List<FinOps_Audit_Log__c>{
                new FinOps_Audit_Log__c(
                    Bot_Api_Name__c = 'Data360_CXI_Enrichment_Agent',
                    Event_Type__c = 'GUARDRAIL_ALLOW',
                    Severity__c = 'INFO',
                    Credits_Observed__c = 40000,
                    Estimated_Cost_USD__c = 200.00,
                    Department_Cost_Center__c = 'CC-4100-REVOPS',
                    Execution_Layer__c = 'LAYER_1_INLINE_CACHE',
                    Occurred_At__c = Datetime.newInstanceGmt(2026, 4, 10, 12, 0, 0)
                ),
                new FinOps_Audit_Log__c(
                    Bot_Api_Name__c = 'Orphan_Unmapped_Agent',
                    Event_Type__c = 'GUARDRAIL_ALLOWLIST_BYPASS',
                    Severity__c = 'WARNING',
                    Credits_Observed__c = 10000,
                    Estimated_Cost_USD__c = 50.00,
                    Department_Cost_Center__c = null,
                    Execution_Layer__c = 'LAYER_1_INLINE_CACHE',
                    Occurred_At__c = Datetime.newInstanceGmt(2026, 4, 11, 12, 0, 0)
                ),
                // Watchdog anomaly log using GUARDRAIL_ALLOWLIST_BYPASS must NEVER be double-counted!
                new FinOps_Audit_Log__c(
                    Bot_Api_Name__c = 'Data360_CXI_Enrichment_Agent',
                    Event_Type__c = 'GUARDRAIL_ALLOWLIST_BYPASS',
                    Severity__c = 'CRITICAL',
                    Credits_Observed__c = 999000,
                    Estimated_Cost_USD__c = 4995.00,
                    Department_Cost_Center__c = 'CC-4100-REVOPS',
                    Execution_Layer__c = 'LAYER_3_FORENSIC_AUDIT',
                    Occurred_At__c = Datetime.newInstanceGmt(2026, 4, 12, 12, 0, 0)
                )
            };

            CfoChargebackRollupHelper.RollupContext ctx = CfoChargebackRollupHelper.collectRollups(
                Date.newInstance(2026, 4, 1),
                new List<DigitalWalletTelemetryService.TelemetryUsageRow>()
            );
            Assert.areEqual(10000, ctx.totalUnattributedCredits, 'Missing-department rows must track exact totalUnattributedCredits.');
            Assert.areEqual(50.00, ctx.totalUnattributedUsd, 'Missing-department rows must track exact totalUnattributedUsd.');

            Test.startTest();
            System.enqueueJob(new CfoChargebackQueueable('2026-04', 25, new DigitalWalletTelemetryService(emptySql)));
            Test.stopTest();

            List<FinOps_Chargeback_Snapshot__c> snaps = [
                SELECT Department_Cost_Center__c, Allocated_Cost_USD__c, Total_Actions__c,
                       Measured_Actions_Cost_USD__c, Measured_Action_Rows__c, Unmeasured_Action_Rows__c,
                       Allocation_Source__c, Estimated_Attempt_Count__c
                FROM FinOps_Chargeback_Snapshot__c
                WHERE Snapshot_Period__c = '2026-04'
                WITH USER_MODE
                ORDER BY Allocated_Cost_USD__c DESC
            ];
            Assert.areEqual(2, snaps.size(), 'Both attributed and UNATTRIBUTED snapshots must be persisted.');
            Assert.areEqual(200.00, snaps[0].Allocated_Cost_USD__c, 'Watchdog anomaly bypass credits must NEVER be double-counted.');
            Assert.areEqual(null, snaps[0].Total_Actions__c, 'Non-DLO DECISION_ATTEMPT logs must NOT be stored as measured Total_Actions__c.');
            Assert.areEqual(0.00, snaps[0].Measured_Actions_Cost_USD__c, 'Non-DLO DECISION_ATTEMPT logs must keep Measured_Actions_Cost_USD__c = 0.');
            Assert.areEqual(0, snaps[0].Measured_Action_Rows__c, 'Non-DLO DECISION_ATTEMPT logs must keep Measured_Action_Rows__c = 0.');
            Assert.areEqual('ESTIMATED_DECISION_ATTEMPT', snaps[0].Allocation_Source__c, 'Fallback snapshots must carry ESTIMATED_DECISION_ATTEMPT provenance.');
            Assert.areEqual(1, snaps[0].Estimated_Attempt_Count__c, 'Pre-execution attempt count must be preserved separately.');
            Assert.areEqual('UNATTRIBUTED', snaps[1].Department_Cost_Center__c, 'Missing department must be aggregated under UNATTRIBUTED.');
            Assert.areEqual(50.00, snaps[1].Allocated_Cost_USD__c, 'UNATTRIBUTED spend must never be converted to zero.');
            Assert.areEqual(null, snaps[1].Total_Actions__c, 'UNATTRIBUTED fallback row must not fabricate measured actions.');
        }
    }

    @IsTest
    static void testChargebackNonDloDecisionAttemptsSeparatedFromConfirmedTelemetry() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('cfo18', 'FinOps_Guard_Admin');
        FinOpsTestDataFactory.MockSqlQueryGateway emptySql = new FinOpsTestDataFactory.MockSqlQueryGateway();
        emptySql.mockRows = new List<Map<String, Object>>();

        System.runAs(adminUser) {
            FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>();
            // MW-18 REV-0014: 10 pre-execution GUARDRAIL_ALLOW decision attempts totaling USD 1.00 (200 cr)
            // plus 1 Watchdog anomaly log (must remain excluded).
            List<FinOps_Audit_Log__c> logs = new List<FinOps_Audit_Log__c>();
            for (Integer i = 0; i < 10; i++) {
                logs.add(new FinOps_Audit_Log__c(
                    Bot_Api_Name__c = 'Agentforce_Service_Agent',
                    Event_Type__c = 'GUARDRAIL_ALLOW',
                    Severity__c = 'INFO',
                    Action_Taken__c = '[DECISION_ATTEMPT] Pre-execution guardrail allow',
                    Credits_Observed__c = 20,
                    Estimated_Cost_USD__c = 0.10,
                    Department_Cost_Center__c = 'CC-2100-SERVICE',
                    Execution_Layer__c = 'LAYER_1_INLINE_CACHE',
                    Pulse_Count__c = 1,
                    Occurred_At__c = Datetime.newInstanceGmt(2026, 6, 10, 12, i, 0)
                ));
            }
            logs.add(new FinOps_Audit_Log__c(
                Bot_Api_Name__c = 'Agentforce_Service_Agent',
                Event_Type__c = 'GUARDRAIL_ALLOWLIST_BYPASS',
                Severity__c = 'CRITICAL',
                Credits_Observed__c = 50000,
                Estimated_Cost_USD__c = 250.00,
                Department_Cost_Center__c = 'CC-2100-SERVICE',
                Execution_Layer__c = 'WATCHDOG_15M',
                Pulse_Count__c = 1,
                Occurred_At__c = Datetime.newInstanceGmt(2026, 6, 10, 13, 0, 0)
            ));
            insert logs;

            Test.startTest();
            System.enqueueJob(new CfoChargebackQueueable('2026-06', 25, new DigitalWalletTelemetryService(emptySql)));
            Test.stopTest();

            FinOpsChargebackMatrixDto dto = FinOpsCommandFinanceHelper.buildChargebackMatrix('2026-06');
            Assert.areEqual(1, dto.rows.size(), 'Single cost-center/bot fallback row must be produced.');
            Assert.areEqual(1.00, dto.totalAllocatedCostUsd, 'Estimated USD 1.00 spend must be preserved (Watchdog USD 250 excluded).');
            Assert.areEqual(1.00, dto.estimatedFallbackCostUsd, 'Estimated fallback spend must be tracked explicitly.');
            Assert.areEqual('ESTIMATED_DECISION_ATTEMPT', dto.allocationSource, 'Matrix provenance must declare ESTIMATED_DECISION_ATTEMPT.');
            Assert.areEqual(null, dto.totalActions, 'Pre-execution attempts must NEVER be reported as measured totalActions (must be null).');
            Assert.areEqual(0.00, dto.measuredActionsCostUsd, 'Measured actions cost must remain USD 0.00 without confirmed DLO telemetry.');
            Assert.areEqual(0, dto.measuredActionRowCount, 'Measured action row count must be 0 without confirmed DLO telemetry.');
            Assert.areEqual(10, dto.totalEstimatedAttempts, 'All 10 pre-execution attempts must be preserved separately.');
            Assert.areEqual('ESTIMATED_DECISION_ATTEMPT', dto.rows[0].allocationSource, 'Row provenance must declare ESTIMATED_DECISION_ATTEMPT.');
            Assert.areEqual(null, dto.rows[0].totalActions, 'Row totalActions must remain null (never 10 measured actions).');
            Assert.areEqual(10, dto.rows[0].estimatedAttemptCount, 'Row estimatedAttemptCount must retain 10.');

            // MW-18 REV-0015 legacy upgrade safeguard: pre-upgrade snapshot with blank Allocation_Source__c
            // and 10 legacy pulses stored in Total_Actions__c MUST map to UNVERIFIED_LEGACY with totalActions=null & measuredCost=0 (never TELEMETRY_DLO / USD 100/1k)!
            insert new FinOps_Chargeback_Snapshot__c(
                Snapshot_Period__c = '2026-07',
                Department_Cost_Center__c = 'CC-2100-SERVICE',
                Business_Unit__c = 'Customer Operations',
                Bot_Api_Name__c = 'Agentforce_Service_Agent',
                Allocation_Source__c = null,
                Total_Actions__c = 10,
                Total_Flex_Credits__c = 200,
                Allocated_Cost_USD__c = 1.00,
                Budget_USD__c = 100.00,
                Variance_USD__c = -99.00,
                Recommended_Contract_Model__c = 'FLEX_CREDITS_PAYGO',
                Focus_Export_Key__c = '2026-07|CC-2100-SERVICE|Agentforce_Service_Agent',
                Generated_At__c = Datetime.now()
            );
            FinOpsChargebackMatrixDto legacyDto = FinOpsCommandFinanceHelper.buildChargebackMatrix('2026-07');
            Assert.areEqual('UNVERIFIED_LEGACY', legacyDto.allocationSource, 'Blank legacy Allocation_Source__c must NEVER default to TELEMETRY_DLO.');
            Assert.areEqual(null, legacyDto.totalActions, 'Unverified legacy snapshot must withhold measured totalActions until recalculated.');
            Assert.areEqual(0.00, legacyDto.measuredActionsCostUsd, 'Unverified legacy snapshot must keep measuredActionsCostUsd = 0.');
            Assert.areEqual(1.00, legacyDto.totalAllocatedCostUsd, 'Legacy allocated USD must remain preserved.');
            Assert.areEqual('UNVERIFIED_LEGACY', legacyDto.rows[0].allocationSource, 'Legacy row source must be UNVERIFIED_LEGACY.');
            Assert.areEqual(null, legacyDto.rows[0].totalActions, 'Legacy row totalActions must be withheld as null.');
        }
    }

    @IsTest
    static void testInvoiceDisputeAuditServiceHonestOverlapAndCanonicalDigest() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('inv1', 'FinOps_Guard_Admin');
        FinOpsTestDataFactory.MockSqlQueryGateway mockSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
        mockSql.mockRows = new List<Map<String, Object>>{
            new Map<String, Object>{
                'EventDate__c' => '2026-03-11',
                'ResourceApiName__c' => 'Data360_CXI_Enrichment_Agent',
                'unittype__c' => 'DATA_CREDITS',
                'ActionType__c' => 'DATA360_CXI_QUERY',
                'CostCenter__c' => 'CC-4100-REVOPS',
                'UsageCategory__c' => 'DATA360_QUERY',
                'EnvironmentType__c' => 'PRODUCTION',
                'CorrelationKey__c' => 'CORR-REG-1',
                'TotalActions' => 50000,
                'TotalCredits' => 500000,
                'UnitPriceUsd' => 0.0075,
                'TriggeredFlow' => false
            },
            new Map<String, Object>{
                'EventDate__c' => '2026-03-12',
                'ResourceApiName__c' => 'Agentforce_Service_Agent',
                'unittype__c' => 'FLEX_CREDITS',
                'ActionType__c' => 'SANDBOX_ACTION',
                'CostCenter__c' => 'CC-2100-SERVICE',
                'UsageCategory__c' => 'AGENTFORCE_FLEX',
                'EnvironmentType__c' => 'SANDBOX',
                'CorrelationKey__c' => 'CORR-SBX-1',
                'TotalActions' => 10000,
                'TotalCredits' => 200000,
                'UnitPriceUsd' => 0.005,
                'TriggeredFlow' => false
            },
            new Map<String, Object>{
                'EventDate__c' => '2026-03-13',
                'ResourceApiName__c' => 'Agentforce_SDR_Outbound',
                'unittype__c' => 'FLEX_CREDITS',
                'ActionType__c' => 'SIMPLE_TOPIC_FLOW',
                'CostCenter__c' => 'CC-1100-SALES',
                'UsageCategory__c' => 'AGENTFORCE_FLEX',
                'EnvironmentType__c' => 'PRODUCTION',
                'CorrelationKey__c' => 'CORR-10X-1',
                'TotalActions' => 5000,
                'TotalCredits' => 100000,
                'UnitPriceUsd' => 0.005,
                'TriggeredFlow' => false
            },
            new Map<String, Object>{
                'EventDate__c' => '2026-03-14',
                'ResourceApiName__c' => 'Agentforce_Service_Agent',
                'unittype__c' => 'FLEX_CREDITS',
                'ActionType__c' => 'STANDARD_ACTION',
                'CostCenter__c' => 'CC-2100-SERVICE',
                'UsageCategory__c' => 'AGENTFORCE_FLEX',
                'EnvironmentType__c' => 'PRODUCTION',
                'CorrelationKey__c' => 'CORR-OVL-62M',
                'TotalActions' => 10000,
                'TotalCredits' => 200000,
                'UnitPriceUsd' => 0.005,
                'TriggeredFlow' => false
            },
            new Map<String, Object>{
                'EventDate__c' => '2026-03-14',
                'ResourceApiName__c' => 'Data360_CXI_Enrichment_Agent',
                'unittype__c' => 'DATA_CREDITS',
                'ActionType__c' => 'DATA360_CXI_QUERY',
                'CostCenter__c' => 'CC-2100-SERVICE',
                'UsageCategory__c' => 'CXI_DATA360',
                'EnvironmentType__c' => 'PRODUCTION',
                'CorrelationKey__c' => 'CORR-OVL-62M',
                'TotalActions' => 10000,
                'TotalCredits' => 620000,
                'UnitPriceUsd' => 0.005,
                'TriggeredFlow' => false
            }
        };

        System.runAs(adminUser) {
            InvoiceDisputeAuditService auditSvc = new InvoiceDisputeAuditService(
                new DigitalWalletTelemetryService(mockSql)
            );
            InvoiceDisputeAuditService.OrderFormContract contract = new InvoiceDisputeAuditService.OrderFormContract();
            contract.orderFormReference = 'OF-2026-ENTERPRISE-01';

            List<FinOps_Invoice_Discrepancy__c> findings =
                auditSvc.auditPeriodAgainstOrderForm('2026-03', contract, false);
            Assert.areEqual(4, findings.size(), 'All 4 distinct billing variance classes must be flagged for human review.');

            Boolean sawPotentialOverlap = false;
            for (FinOps_Invoice_Discrepancy__c d : findings) {
                Assert.areEqual(64, d.Evidence_Hash__c.length(), 'Canonical SHA-256 hex digest must be 64 characters.');
                if (d.Discrepancy_Type__c == InvoiceDisputeEvidenceHelper.POTENTIAL_OVERLAP_TYPE) {
                    sawPotentialOverlap = true;
                    Assert.isTrue(
                        d.Evidence_Summary__c.contains('co-occurrence does not establish double billing'),
                        'Overlap summary must state co-occurrence does not establish double billing.'
                    );
                }
            }
            Assert.isTrue(sawPotentialOverlap, 'CXI + Agentforce co-occurrence must classify as POTENTIAL_OVERLAP_NEEDS_REVIEW.');

            // Persist valid picklist rows and verify full canonical evidence packet digest & provenance label
            List<FinOps_Invoice_Discrepancy__c> persisted =
                auditSvc.auditPeriodAgainstOrderForm('2026-03', contract, true);
            List<Id> discIds = new List<Id>();
            for (FinOps_Invoice_Discrepancy__c d : persisted) {
                if (d.Id != null) {
                    discIds.add(d.Id);
                }
            }
            Assert.isTrue(discIds.size() >= 3, 'Persisted variance records must be available for evidence packet assembly.');

            InvoiceDisputeAuditService.DisputeEvidencePacket packet =
                auditSvc.generateDisputeEvidencePacket(discIds, 'OF-2026-ENTERPRISE-01');
            Assert.areEqual('v2.5.1', packet.ruleVersion, 'Evidence packet must embed rule version v2.5.1.');
            Assert.areEqual(
                InvoiceDisputeEvidenceHelper.INTEGRITY_DIGEST_LABEL,
                packet.hashIntegrityLabel,
                'Packet must explicitly label SHA-256 as export consistency digest only.'
            );
            Assert.isTrue(packet.markdownReport.contains('Verifies Export Consistency Only'), 'Markdown brief must include honest digest scope label.');
            Assert.isTrue(packet.jsonPayload.contains('"ruleVersion" : "v2.5.1"'), 'JSON payload must include ruleVersion v2.5.1.');
        }
    }

    @IsTest
    static void testMw20InvoiceReconciliationHonestActionCountAndCascadeParity() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('inv20', 'FinOps_Guard_Admin');
        String orgId = UserInfo.getOrganizationId();
        InvoiceDisputeAuditService.OrderFormContract contract = new InvoiceDisputeAuditService.OrderFormContract();
        contract.orderFormReference = 'OF-2026-MW20-CHECK';
        contract.contractedUsdPerCredit = 0.005;
        contract.sandboxCreditsPerAction = 16.0;
        contract.cxiBundledWithAgentforce = false;

        System.runAs(adminUser) {
            // 1. Correct Sandbox invoice: 10,000 verified actions x 16 cr = 160,000 cr -> 0 discrepancies!
            FinOpsTestDataFactory.MockSqlQueryGateway cleanGw = new FinOpsTestDataFactory.MockSqlQueryGateway();
            cleanGw.mockRows = new List<Map<String, Object>>{
                new Map<String, Object>{
                    'eventtime__c' => '2026-03-10T10:00:00Z',
                    'orgid__c' => orgId,
                    'resourceidorapiname__c' => 'Agentforce_Service_Agent',
                    'unitsconsumed__c' => 160000,
                    'unittype__c' => 'FLEX_CREDITS',
                    'environmenttype__c' => 'SANDBOX',
                    'ActionType__c' => 'SANDBOX_ACTION',
                    'TotalActions' => 10000,
                    'UnitPriceUsd' => 0.005
                },
                // Verified single action = 16 cr -> 0 discrepancies!
                new Map<String, Object>{
                    'eventtime__c' => '2026-03-10T11:00:00Z',
                    'orgid__c' => orgId,
                    'resourceidorapiname__c' => 'Agentforce_Service_Agent',
                    'unitsconsumed__c' => 16,
                    'unittype__c' => 'FLEX_CREDITS',
                    'environmenttype__c' => 'SANDBOX',
                    'ActionType__c' => 'SANDBOX_ACTION',
                    'TotalActions' => 1,
                    'UnitPriceUsd' => 0.005
                },
                // Cascaded SIMPLE_TOPIC_FLOW (5,000 actions x 2 cr x 10x multiplier = 100,000 cr) -> matches rate card -> 0 discrepancies!
                new Map<String, Object>{
                    'eventtime__c' => '2026-03-10T12:00:00Z',
                    'orgid__c' => orgId,
                    'resourceidorapiname__c' => 'Agentforce_SDR_Outbound',
                    'unitsconsumed__c' => 100000,
                    'unittype__c' => 'FLEX_CREDITS',
                    'environmenttype__c' => 'SANDBOX',
                    'ActionType__c' => 'SIMPLE_TOPIC_FLOW',
                    'TotalActions' => 5000,
                    'UnitPriceUsd' => 0.005,
                    'TriggeredFlow' => true
                },
                // Sandbox Data 360 non-Flex-Credit row -> must NOT emit SANDBOX_BILLED_AS_PROD!
                new Map<String, Object>{
                    'eventtime__c' => '2026-03-10T13:00:00Z',
                    'orgid__c' => orgId,
                    'resourceidorapiname__c' => 'CRM_Sync_Stream',
                    'unitsconsumed__c' => 50000,
                    'unittype__c' => 'DATA_CREDITS',
                    'UsageCategory__c' => 'DATA360_STREAM',
                    'environmenttype__c' => 'SANDBOX'
                }
            };
            List<FinOps_Invoice_Discrepancy__c> cleanFindings =
                new InvoiceDisputeAuditService(new DigitalWalletTelemetryService(cleanGw))
                    .auditPeriodAgainstOrderForm('2026-03', contract, false);
            Assert.areEqual(0, cleanFindings.size(), 'Correct sandbox (10k & 1), cascaded SIMPLE_TOPIC_FLOW (100k), and Sandbox Data 360 must yield 0 discrepancies.');

            // 2. Genuine Sandbox discrepancy: 10,000 actions billed 200,000 cr vs 160,000 expected -> exact USD 200.00 (40,000 cr)!
            FinOpsTestDataFactory.MockSqlQueryGateway genuineGw = new FinOpsTestDataFactory.MockSqlQueryGateway();
            genuineGw.mockRows = new List<Map<String, Object>>{
                new Map<String, Object>{
                    'eventtime__c' => '2026-03-11T10:00:00Z',
                    'orgid__c' => orgId,
                    'resourceidorapiname__c' => 'Agentforce_Service_Agent',
                    'unitsconsumed__c' => 200000,
                    'unittype__c' => 'FLEX_CREDITS',
                    'environmenttype__c' => 'SANDBOX',
                    'ActionType__c' => 'SANDBOX_ACTION',
                    'TotalActions' => 10000,
                    'UnitPriceUsd' => 0.005
                }
            };
            List<FinOps_Invoice_Discrepancy__c> genuineFindings =
                new InvoiceDisputeAuditService(new DigitalWalletTelemetryService(genuineGw))
                    .auditPeriodAgainstOrderForm('2026-03', contract, false);
            Assert.areEqual(1, genuineFindings.size(), 'Genuine sandbox overcharge must produce 1 discrepancy.');
            Assert.areEqual(40000, genuineFindings[0].Variance_Credits__c, 'Genuine sandbox variance must equal exact 40,000 credits.');
            Assert.areEqual(200.00, genuineFindings[0].Disputed_Amount_USD__c, 'Genuine sandbox overcharge must equal exact USD 200.00 (not 999.92).');

            // 3. Incomplete real 6-column DigitalWalletSqlBuilder SELECT (NO TotalActions, NO ActionType__c, 160,000 cr):
            //    MUST NOT default actionCount to 1 or fabricate USD 799.92! Must leave difference UNQUANTIFIED (null)!
            FinOpsTestDataFactory.MockSqlQueryGateway raw6ColGw = new FinOpsTestDataFactory.MockSqlQueryGateway();
            raw6ColGw.mockRows = new List<Map<String, Object>>{
                new Map<String, Object>{
                    'eventtime__c' => '2026-03-12T10:00:00Z',
                    'orgid__c' => orgId,
                    'resourceidorapiname__c' => 'Agentforce_Service_Agent',
                    'unitsconsumed__c' => 160000,
                    'unittype__c' => 'FLEX_CREDITS',
                    'environmenttype__c' => 'SANDBOX'
                }
            };
            DigitalWalletTelemetryService rawTelSvc = new DigitalWalletTelemetryService(raw6ColGw);
            List<FinOps_Invoice_Discrepancy__c> incompleteFindings =
                new InvoiceDisputeAuditService(rawTelSvc).auditPeriodAgainstOrderForm('2026-03', contract, false);
            Assert.areEqual(1, incompleteFindings.size(), 'Incomplete 6-col sandbox row must surface 1 unquantified review note.');
            Assert.isNull(incompleteFindings[0].Contracted_Credits__c, 'Incomplete row must leave Contracted_Credits__c null (unquantified).');
            Assert.isNull(incompleteFindings[0].Variance_Credits__c, 'Incomplete row must leave Variance_Credits__c null (never 159,984).');
            Assert.isNull(incompleteFindings[0].Disputed_Amount_USD__c, 'Incomplete row must leave Disputed_Amount_USD__c null (never USD 799.92).');
            Assert.isTrue(
                incompleteFindings[0].Evidence_Summary__c.contains('Unquantified'),
                'Incomplete row summary must clearly state Unquantified pending evidence.'
            );
            Assert.isNull(rawTelSvc.getLastTelemetryResult().rows[0].actionCount, '6-column SELECT without TotalActions must leave actionCount null.');
            Assert.isFalse(rawTelSvc.getLastTelemetryResult().rows[0].hasExplicitActionCount, '6-column SELECT must set hasExplicitActionCount=false.');
            Assert.isNull(rawTelSvc.getLastTelemetryResult().rows[0].triggeredDownstreamFlow, '6-column SELECT without TriggeredFlow must leave triggeredDownstreamFlow null.');

            // 4. MW-20 REV-0010: Tri-state TriggeredFlow (missing & 'unknown' -> UNQUANTIFIED, never USD 450; explicit false -> USD 450)
            FinOpsTestDataFactory.MockSqlQueryGateway triStateGw = new FinOpsTestDataFactory.MockSqlQueryGateway();
            triStateGw.mockRows = new List<Map<String, Object>>{
                // Missing TriggeredFlow -> UNQUANTIFIED (null USD)
                new Map<String, Object>{
                    'eventtime__c' => '2026-03-13T10:00:00Z',
                    'orgid__c' => orgId,
                    'resourceidorapiname__c' => 'Agentforce_SDR_Outbound',
                    'unitsconsumed__c' => 100000,
                    'unittype__c' => 'FLEX_CREDITS',
                    'environmenttype__c' => 'PRODUCTION',
                    'ActionType__c' => 'SIMPLE_TOPIC_FLOW',
                    'TotalActions' => 5000,
                    'UnitPriceUsd' => 0.005
                },
                // Invalid TriggeredFlow = 'unknown' -> UNQUANTIFIED (null USD)
                new Map<String, Object>{
                    'eventtime__c' => '2026-03-13T11:00:00Z',
                    'orgid__c' => orgId,
                    'resourceidorapiname__c' => 'Agentforce_SDR_Outbound',
                    'unitsconsumed__c' => 100000,
                    'unittype__c' => 'FLEX_CREDITS',
                    'environmenttype__c' => 'SANDBOX',
                    'ActionType__c' => 'SIMPLE_TOPIC_FLOW',
                    'TotalActions' => 5000,
                    'UnitPriceUsd' => 0.005,
                    'TriggeredFlow' => 'unknown'
                },
                // Explicit TriggeredFlow = false -> genuine 90,000 cr / USD 450.00
                new Map<String, Object>{
                    'eventtime__c' => '2026-03-13T12:00:00Z',
                    'orgid__c' => orgId,
                    'resourceidorapiname__c' => 'Agentforce_SDR_Outbound',
                    'unitsconsumed__c' => 100000,
                    'unittype__c' => 'FLEX_CREDITS',
                    'environmenttype__c' => 'PRODUCTION',
                    'ActionType__c' => 'SIMPLE_TOPIC_FLOW',
                    'TotalActions' => 5000,
                    'UnitPriceUsd' => 0.005,
                    'TriggeredFlow' => false
                }
            };
            DigitalWalletTelemetryService triSvc = new DigitalWalletTelemetryService(triStateGw);
            List<FinOps_Invoice_Discrepancy__c> triFindings =
                new InvoiceDisputeAuditService(triSvc).auditPeriodAgainstOrderForm('2026-03', contract, false);
            Assert.areEqual(3, triFindings.size(), 'Tri-state cascade test must emit 2 unquantified + 1 quantified discrepancy.');
            Assert.isNull(triFindings[0].Disputed_Amount_USD__c, 'Omitted TriggeredFlow must remain UNQUANTIFIED (never USD 450).');
            Assert.isNull(triFindings[1].Disputed_Amount_USD__c, 'Invalid TriggeredFlow=unknown must remain UNQUANTIFIED (never USD 450).');
            Assert.areEqual(450.00, triFindings[2].Disputed_Amount_USD__c, 'Explicit TriggeredFlow=false must quantify exact USD 450.00.');
            Assert.isFalse(triSvc.getLastTelemetryResult().rows[0].hasExplicitTriggerCascade, 'Omitted TriggeredFlow must set hasExplicitTriggerCascade=false.');
            Assert.isFalse(triSvc.getLastTelemetryResult().rows[1].hasExplicitTriggerCascade, 'Invalid TriggeredFlow=unknown must set hasExplicitTriggerCascade=false.');
            Assert.isTrue(triSvc.getLastTelemetryResult().rows[2].hasExplicitTriggerCascade, 'Explicit TriggeredFlow=false must set hasExplicitTriggerCascade=true.');

            // 5. MW-20 REV-0010: Demonstrable unitType required (blank -> UNQUANTIFIED, MINUTES -> excluded 0 rows)
            FinOpsTestDataFactory.MockSqlQueryGateway unitGw = new FinOpsTestDataFactory.MockSqlQueryGateway();
            unitGw.mockRows = new List<Map<String, Object>>{
                // Blank unitType with 10,000 actions & 200,000 cr -> UNQUANTIFIED (never USD 200)
                new Map<String, Object>{
                    'eventtime__c' => '2026-03-14T10:00:00Z',
                    'orgid__c' => orgId,
                    'resourceidorapiname__c' => 'Agentforce_Service_Agent',
                    'unitsconsumed__c' => 200000,
                    'environmenttype__c' => 'SANDBOX',
                    'ActionType__c' => 'SANDBOX_ACTION',
                    'TotalActions' => 10000,
                    'UnitPriceUsd' => 0.005
                },
                // Non-Flex MINUTES unitType -> excluded cleanly (0 discrepancies)
                new Map<String, Object>{
                    'eventtime__c' => '2026-03-14T11:00:00Z',
                    'orgid__c' => orgId,
                    'resourceidorapiname__c' => 'Agentforce_Voice_Agent',
                    'unitsconsumed__c' => 200000,
                    'unittype__c' => 'MINUTES',
                    'environmenttype__c' => 'SANDBOX',
                    'ActionType__c' => 'SANDBOX_VOICE',
                    'TotalActions' => 10000,
                    'UnitPriceUsd' => 0.005
                }
            };
            List<FinOps_Invoice_Discrepancy__c> unitFindings =
                new InvoiceDisputeAuditService(new DigitalWalletTelemetryService(unitGw))
                    .auditPeriodAgainstOrderForm('2026-03', contract, false);
            Assert.areEqual(1, unitFindings.size(), 'Blank unitType yields 1 unquantified row while MINUTES is excluded.');
            Assert.isNull(unitFindings[0].Disputed_Amount_USD__c, 'Blank unitType must NOT quantify USD 200.00.');

            // 6. MW-20 REV-0011 & REV-0012: checkRateRegression requires comparable credit unitType (UnitPriceUsd=0.006 vs 0.005)
            //    AND preserves exact measured Billed_Credits__c (200,000 — NEVER inflated to 240,000!)
            FinOpsTestDataFactory.MockSqlQueryGateway rateUnitGw = new FinOpsTestDataFactory.MockSqlQueryGateway();
            rateUnitGw.mockRows = new List<Map<String, Object>>{
                new Map<String, Object>{
                    'eventtime__c' => '2026-03-15T10:00:00Z',
                    'orgid__c' => orgId,
                    'resourceidorapiname__c' => 'Agentforce_Voice_Agent',
                    'unitsconsumed__c' => 200000,
                    'unittype__c' => 'MINUTES',
                    'environmenttype__c' => 'SANDBOX',
                    'ActionType__c' => 'SANDBOX_VOICE',
                    'TotalActions' => 10000,
                    'UnitPriceUsd' => 0.006
                },
                new Map<String, Object>{
                    'eventtime__c' => '2026-03-15T11:00:00Z',
                    'orgid__c' => orgId,
                    'resourceidorapiname__c' => 'Agentforce_Service_Agent',
                    'unitsconsumed__c' => 200000,
                    'environmenttype__c' => 'PRODUCTION',
                    'ActionType__c' => 'STANDARD_ACTION',
                    'TotalActions' => 10000,
                    'UnitPriceUsd' => 0.006
                },
                new Map<String, Object>{
                    'eventtime__c' => '2026-03-15T12:00:00Z',
                    'orgid__c' => orgId,
                    'resourceidorapiname__c' => 'Agentforce_Service_Agent',
                    'unitsconsumed__c' => 200000,
                    'unittype__c' => 'FLEX_CREDITS',
                    'environmenttype__c' => 'PRODUCTION',
                    'ActionType__c' => 'STANDARD_ACTION',
                    'TotalActions' => 10000,
                    'UnitPriceUsd' => 0.006
                }
            };
            InvoiceDisputeAuditService rateUnitSvc =
                new InvoiceDisputeAuditService(new DigitalWalletTelemetryService(rateUnitGw));
            List<FinOps_Invoice_Discrepancy__c> rateUnitFindings =
                rateUnitSvc.auditPeriodAgainstOrderForm('2026-03', contract, true);
            Assert.areEqual(2, rateUnitFindings.size(), 'MINUTES must be excluded; blank unitType -> unquantified; FLEX_CREDITS -> quantified USD 200.');
            Assert.areEqual('DATA360_REGRESSION', rateUnitFindings[0].Discrepancy_Type__c, 'Blank unitType rate deviation flags DATA360_REGRESSION review.');
            Assert.isNull(rateUnitFindings[0].Disputed_Amount_USD__c, 'Blank unitType rate deviation must remain UNQUANTIFIED (never USD 200).');
            Assert.areEqual('DATA360_REGRESSION', rateUnitFindings[1].Discrepancy_Type__c, 'Valid FLEX_CREDITS control flags DATA360_REGRESSION.');
            Assert.areEqual(200000, rateUnitFindings[1].Billed_Credits__c, 'Monetary rate variance MUST preserve exact measured Billed_Credits__c = 200,000 (never 240,000).');
            Assert.areEqual(200000, rateUnitFindings[1].Contracted_Credits__c, 'Monetary rate variance MUST preserve Contracted_Credits__c = 200,000.');
            Assert.areEqual(0, rateUnitFindings[1].Variance_Credits__c, 'Monetary rate variance MUST record Variance_Credits__c = 0 (monetary price delta, not extra credits).');
            Assert.areEqual(200.00, rateUnitFindings[1].Disputed_Amount_USD__c, 'Valid FLEX_CREDITS control at USD 0.006 vs 0.005 must quantify exact USD 200.00.');
            InvoiceDisputeAuditService.DisputeEvidencePacket ratePkt = rateUnitSvc.generateDisputeEvidencePacket(
                new List<Id>{ rateUnitFindings[1].Id },
                'OF-2026-MW20-CHECK'
            );
            Assert.isTrue(ratePkt.jsonPayload.contains('"billedCredits" : 200000'), 'Packet JSON must preserve exact measured billedCredits = 200000.');
            Assert.isTrue(ratePkt.jsonPayload.contains('"varianceBasis" : "MONETARY_UNIT_PRICE_VARIANCE"'), 'Packet JSON must tag monetary unit-price variance explicitly.');

            // 7. MW-20 REV-0012: Period control total vs row-level detail reconciliation (ZERO double-counting!)
            //    (7A) Exact overlap: 1 sandbox row (10k actions -> 200k vs 160k = 40k cr = USD 200) + period totals 160k -> 200k => exact USD 200 (NEVER USD 400!)
            InvoiceDisputeAuditService.OrderFormContract overlapContract = new InvoiceDisputeAuditService.OrderFormContract();
            overlapContract.orderFormReference = 'OF-2026-OVERLAP';
            overlapContract.contractedUsdPerCredit = 0.005;
            overlapContract.sandboxCreditsPerAction = 16.0;
            overlapContract.cxiBundledWithAgentforce = false;
            overlapContract.contractedPeriodCredits = 160000;
            overlapContract.billedPeriodCredits = 200000;

            InvoiceDisputeAuditService overlapSvc =
                new InvoiceDisputeAuditService(new DigitalWalletTelemetryService(genuineGw));
            List<FinOps_Invoice_Discrepancy__c> overlapFindings =
                overlapSvc.auditPeriodAgainstOrderForm('2026-06', overlapContract, true);
            Assert.areEqual(1, overlapFindings.size(), 'Exact overlap between row detail and period totals must NOT emit duplicate PERIOD_INVOICE_RECONCILIATION.');
            Assert.areEqual(200.00, overlapFindings[0].Disputed_Amount_USD__c, 'Exact overlap must total USD 200.00.');
            InvoiceDisputeAuditService.DisputeEvidencePacket overlapPkt = overlapSvc.generateDisputeEvidencePacket(
                new List<Id>{ overlapFindings[0].Id },
                'OF-2026-OVERLAP'
            );
            Assert.areEqual(200.00, overlapPkt.totalDisputedUsd, 'Exact overlap evidence packet must total USD 200.00 (never USD 400.00).');

            //    (7B) Partial overlap / residual unexplained charge: sandbox row explains 40k cr (USD 200) while period excess is 70k cr (USD 350) -> residual 30k cr (USD 150) => total USD 350.00!
            //         MW-20 REV-0013: MUST preserve raw Order Form contracted baseline = 160,000 (NEVER 200,000!) on record, JSON, and DTO while distinguishing 40,000 attributed and 200,000 adjusted base!
            InvoiceDisputeAuditService.OrderFormContract residualContract = new InvoiceDisputeAuditService.OrderFormContract();
            residualContract.orderFormReference = 'OF-2026-RESIDUAL';
            residualContract.contractedUsdPerCredit = 0.005;
            residualContract.sandboxCreditsPerAction = 16.0;
            residualContract.cxiBundledWithAgentforce = false;
            residualContract.contractedPeriodCredits = 160000;
            residualContract.billedPeriodCredits = 230000;

            InvoiceDisputeAuditService residualSvc =
                new InvoiceDisputeAuditService(new DigitalWalletTelemetryService(genuineGw));
            List<FinOps_Invoice_Discrepancy__c> residualFindings =
                residualSvc.auditPeriodAgainstOrderForm('2026-07', residualContract, true);
            Assert.areEqual(2, residualFindings.size(), 'Residual unexplained period excess must emit row detail + net unexplained residual.');
            Assert.areEqual(160000, residualFindings[1].Contracted_Credits__c, 'Raw Order Form contractual baseline MUST remain exact 160,000 (never 200,000).');
            Assert.areEqual(230000, residualFindings[1].Billed_Credits__c, 'Period billed credits MUST equal exact 230,000.');
            Assert.areEqual(30000, residualFindings[1].Variance_Credits__c, 'Net residual variance must equal 30,000 credits (70k - 40k).');
            Assert.areEqual(150.00, residualFindings[1].Disputed_Amount_USD__c, 'Net residual USD must equal USD 150.00.');
            InvoiceDisputeAuditService.DisputeEvidencePacket residualPkt = residualSvc.generateDisputeEvidencePacket(
                new List<Id>{ residualFindings[0].Id, residualFindings[1].Id },
                'OF-2026-RESIDUAL'
            );
            Assert.areEqual(350.00, residualPkt.totalDisputedUsd, 'Row detail (USD 200) + net residual (USD 150) must total exact USD 350.00.');
            Assert.isTrue(residualPkt.jsonPayload.contains('"contractedCredits" : 160000'), 'Residual JSON MUST preserve raw contractedCredits = 160000.');
            Assert.isTrue(residualPkt.jsonPayload.contains('"billedCredits" : 230000'), 'Residual JSON MUST record billedCredits = 230000.');
            Assert.isTrue(residualPkt.jsonPayload.contains('"varianceCredits" : 30000'), 'Residual JSON MUST record varianceCredits = 30000.');
            Assert.isTrue(residualPkt.jsonPayload.contains('"attributedRowVarianceCredits" : 40000'), 'Residual JSON MUST distinguish attributedRowVarianceCredits = 40000.');
            Assert.isTrue(residualPkt.jsonPayload.contains('"adjustedReconciliationBaseCredits" : 200000'), 'Residual JSON MUST distinguish adjustedReconciliationBaseCredits = 200000.');

            List<FinOpsInvoiceDiscrepancyDto> residualDtos = FinOpsCommandController.getInvoiceDiscrepancies('2026-07');
            FinOpsInvoiceDiscrepancyDto periodResidualDto = null;
            for (FinOpsInvoiceDiscrepancyDto dtoItem : residualDtos) {
                if ('PERIOD_INVOICE_RECONCILIATION'.equals(dtoItem.resourceApiName)) {
                    periodResidualDto = dtoItem;
                }
            }
            Assert.isNotNull(periodResidualDto, 'DTO query for 2026-07 must include PERIOD_INVOICE_RECONCILIATION.');
            Assert.areEqual(160000, periodResidualDto.contractedCredits, 'DTO contractedCredits must preserve raw 160,000.');
            Assert.areEqual(40000, periodResidualDto.attributedRowVarianceCredits, 'DTO must expose 40,000 attributedRowVarianceCredits.');
            Assert.areEqual(200000, periodResidualDto.adjustedReconciliationBaseCredits, 'DTO must expose 200,000 adjustedReconciliationBaseCredits.');

            //    (7C) Clean invoice control: 160k contracted vs 160k billed + clean telemetry -> 0 findings!
            InvoiceDisputeAuditService.OrderFormContract cleanTotalsContract = new InvoiceDisputeAuditService.OrderFormContract();
            cleanTotalsContract.orderFormReference = 'OF-2026-CLEAN';
            cleanTotalsContract.contractedUsdPerCredit = 0.005;
            cleanTotalsContract.sandboxCreditsPerAction = 16.0;
            cleanTotalsContract.cxiBundledWithAgentforce = false;
            cleanTotalsContract.contractedPeriodCredits = 160000;
            cleanTotalsContract.billedPeriodCredits = 160000;
            List<FinOps_Invoice_Discrepancy__c> zeroFindings =
                new InvoiceDisputeAuditService(new DigitalWalletTelemetryService(cleanGw))
                    .auditPeriodAgainstOrderForm('2026-08', cleanTotalsContract, false);
            Assert.areEqual(0, zeroFindings.size(), 'Clean invoice with matching period totals must emit 0 findings.');

            //    (7D) Defense-in-depth packet check: co-selecting a standalone un-netted PERIOD_INVOICE_RECONCILIATION with same-period row detail MUST NOT double-count!
            FinOps_Invoice_Discrepancy__c legacyCtrl = overlapSvc.auditContractTotalsOnly('2026-06', overlapContract);
            insert legacyCtrl;
            InvoiceDisputeAuditService.DisputeEvidencePacket separatedPkt = overlapSvc.generateDisputeEvidencePacket(
                new List<Id>{ overlapFindings[0].Id, legacyCtrl.Id },
                'OF-2026-OVERLAP'
            );
            Assert.areEqual(200.00, separatedPkt.totalDisputedUsd, 'Co-selected un-netted control total MUST be separated from row subtotal (USD 200, NEVER USD 400).');
            Assert.isTrue(separatedPkt.jsonPayload.contains('"separatedControlTotalCount" : 1'), 'Packet JSON must disclose separatedControlTotalCount = 1.');
        }
    }

    @IsTest
    static void testCommandControllerEndpointsUnderAdmin() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('ctl1', 'FinOps_Guard_Admin');
        FinOpsTestDataFactory.MockSqlQueryGateway mockSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
        FinOpsCommandController.testTelemetryServiceOverride = new DigitalWalletTelemetryService(mockSql);
        AgentKillSwitchQueueable.testGatewayOverride = new FinOpsTestDataFactory.MockBotActivationGateway();

        System.runAs(adminUser) {
            FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>{
                'agentforce_service_agent' => buildServiceAgentPolicy(),
                'agentforce_sdr_outbound' => buildObservePolicy()
            };
            Id seededDiscrepancyId = seedCommandControllerTestData();

            FinOpsCommandSummaryDto sumQtd = FinOpsCommandController.getCommandCenterSummary('QTD');
            Assert.areEqual('QTD', sumQtd.timeframe, 'Command center summary must echo requested QTD timeframe.');
            Assert.areEqual(2, sumQtd.activePoliciesCount, 'Two active policies must be counted.');
            Assert.areEqual(1, sumQtd.enforcedHardStopCount, 'Only HARD_STOP_AND_KILL policy must be counted as enforced.');
            Assert.areEqual(1, sumQtd.observeOnlyPoliciesCount, 'MONITOR_ONLY policy must be tracked separately from enforced.');
            Assert.areEqual(5000000, sumQtd.wallet.entitledCredits, 'Top-level FinOpsWalletCardDto must preserve entitled credits.');
            Assert.areEqual(1, sumQtd.windowStartUtc.dayGmt(), 'QTD windowStartUtc must start on day 1 of the real UTC calendar quarter.');
            Assert.areEqual(5, sumQtd.readinessItems.size(), 'Server readiness checklist must return all 5 live-checked items.');
            Assert.areEqual('UNVERIFIED', sumQtd.readinessItems[0].status, 'External security review check must honestly report UNVERIFIED.');

            List<FinOpsAgentCircuitCardDto> cards = FinOpsCommandController.getAgentCircuitCards();
            Assert.areEqual(2, cards.size(), 'Admin must see two circuit cards.');

            FinOpsCircuitActionDto killRes = FinOpsCommandController.triggerEmergencyKillSwitch(
                'Agentforce_Service_Agent',
                String.valueOf(FinOpsTestDataFactory.fakeBotVersionId(88)),
                'Emergency stop from LWC'
            );
            Assert.isTrue(killRes.success, 'Admin emergency kill-switch request must succeed.');
            Assert.areEqual('REQUESTED', killRes.status, 'Emergency kill-switch must report REQUESTED pending async BotVersion confirmation.');
            Assert.areEqual('PENDING_BOTVERSION_CONFIRMATION', killRes.confirmationState, 'Confirmation state must note pending BotVersion confirmation.');

            FinOpsCircuitActionDto resetRes = FinOpsCommandController.resetCircuitBreaker(
                'Agentforce_Service_Agent',
                'Validated fix'
            );
            Assert.isTrue(resetRes.success, 'Admin circuit-breaker reset must succeed.');
            Assert.areEqual('LOCAL_RESET_COMPLETED', resetRes.status, 'Reset must honestly report LOCAL_RESET_COMPLETED.');

            assertAdminChargebackAndReconciliationEndpoints(seededDiscrepancyId);
        }
    }

    private static void assertAdminChargebackAndReconciliationEndpoints(Id seededDiscrepancyId) {
        FinOpsChargebackMatrixDto matrix = FinOpsCommandController.getChargebackMatrix('2026-03');
        Assert.areEqual(1, matrix.rows.size(), 'Chargeback matrix must return the seeded snapshot row.');
        Assert.areEqual(1000.00, matrix.measuredActionsCostUsd, 'Measured action subset cost must equal USD 1000.00.');
        Assert.areEqual(1, matrix.measuredActionRowCount, 'Exactly 1 row has measured actions.');
        Assert.areEqual(0, matrix.unmeasuredActionRowCount, '0 rows lack measured actions.');
        Assert.areEqual('2026-04-01T00:00:00Z', matrix.billingPeriodEnd, 'Chargeback matrix must expose exclusive UTC BillingPeriodEnd.');
        Assert.areEqual('ILLUSTRATIVE_ESTIMATE', matrix.comparisonBasis, 'Contract optimizer must be tagged ILLUSTRATIVE_ESTIMATE.');

        // MW-18 REV-0012: Mixed period with 1 measured row (USD 250 / 10k actions) + 1 null-action row (USD 250 / null)
        insert new List<FinOps_Chargeback_Snapshot__c>{
            new FinOps_Chargeback_Snapshot__c(
                Snapshot_Period__c = '2026-09',
                Department_Cost_Center__c = 'CC-2100-SERVICE',
                Business_Unit__c = 'Customer Operations',
                Bot_Api_Name__c = 'Agentforce_Service_Agent',
                Total_Actions__c = 10000,
                Total_Flex_Credits__c = 50000,
                Allocated_Cost_USD__c = 250.00,
                Budget_USD__c = 500.00,
                Variance_USD__c = -250.00,
                Recommended_Contract_Model__c = 'FLEX_CREDITS_PAYGO',
                Focus_Export_Key__c = '2026-09|CC-2100-SERVICE|Agentforce_Service_Agent',
                Generated_At__c = Datetime.now()
            ),
            new FinOps_Chargeback_Snapshot__c(
                Snapshot_Period__c = '2026-09',
                Department_Cost_Center__c = 'UNATTRIBUTED',
                Business_Unit__c = 'Unattributed (Pending Allocation)',
                Bot_Api_Name__c = 'Agentforce_Legacy_Agent',
                Total_Actions__c = null,
                Total_Flex_Credits__c = 50000,
                Allocated_Cost_USD__c = 250.00,
                Budget_USD__c = 500.00,
                Variance_USD__c = -250.00,
                Recommended_Contract_Model__c = 'FLEX_CREDITS_PAYGO',
                Focus_Export_Key__c = '2026-09|UNATTRIBUTED|Agentforce_Legacy_Agent',
                Generated_At__c = Datetime.now()
            )
        };
        FinOpsChargebackMatrixDto mixedMatrix = FinOpsCommandController.getChargebackMatrix('2026-09');
        Assert.areEqual(500.00, mixedMatrix.totalAllocatedCostUsd, 'Mixed matrix total cost must remain USD 500.00.');
        Assert.areEqual(10000, mixedMatrix.totalActions, 'Mixed matrix measured actions must equal 10,000.');
        Assert.areEqual(250.00, mixedMatrix.measuredActionsCostUsd, 'Measured action subset cost must strictly equal USD 250.00 (never USD 500.00).');
        Assert.areEqual(1, mixedMatrix.measuredActionRowCount, 'Mixed matrix must report 1 measured row.');
        Assert.areEqual(1, mixedMatrix.unmeasuredActionRowCount, 'Mixed matrix must report 1 unmeasured row.');

        // MW-18 REV-0013: End-to-end DLO aggregation preserving measured cost (USD 250) and 1/2 partial coverage
        // across BOTH same-bot grouping (1 merged snapshot) AND different-bot grouping (2 snapshots) without losing USD 500 allocated!
        DigitalWalletTelemetryService.TelemetryUsageRow dloMeasured = new DigitalWalletTelemetryService.TelemetryUsageRow();
        dloMeasured.resourceApiName = 'Agentforce_Service_Agent';
        dloMeasured.departmentCostCenter = 'CC-2100-SERVICE';
        dloMeasured.creditsConsumed = 50000;
        dloMeasured.actionCount = 10000;
        dloMeasured.billedUnitPriceUsd = 0.005;

        DigitalWalletTelemetryService.TelemetryUsageRow dloUnmeasuredSameBot = new DigitalWalletTelemetryService.TelemetryUsageRow();
        dloUnmeasuredSameBot.resourceApiName = 'Agentforce_Service_Agent';
        dloUnmeasuredSameBot.departmentCostCenter = 'CC-2100-SERVICE';
        dloUnmeasuredSameBot.creditsConsumed = 50000;
        dloUnmeasuredSameBot.actionCount = null;
        dloUnmeasuredSameBot.billedUnitPriceUsd = 0.005;

        CfoChargebackRollupHelper.RollupContext sameBotCtx = CfoChargebackRollupHelper.collectRollups(
            Date.newInstance(2026, 10, 1),
            new List<DigitalWalletTelemetryService.TelemetryUsageRow>{ dloMeasured, dloUnmeasuredSameBot }
        );
        List<FinOps_Chargeback_Snapshot__c> sameBotSnaps = CfoChargebackModelHelper.buildSnapshots(
            '2026-10',
            new CfoChargebackQueueable.ModelAssumptions(),
            sameBotCtx.rollups.values()
        );
        Assert.areEqual(1, sameBotSnaps.size(), 'Same month, cost center & bot must merge into 1 snapshot.');
        Assert.areEqual(500.00, sameBotSnaps[0].Allocated_Cost_USD__c, 'Merged snapshot must retain full USD 500.00 allocated.');
        Assert.areEqual(250.00, sameBotSnaps[0].Measured_Actions_Cost_USD__c, 'Merged snapshot must preserve exact USD 250.00 measured cost.');
        Assert.areEqual(1, sameBotSnaps[0].Measured_Action_Rows__c, 'Merged snapshot must record 1 measured underlying row.');
        Assert.areEqual(1, sameBotSnaps[0].Unmeasured_Action_Rows__c, 'Merged snapshot must record 1 unmeasured underlying row.');
        CfoChargebackModelHelper.upsertSnapshots(sameBotSnaps);
        FinOpsChargebackMatrixDto sameBotMatrix = FinOpsCommandController.getChargebackMatrix('2026-10');
        Assert.areEqual(500.00, sameBotMatrix.totalAllocatedCostUsd, 'Same-bot DTO must retain full USD 500.00 allocated.');
        Assert.areEqual(10000, sameBotMatrix.totalActions, 'Same-bot DTO must retain 10,000 measured actions.');
        Assert.areEqual(250.00, sameBotMatrix.measuredActionsCostUsd, 'Same-bot DTO must strictly preserve USD 250.00 measured subset.');
        Assert.areEqual(1, sameBotMatrix.measuredActionRowCount, 'Same-bot DTO must report 1 measured row.');
        Assert.areEqual(1, sameBotMatrix.unmeasuredActionRowCount, 'Same-bot DTO must report 1 unmeasured row.');

        DigitalWalletTelemetryService.TelemetryUsageRow dloUnmeasuredDiffBot = new DigitalWalletTelemetryService.TelemetryUsageRow();
        dloUnmeasuredDiffBot.resourceApiName = 'Agentforce_Billing_Agent';
        dloUnmeasuredDiffBot.departmentCostCenter = 'CC-2100-SERVICE';
        dloUnmeasuredDiffBot.creditsConsumed = 50000;
        dloUnmeasuredDiffBot.actionCount = null;
        dloUnmeasuredDiffBot.billedUnitPriceUsd = 0.005;

        CfoChargebackRollupHelper.RollupContext diffBotCtx = CfoChargebackRollupHelper.collectRollups(
            Date.newInstance(2026, 11, 1),
            new List<DigitalWalletTelemetryService.TelemetryUsageRow>{ dloMeasured, dloUnmeasuredDiffBot }
        );
        List<FinOps_Chargeback_Snapshot__c> diffBotSnaps = CfoChargebackModelHelper.buildSnapshots(
            '2026-11',
            new CfoChargebackQueueable.ModelAssumptions(),
            diffBotCtx.rollups.values()
        );
        Assert.areEqual(2, diffBotSnaps.size(), 'Different bots must produce 2 separate snapshots.');
        CfoChargebackModelHelper.upsertSnapshots(diffBotSnaps);
        FinOpsChargebackMatrixDto diffBotMatrix = FinOpsCommandController.getChargebackMatrix('2026-11');
        Assert.areEqual(500.00, diffBotMatrix.totalAllocatedCostUsd, 'Diff-bot DTO must retain full USD 500.00 allocated.');
        Assert.areEqual(250.00, diffBotMatrix.measuredActionsCostUsd, 'Diff-bot DTO must match same-bot USD 250.00 measured subset.');
        Assert.areEqual(1, diffBotMatrix.measuredActionRowCount, 'Diff-bot DTO must report 1 measured row.');
        Assert.areEqual(1, diffBotMatrix.unmeasuredActionRowCount, 'Diff-bot DTO must report 1 unmeasured row.');

        String csvOut = FinOpsCommandController.exportChargebackCsv('2026-03');
        Assert.isTrue(csvOut.contains('BillingPeriodEnd'), 'Exported CSV must include FOCUS 1.0 BillingPeriodEnd column.');

        FinOpsReconciliationResultDto reconciled = FinOpsCommandController.runInvoiceReconciliation(
            '2026-03',
            'OF-2026-01',
            100000,
            150000,
            0.005
        );
        Assert.areEqual(1, reconciled.findingCount, 'Production runInvoiceReconciliation must detect and persist invoice-level variance.');
        Assert.areEqual('NO_DATA', reconciled.telemetryStatus, 'Empty mock DLO must propagate explicit NO_DATA status.');
        Assert.isTrue(reconciled.telemetryComplete, 'Complete empty DLO scan must set telemetryComplete=true.');
        Assert.isTrue(reconciled.contractTotalsEvaluated, 'Supplied contract totals must mark contractTotalsEvaluated=true.');
        Assert.areEqual(250.00, reconciled.findings[0].disputedAmountUsd, '50,000 variance credits at 0.005 USD must equal 250.00 USD.');

        List<FinOpsInvoiceDiscrepancyDto> discDtos = FinOpsCommandController.getInvoiceDiscrepancies('2026-03');
        Assert.isTrue(discDtos.size() >= 2, 'Period-filtered discrepancy query must include seeded and reconciled records.');

        FinOpsDisputePacketDto pkt = FinOpsCommandController.generateDisputeEvidencePacket(
            new List<Id>{ seededDiscrepancyId },
            'OF-2026-01'
        );
        Assert.areEqual(3100.00, pkt.totalDisputedUsd, 'Generated evidence packet must total 3100.00 USD.');
        Assert.areEqual('v2.5.1', pkt.ruleVersion, 'Top-level FinOpsDisputePacketDto must include ruleVersion v2.5.1.');

        Test.startTest();
        Id jobId = FinOpsCommandController.runChargebackNow('2026-03');
        Test.stopTest();
        Assert.isNotNull(jobId, 'Admin manual chargeback enqueue must return a valid AsyncApexJob Id.');
    }

    @IsTest
    static void testCommandControllerEndpointsUnderLeastPrivilegeAuditor() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('ctl3', 'FinOps_Guard_Admin');
        User auditorUser = FinOpsTestDataFactory.createUserWithPermissionSet('ctl2', 'FinOps_Guard_Auditor');

        FinOpsTestDataFactory.MockSqlQueryGateway mockSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
        FinOpsCommandController.testTelemetryServiceOverride = new DigitalWalletTelemetryService(mockSql);
        AgentKillSwitchQueueable.testGatewayOverride = new FinOpsTestDataFactory.MockBotActivationGateway();

        System.runAs(adminUser) {
            seedCommandControllerTestData();
        }

        System.runAs(auditorUser) {
            FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>{
                'agentforce_service_agent' => buildServiceAgentPolicy()
            };

            List<FinOpsAgentCircuitCardDto> auditorCards = FinOpsCommandController.getAgentCircuitCards();
            Assert.areEqual(1, auditorCards.size(), 'Auditor must see active policy card in read-only mode.');
            Assert.isFalse(auditorCards[0].canManageKillSwitch, 'Auditor must not have kill-switch permission.');

            FinOpsChargebackMatrixDto auditorMatrix = FinOpsCommandController.getChargebackMatrix('2026-03');
            Assert.areEqual(0, auditorMatrix.rows.size(), 'Private OWD + with sharing must hide unshared snapshots from Auditor.');

            Boolean killBlocked = false;
            try {
                FinOpsCommandController.triggerEmergencyKillSwitch('Agentforce_Service_Agent', null, 'Not allowed');
            } catch (AuraHandledException ex) {
                killBlocked = true;
            }
            Assert.isTrue(killBlocked, 'Auditor must receive AuraHandledException on triggerEmergencyKillSwitch.');

            Boolean reconcileBlocked = false;
            try {
                FinOpsCommandController.runInvoiceReconciliation('2026-03', 'OF-1', 100, 200, 0.005);
            } catch (AuraHandledException ex) {
                reconcileBlocked = true;
            }
            Assert.isTrue(reconcileBlocked, 'Auditor must receive AuraHandledException on runInvoiceReconciliation.');

            Boolean chargebackBlocked = false;
            try {
                FinOpsCommandController.runChargebackNow('2026-03');
            } catch (AuraHandledException ex) {
                chargebackBlocked = true;
            }
            Assert.isTrue(chargebackBlocked, 'Auditor must receive AuraHandledException on runChargebackNow.');
        }
    }

    @IsTest
    static void testInvoiceAuditAbortsUsagePersistenceOnPage2ErrorAndTruncation() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('aud20', 'FinOps_Guard_Admin');
        String orgId = UserInfo.getOrganizationId();

        System.runAs(adminUser) {
            InvoiceDisputeAuditService.OrderFormContract contract = new InvoiceDisputeAuditService.OrderFormContract();
            contract.orderFormReference = 'OF-MW20-TEST';
            contract.contractedPeriodCredits = 100000;
            contract.billedPeriodCredits = 150000;

            // 1. Page-2 SQL failure must abort DLO usage-based findings while contract-total check remains separate
            FinOpsTestDataFactory.MockSqlQueryGateway errPage2Sql = new FinOpsTestDataFactory.MockSqlQueryGateway();
            errPage2Sql.pagedMockRows = new List<List<Map<String, Object>>>{
                new List<Map<String, Object>>{
                    new Map<String, Object>{
                        'eventtime__c' => '2026-05-01T10:00:00Z',
                        'resourceidorapiname__c' => 'Data360_CXI_Enrichment_Agent',
                        'unitsconsumed__c' => 50000,
                        'unittype__c' => 'FLEX_CREDITS',
                        'orgid__c' => orgId,
                        'environmenttype__c' => 'SANDBOX'
                    }
                },
                new List<Map<String, Object>>()
            };
            errPage2Sql.throwOnPageIndex = 1;
            errPage2Sql.sqlErrorMessage = 'Transient page-2 SQL timeout';

            InvoiceDisputeAuditService.testPageSizeOverride = 1;
            InvoiceDisputeAuditService.testMaxPagesOverride = 2;
            InvoiceDisputeAuditService.testMaxContinuationBatchesOverride = 1;

            InvoiceDisputeAuditService errSvc =
                new InvoiceDisputeAuditService(new DigitalWalletTelemetryService(errPage2Sql));
            List<FinOps_Invoice_Discrepancy__c> errFindings =
                errSvc.auditPeriodAgainstOrderForm('2026-05', contract, false);
            Assert.areEqual('ERROR', errSvc.lastTelemetryStatus, 'Page-2 failure must record ERROR status.');
            Assert.isFalse(errSvc.lastTelemetryComplete, 'Page-2 failure must mark lastTelemetryComplete=false.');
            Assert.areEqual(1, errFindings.size(), 'Only independent contract-totals variance may return; 0 usage-based findings.');
            Assert.areEqual('RATE_CARD_MISMATCH', errFindings[0].Discrepancy_Type__c, 'Independent totals check stays isolated.');

            // 2. Truncated month (>maxPages with hasMore=true) must NOT persist usage-based discrepancies
            FinOpsTestDataFactory.MockSqlQueryGateway truncSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
            truncSql.pagedMockRows = new List<List<Map<String, Object>>>{
                new List<Map<String, Object>>{
                    new Map<String, Object>{
                        'eventtime__c' => '2026-05-02T10:00:00Z',
                        'resourceidorapiname__c' => 'Sandbox_Bot',
                        'unitsconsumed__c' => 80000,
                        'unittype__c' => 'FLEX_CREDITS',
                        'orgid__c' => orgId,
                        'environmenttype__c' => 'SANDBOX'
                    }
                },
                new List<Map<String, Object>>{
                    new Map<String, Object>{
                        'eventtime__c' => '2026-05-03T10:00:00Z',
                        'resourceidorapiname__c' => 'Sandbox_Bot',
                        'unitsconsumed__c' => 80000,
                        'unittype__c' => 'FLEX_CREDITS',
                        'orgid__c' => orgId,
                        'environmenttype__c' => 'SANDBOX'
                    }
                }
            };
            InvoiceDisputeAuditService.testMaxPagesOverride = 1;
            InvoiceDisputeAuditService.testMaxContinuationBatchesOverride = 1;

            InvoiceDisputeAuditService truncSvc =
                new InvoiceDisputeAuditService(new DigitalWalletTelemetryService(truncSql));
            InvoiceDisputeAuditService.OrderFormContract noTotalsContract =
                new InvoiceDisputeAuditService.OrderFormContract();
            List<FinOps_Invoice_Discrepancy__c> truncFindings =
                truncSvc.auditPeriodAgainstOrderForm('2026-05', noTotalsContract, false);
            Assert.areEqual('PARTIAL_TRUNCATED', truncSvc.lastTelemetryStatus, 'Truncated read must report PARTIAL_TRUNCATED.');
            Assert.isFalse(truncSvc.lastTelemetryComplete, 'Truncated read must mark lastTelemetryComplete=false.');
            Assert.areEqual(0, truncFindings.size(), 'Truncated DLO month must persist 0 usage-based discrepancies.');
            Assert.isNotNull(
                truncSvc.auditContractTotalsOnly('2026-05', contract),
                'Independent auditContractTotalsOnly must remain executable without DLO rows.'
            );

            // 3. MW-20 REV-0003: FinOpsCommandController.runInvoiceReconciliation MUST propagate
            //    telemetryStatus & telemetryComplete to LWC for BOTH page-2 ERROR and PARTIAL_TRUNCATED!
            FinOpsTestDataFactory.MockSqlQueryGateway ctrlErrSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
            ctrlErrSql.pagedMockRows = errPage2Sql.pagedMockRows;
            ctrlErrSql.throwOnPageIndex = 1;
            ctrlErrSql.sqlErrorMessage = 'Page-2 timeout on DLO';
            InvoiceDisputeAuditService.testMaxPagesOverride = 2;
            FinOpsCommandController.testTelemetryServiceOverride = new DigitalWalletTelemetryService(ctrlErrSql);

            FinOpsReconciliationResultDto errDto = FinOpsCommandController.runInvoiceReconciliation(
                '2026-05',
                'OF-MW20-ERR',
                100000,
                150000,
                0.005
            );
            Assert.areEqual('ERROR', errDto.telemetryStatus, 'Controller DTO must propagate ERROR on page-2 failure.');
            Assert.isFalse(errDto.telemetryComplete, 'Controller DTO must set telemetryComplete=false on page-2 failure.');
            Assert.isFalse(errDto.usageReconciliationExecuted, 'Usage reconciliation must be marked false on error.');
            Assert.isTrue(errDto.contractTotalsEvaluated, 'Separate contract totals check must remain evaluated.');
            Assert.areEqual(1, errDto.findingCount, 'Only the separate contract-totals finding may return on page-2 error.');

            FinOpsTestDataFactory.MockSqlQueryGateway ctrlTruncSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
            ctrlTruncSql.pagedMockRows = truncSql.pagedMockRows;
            InvoiceDisputeAuditService.testMaxPagesOverride = 1;
            FinOpsCommandController.testTelemetryServiceOverride = new DigitalWalletTelemetryService(ctrlTruncSql);

            FinOpsReconciliationResultDto truncDto = FinOpsCommandController.runInvoiceReconciliation(
                '2026-05',
                'OF-MW20-PARTIAL',
                null,
                null,
                0.005
            );
            Assert.areEqual('PARTIAL_TRUNCATED', truncDto.telemetryStatus, 'Controller DTO must propagate PARTIAL_TRUNCATED.');
            Assert.isFalse(truncDto.telemetryComplete, 'Controller DTO must set telemetryComplete=false on truncation.');
            Assert.isFalse(truncDto.usageReconciliationExecuted, 'Usage reconciliation must not claim execution on truncation.');
            Assert.areEqual(0, truncDto.findingCount, 'Truncated scan without contract totals must return 0 findings with incomplete flag.');

            InvoiceDisputeAuditService.testPageSizeOverride = null;
            InvoiceDisputeAuditService.testMaxPagesOverride = null;
            InvoiceDisputeAuditService.testMaxContinuationBatchesOverride = null;
            FinOpsCommandController.testTelemetryServiceOverride = null;
        }
    }
}

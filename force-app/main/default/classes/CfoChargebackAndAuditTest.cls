/**
 * @description End-to-end tests for CfoChargebackQueueable (including Contract Optimizer &
 *              OWASP-safe FOCUS CSV), InvoiceDisputeAuditService (all 4 forensic billing checks,
 *              SHA-256 hash & Dispute Packet), and FinOpsCommandController (all 9 @AuraEnabled
 *              LWC endpoints under BOTH FinOps_Guard_Admin and least-privilege FinOps_Guard_Auditor).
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
            Discrepancy_Type__c = 'CXI_DOUBLE_BILLING',
            Severity__c = 'CRITICAL',
            Status__c = 'DETECTED',
            Resource_Api_Name__c = 'Agentforce_Service_Agent',
            Department_Cost_Center__c = 'CC-2100-SERVICE',
            Contracted_Credits__c = 200000,
            Billed_Credits__c = 820000,
            Variance_Credits__c = 620000,
            Disputed_Amount_USD__c = 3100.00,
            Order_Form_Reference__c = 'OF-2026-01',
            Evidence_Summary__c = 'CXI overlap',
            Detected_At__c = Datetime.now()
        );
        insert disc;
        return disc.Id;
    }

    @IsTest
    static void testChargebackQueueableContractOptimizerAndCsvInjectionProtection() {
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

            // Verify FOCUS CSV formula-injection neutralization (=CMD prefixed with apostrophe)
            String csv = CfoChargebackQueueable.generateFocusCsv(snapshots);
            Assert.isTrue(csv.contains('BillingPeriodStart,ChargeCategory'), 'FOCUS header required.');
            Assert.isTrue(csv.contains('"\'=CMD|SALES_INJECTION"'), 'Leading = must be neutralized against CSV formula injection.');

            // Verify all 4 Contract Optimizer regimes
            CfoChargebackQueueable.ContractComparison lowVol =
                CfoChargebackQueueable.evaluateContractModels(1000000, 50); // 5k USD Flex vs 75k Profile
            Assert.areEqual('FLEX_CREDITS_PAYGO', lowVol.recommendedModel, 'Low annual volume must recommend FLEX_CREDITS_PAYGO.');

            CfoChargebackQueueable.ContractComparison commitTier =
                CfoChargebackQueueable.evaluateContractModels(12000000, 100); // 60k PayGo -> 54k Commit vs 150k Profile
            Assert.areEqual('FLEX_COMMIT_PACK', commitTier.recommendedModel, '12M credits with 100 seats must recommend FLEX_COMMIT_PACK.');
            Assert.areEqual(6000.00, commitTier.estimatedAnnualSavingsUsd, '10% commit discount on 60k USD PayGo must save 6000.00 USD.');

            CfoChargebackQueueable.ContractComparison profileTier =
                CfoChargebackQueueable.evaluateContractModels(15000000, 20); // 75k PayGo vs 30k Profile
            Assert.areEqual('PROFILE_PRICING_UE', profileTier.recommendedModel, 'High credits per seat must recommend PROFILE_PRICING_UE.');

            CfoChargebackQueueable.ContractComparison aelaTier =
                CfoChargebackQueueable.evaluateContractModels(80000000, 500); // 400k PayGo vs 750k Profile vs 250k AELA
            Assert.areEqual('AELA_ENTERPRISE', aelaTier.recommendedModel, 'Enterprise volume exceeding AELA floor must recommend AELA_ENTERPRISE.');
        }
    }

    @IsTest
    static void testChargebackDay1AuditLogFallbackWhenDloEmpty() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('cfo2', 'FinOps_Guard_Admin');
        FinOpsTestDataFactory.MockSqlQueryGateway emptySql = new FinOpsTestDataFactory.MockSqlQueryGateway();
        emptySql.mockRows = new List<Map<String, Object>>();

        System.runAs(adminUser) {
            insert new FinOps_Audit_Log__c(
                Bot_Api_Name__c = 'Data360_CXI_Enrichment_Agent',
                Event_Type__c = 'GUARDRAIL_ALLOW',
                Severity__c = 'INFO',
                Credits_Observed__c = 40000,
                Estimated_Cost_USD__c = 200.00,
                Department_Cost_Center__c = 'CC-4100-REVOPS',
                Execution_Layer__c = 'LAYER_1_INLINE_CACHE',
                Occurred_At__c = Datetime.newInstanceGmt(2026, 4, 10, 12, 0, 0)
            );

            Test.startTest();
            System.enqueueJob(new CfoChargebackQueueable('2026-04', 25, new DigitalWalletTelemetryService(emptySql)));
            Test.stopTest();

            List<FinOps_Chargeback_Snapshot__c> snaps = [
                SELECT Allocated_Cost_USD__c, Business_Unit__c
                FROM FinOps_Chargeback_Snapshot__c
                WHERE Snapshot_Period__c = '2026-04'
                WITH USER_MODE
            ];
            Assert.areEqual(1, snaps.size(), 'Day-1 Audit Log fallback must produce snapshot when DLO is empty.');
            Assert.areEqual(200.00, snaps[0].Allocated_Cost_USD__c, 'Fallback snapshot must allocate 200.00 USD from audit log rollup.');
        }
    }

    @IsTest
    static void testInvoiceDisputeAuditServiceDetectsAllFourBillingAnomalies() {
        User adminUser = FinOpsTestDataFactory.createUserWithPermissionSet('inv1', 'FinOps_Guard_Admin');
        FinOpsTestDataFactory.MockSqlQueryGateway mockSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
        mockSql.mockRows = new List<Map<String, Object>>{
            // 1. Billing rate regression: billed 0.0075 USD vs 0.005 USD Order Form
            new Map<String, Object>{
                'EventDate__c' => '2026-03-11',
                'ResourceApiName__c' => 'Data360_CXI_Enrichment_Agent',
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
            // 2. Sandbox billed at 20 credits/action instead of contractual 16 credits/action
            new Map<String, Object>{
                'EventDate__c' => '2026-03-12',
                'ResourceApiName__c' => 'Agentforce_Service_Agent',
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
            // 3. Simple action 10x Flow/Trigger overcharge (20 credits instead of 2)
            new Map<String, Object>{
                'EventDate__c' => '2026-03-13',
                'ResourceApiName__c' => 'Agentforce_SDR_Outbound',
                'ActionType__c' => 'SIMPLE_TOPIC_FLOW',
                'CostCenter__c' => 'CC-1100-SALES',
                'UsageCategory__c' => 'AGENTFORCE_FLEX',
                'EnvironmentType__c' => 'PRODUCTION',
                'CorrelationKey__c' => 'CORR-10X-1',
                'TotalActions' => 5000,
                'TotalCredits' => 100000,
                'UnitPriceUsd' => 0.005,
                'TriggeredFlow' => true
            },
            // 4a + 4b. CXI / Data 360 Double Billing on identical CorrelationKey
            new Map<String, Object>{
                'EventDate__c' => '2026-03-14',
                'ResourceApiName__c' => 'Agentforce_Service_Agent',
                'ActionType__c' => 'STANDARD_ACTION',
                'CostCenter__c' => 'CC-2100-SERVICE',
                'UsageCategory__c' => 'AGENTFORCE_FLEX',
                'EnvironmentType__c' => 'PRODUCTION',
                'CorrelationKey__c' => 'CORR-DBL-62M',
                'TotalActions' => 10000,
                'TotalCredits' => 200000,
                'UnitPriceUsd' => 0.005,
                'TriggeredFlow' => false
            },
            new Map<String, Object>{
                'EventDate__c' => '2026-03-14',
                'ResourceApiName__c' => 'Data360_CXI_Enrichment_Agent',
                'ActionType__c' => 'DATA360_CXI_QUERY',
                'CostCenter__c' => 'CC-2100-SERVICE',
                'UsageCategory__c' => 'CXI_DATA360',
                'EnvironmentType__c' => 'PRODUCTION',
                'CorrelationKey__c' => 'CORR-DBL-62M',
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

            List<FinOps_Invoice_Discrepancy__c> persisted =
                auditSvc.auditPeriodAgainstOrderForm('2026-03', contract, true);

            Assert.areEqual(4, persisted.size(), 'All 4 distinct billing discrepancy classes must be detected and persisted.');

            Set<String> detectedTypes = new Set<String>();
            List<Id> discIds = new List<Id>();
            for (FinOps_Invoice_Discrepancy__c d : persisted) {
                detectedTypes.add(d.Discrepancy_Type__c);
                discIds.add(d.Id);
                Assert.areEqual(64, d.Evidence_Hash__c.length(), 'SHA-256 hex digest must be 64 characters.');
            }
            Assert.isTrue(detectedTypes.contains('DATA360_REGRESSION'), 'Rate regression discrepancy must be detected.');
            Assert.isTrue(detectedTypes.contains('SANDBOX_BILLED_AS_PROD'), 'Sandbox-billed-as-production discrepancy must be detected.');
            Assert.isTrue(detectedTypes.contains('TRIGGER_10X_OVERCHARGE'), '10x trigger cascade overcharge discrepancy must be detected.');
            Assert.isTrue(detectedTypes.contains('CXI_DOUBLE_BILLING'), 'CXI double-billing discrepancy must be detected.');

            // Build Forensic Dispute Evidence Packet
            InvoiceDisputeAuditService.DisputeEvidencePacket packet =
                auditSvc.generateDisputeEvidencePacket(discIds, 'OF-2026-ENTERPRISE-01');
            Assert.areEqual(4, packet.discrepancyCount, 'Evidence packet must include all 4 discrepancies.');
            Assert.isTrue(packet.totalDisputedUsd > 0, 'Evidence packet total disputed USD must be positive.');
            Assert.isTrue(packet.markdownReport.contains('OF-2026-ENTERPRISE-01'), 'Markdown report must reference the Order Form identifier.');
            Assert.isTrue(packet.jsonPayload.contains(packet.packetId), 'JSON payload must include the generated packetId.');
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
                'agentforce_service_agent' => buildServiceAgentPolicy()
            };
            Id seededDiscrepancyId = seedCommandControllerTestData();

            FinOpsCommandController.CommandCenterSummary sum24 = FinOpsCommandController.getCommandCenterSummary('24H');
            Assert.areEqual('24H', sum24.timeframe, 'Command center summary must echo requested 24H timeframe.');
            Assert.areEqual(1, sum24.activePoliciesCount, 'Exactly one seeded active policy must be counted.');
            Assert.areEqual(5000000, sum24.walletEntitledCredits, 'Entitled wallet credits must reflect mock snapshot.');
            Assert.isNotNull(FinOpsCommandController.getCommandCenterSummary('7D'), '7D summary endpoint must return a non-null DTO.');
            Assert.isNotNull(FinOpsCommandController.getCommandCenterSummary('30D'), '30D summary endpoint must return a non-null DTO.');

            List<FinOpsCommandController.AgentCircuitCard> cards = FinOpsCommandController.getAgentCircuitCards();
            Assert.areEqual(1, cards.size(), 'Admin must see one circuit card for the seeded policy.');
            Assert.isTrue(cards[0].canManageKillSwitch, 'Admin user must have kill-switch toggle enabled.');

            FinOpsCommandController.CircuitActionResult killRes = FinOpsCommandController.triggerEmergencyKillSwitch(
                'Agentforce_Service_Agent',
                String.valueOf(FinOpsTestDataFactory.fakeBotVersionId(88)),
                'Emergency stop from LWC'
            );
            Assert.isTrue(killRes.success, 'Admin emergency kill-switch invocation must succeed.');

            FinOpsCommandController.CircuitActionResult resetRes = FinOpsCommandController.resetCircuitBreaker(
                'Agentforce_Service_Agent',
                'Validated fix'
            );
            Assert.isTrue(resetRes.success, 'Admin circuit-breaker reset must succeed.');

            assertAdminChargebackAndDisputeEndpoints(seededDiscrepancyId);
        }
    }

    private static void assertAdminChargebackAndDisputeEndpoints(Id seededDiscrepancyId) {
        FinOpsCommandController.ChargebackMatrixSummary matrix = FinOpsCommandController.getChargebackMatrix('2026-03');
        Assert.areEqual(1, matrix.rows.size(), 'Chargeback matrix must return the seeded snapshot row.');
        Assert.areEqual(1000.00, matrix.totalAllocatedCostUsd, 'Chargeback matrix total allocated USD must match seeded row.');

        String csvOut = FinOpsCommandController.exportChargebackCsv('2026-03');
        Assert.isTrue(csvOut.contains('CC-2100-SERVICE'), 'Exported chargeback CSV must include the seeded cost center.');

        List<FinOpsCommandController.InvoiceDiscrepancyDto> discDtos =
            FinOpsCommandController.getInvoiceDiscrepancies('2026-03');
        Assert.areEqual(1, discDtos.size(), 'Period-filtered discrepancy query must return one record.');
        Assert.areEqual(3100.00, discDtos[0].disputedAmountUsd, 'Discrepancy DTO must preserve disputed USD amount.');
        Assert.areEqual(1, FinOpsCommandController.getInvoiceDiscrepancies(null).size(), 'Unfiltered discrepancy query must return accessible records.');

        FinOpsCommandController.DisputePacketResult pkt = FinOpsCommandController.generateDisputeEvidencePacket(
            new List<Id>{ seededDiscrepancyId },
            'OF-2026-01'
        );
        Assert.areEqual(3100.00, pkt.totalDisputedUsd, 'Generated dispute packet must total 3100.00 USD.');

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

        // Least-privilege Auditor: reads allowed cleanly (respecting Private sharingModel), admin mutations DENIED
        System.runAs(auditorUser) {
            FinOpsGuardrailService.testPoliciesByBot = new Map<String, FinOps_Budget_Policy__mdt>{
                'agentforce_service_agent' => buildServiceAgentPolicy()
            };

            List<FinOpsCommandController.AgentCircuitCard> auditorCards = FinOpsCommandController.getAgentCircuitCards();
            Assert.areEqual(1, auditorCards.size(), 'Auditor must see the active policy circuit card in read-only mode.');
            Assert.isFalse(auditorCards[0].canManageKillSwitch, 'Auditor must not have kill-switch toggle enabled.');

            // Verify Private OWD hides Admin-owned records from unshared Auditor cleanly without throwing
            FinOpsCommandController.ChargebackMatrixSummary auditorMatrix =
                FinOpsCommandController.getChargebackMatrix('2026-03');
            Assert.areEqual(0, auditorMatrix.rows.size(), 'Private OWD + with sharing must hide unshared snapshots from Auditor.');

            Boolean killBlocked = false;
            try {
                FinOpsCommandController.triggerEmergencyKillSwitch('Agentforce_Service_Agent', null, 'Not allowed');
            } catch (AuraHandledException ex) {
                killBlocked = true;
            }
            Assert.isTrue(killBlocked, 'Auditor must receive AuraHandledException on triggerEmergencyKillSwitch.');

            Boolean resetBlocked = false;
            try {
                FinOpsCommandController.resetCircuitBreaker('Agentforce_Service_Agent', 'Not allowed');
            } catch (AuraHandledException ex) {
                resetBlocked = true;
            }
            Assert.isTrue(resetBlocked, 'Auditor must receive AuraHandledException on resetCircuitBreaker.');

            Boolean chargebackBlocked = false;
            try {
                FinOpsCommandController.runChargebackNow('2026-03');
            } catch (AuraHandledException ex) {
                chargebackBlocked = true;
            }
            Assert.isTrue(chargebackBlocked, 'Auditor must receive AuraHandledException on runChargebackNow.');
        }
    }
}

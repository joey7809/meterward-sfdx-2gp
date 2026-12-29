/**
 * @description Unit tests for Layer 3 DigitalWalletTelemetryService and DefaultSqlQueryGateway.
 *              Validates ANSI SQL allowlist security against SQL injection, DLO row parsing,
 *              computeConsumption Digital Wallet card parsing, burn-rate anomaly detection,
 *              and least-privilege System.runAs read-only access.
 */
@IsTest
private class DigitalWalletTelemetryServiceTest {

    @IsTest
    static void testDloTelemetryQueryWalletCardsAndAnomalyDetection() {
        User auditorUser = FinOpsTestDataFactory.createUserWithPermissionSet('aud3', 'FinOps_Guard_Auditor');
        FinOpsTestDataFactory.MockSqlQueryGateway mockSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
        mockSql.mockRows = new List<Map<String, Object>>{
            new Map<String, Object>{
                'EventDate__c' => '2026-03-14',
                'ResourceApiName__c' => 'Agentforce_Service_Agent',
                'ActionType__c' => 'SIMPLE_TOPIC_FLOW',
                'CostCenter__c' => 'CC-2100-SERVICE',
                'UsageCategory__c' => 'AGENTFORCE_FLEX',
                'EnvironmentType__c' => 'PRODUCTION',
                'CorrelationKey__c' => 'CORR-9001',
                'TotalActions' => 1500,
                'TotalCredits' => 30000,
                'UnitPriceUsd' => 0.005,
                'TriggeredFlow' => true
            },
            new Map<String, Object>{
                'EventDate__c' => '2026-03-13',
                'ResourceApiName__c' => 'Agentforce_SDR_Outbound',
                'ActionType__c' => 'STANDARD_ACTION',
                'CostCenter__c' => 'CC-1100-SALES',
                'UsageCategory__c' => 'AGENTFORCE_FLEX',
                'EnvironmentType__c' => 'PRODUCTION',
                'CorrelationKey__c' => 'CORR-9002',
                'TotalActions' => 100,
                'TotalCredits' => 2000,
                'UnitPriceUsd' => 0.005,
                'TriggeredFlow' => false
            }
        };

        System.runAs(auditorUser) {
            DigitalWalletTelemetryService svc = new DigitalWalletTelemetryService(mockSql);
            Assert.isTrue(svc.isDloAvailable(), 'Mock SQL gateway must report DLO accessibility as true.');

            // Reverse dates intentionally to verify automatic start/end normalization
            List<DigitalWalletTelemetryService.TelemetryUsageRow> rows =
                svc.getUsageTelemetryFromDlo(Date.newInstance(2026, 3, 31), Date.newInstance(2026, 3, 1), 'Agentforce_Service_Agent');

            Assert.areEqual(2, rows.size(), 'Both mocked DLO telemetry rows must be returned and mapped.');
            Assert.areEqual(1, mockSql.capturedSqlQueries.size(), 'Exactly one Data Cloud SQL query must be issued.');
            Assert.isTrue(
                mockSql.capturedSqlQueries[0].contains('FROM TenantEnrichedUsageEvent__dll'),
                'Generated SQL must target TenantEnrichedUsageEvent__dll.'
            );
            Assert.isTrue(
                mockSql.capturedSqlQueries[0].contains('ResourceApiName__c = \'Agentforce_Service_Agent\''),
                'Generated SQL must include the validated ResourceApiName__c filter.'
            );

            // Verify anomaly detection catches BOTH 6x spike (30k vs 5k baseline) AND 10x trigger cascade
            List<DigitalWalletTelemetryService.BurnRateAnomaly> anomalies =
                svc.detectBurnRateAnomalies(rows, 5000);
            Assert.areEqual(2, anomalies.size(), 'Must detect RUNAWAY_BURN_SPIKE and TRIGGER_10X_CASCADE.');

            // Verify Digital Wallet computeConsumption card snapshot
            DigitalWalletTelemetryService.DigitalWalletCardSnapshot wallet =
                svc.getDigitalWalletCards('FLEX_CREDITS');
            Assert.isTrue(wallet.available, 'Digital Wallet snapshot must reflect available status.');
            Assert.areEqual(5000000, wallet.entitledCredits, 'Entitled Flex Credits must match mock wallet entitlement.');
            Assert.areEqual(1250000, wallet.consumedCredits, 'Consumed Flex Credits must match mock wallet consumption.');
            Assert.areEqual(3750000, wallet.remainingCredits, 'Remaining Flex Credits must equal entitled minus consumed.');
            Assert.areEqual(25.00, wallet.burnPercentage, 'Burn percentage must calculate 1.25M / 5M = 25.00%.');
        }
    }

    @IsTest
    static void testSqlInjectionRejectionAndDefaultGatewaySafety() {
        User auditorUser = FinOpsTestDataFactory.createUserWithPermissionSet('aud4', 'FinOps_Guard_Auditor');
        System.runAs(auditorUser) {
            DefaultSqlQueryGateway prodGateway = new DefaultSqlQueryGateway();
            DigitalWalletTelemetryService svc = new DigitalWalletTelemetryService(prodGateway);

            // 1. Malicious bot filter rejected before query construction
            Boolean filterBlocked = false;
            try {
                svc.getUsageTelemetryFromDlo(Date.today().addDays(-7), Date.today(), 'Bot\' OR 1=1; --');
            } catch (DefaultSqlQueryGateway.SqlSecurityException ex) {
                filterBlocked = true;
            }
            Assert.isTrue(filterBlocked, 'SQL injection in botApiNameFilter must be blocked.');

            // 2. Direct SQL allowlist checks (non-SELECT, wrong table, semicolon, UNION)
            List<String> maliciousQueries = new List<String>{
                '',
                'DELETE FROM TenantEnrichedUsageEvent__dll',
                'SELECT * FROM Account',
                'SELECT Id FROM TenantEnrichedUsageEvent__dll; DROP TABLE Account',
                'SELECT Id FROM TenantEnrichedUsageEvent__dll UNION SELECT Id FROM User'
            };
            for (String badSql : maliciousQueries) {
                Boolean rejected = false;
                try {
                    DefaultSqlQueryGateway.validateReadOnlyTelemetrySql(badSql);
                } catch (DefaultSqlQueryGateway.SqlSecurityException ex) {
                    rejected = true;
                }
                Assert.isTrue(rejected, 'Unsafe SQL must be rejected: ' + badSql);
            }

            // 3. Valid SQL executes gracefully when Data 360 is not provisioned in scratch/test org
            List<Map<String, Object>> fallbackRows = prodGateway.executeDataCloudSql(
                'SELECT EventDate__c FROM TenantEnrichedUsageEvent__dll LIMIT 1',
                new Map<String, Object>{ 'dataSpace' => 'default' }
            );
            Assert.isNotNull(fallbackRows, 'Fallback rows list must not be null.');

            // 4. computeConsumption returns graceful unavailable map when Digital Wallet is absent in test org
            Map<String, Object> walletRes = prodGateway.invokeComputeConsumption(
                new Map<String, Object>{ 'consumptionCardType' => 'FLEX_CREDITS' }
            );
            Assert.isNotNull(walletRes, 'Wallet response map must not be null.');
            Assert.isTrue(walletRes.containsKey('available'), 'Wallet response must contain availability key.');

            // 5. JSON row extraction helper coverage
            String sampleJson = '[{"EventDate__c":"2026-03-10","TotalCredits":200}]';
            List<Map<String, Object>> parsed = DefaultSqlQueryGateway.extractRowsFromOutput(
                new Map<String, Object>{ 'resultJson' => sampleJson }
            );
            Assert.areEqual(1, parsed.size(), 'JSON row parser should extract 1 row.');
            Assert.areEqual('2026-03-10', String.valueOf(parsed[0].get('EventDate__c')), 'Extracted date must match.');
        }
    }
}

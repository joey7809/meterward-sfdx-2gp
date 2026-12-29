/**
 * @description Unit tests for Layer 3 DigitalWalletTelemetryService, DigitalWalletTelemetryHelper,
 *              DigitalWalletCardParser, and DefaultSqlQueryGateway.
 *              Covers MW-07 (reference TenantEnrichedUsageEvent__dll columns, pagination beyond
 *              2,000 rows, explicit TelemetryResult statuses never masking exceptions as 0 spend),
 *              MW-08 (official computeConsumption multi-card parser & UNVERIFIED_OR_MISSING_CARDS
 *              with null balances), and MW-10 (per org/env/bot/day row aggregation).
 */
@IsTest
private class DigitalWalletTelemetryServiceTest {

    @IsTest
    static void testReferenceDloSchemaPaginationAndAggregatedAnomalies() {
        User auditorUser = FinOpsTestDataFactory.createUserWithPermissionSet('aud3', 'FinOps_Guard_Auditor');
        FinOpsTestDataFactory.MockSqlQueryGateway mockSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
        String orgId = UserInfo.getOrganizationId();
        String todayStr = String.valueOf(Date.today());

        // 4 rows x 5,000 credits = 20,000 aggregated across 2 pages (pageSize = 2)
        mockSql.pagedMockRows = new List<List<Map<String, Object>>>{
            new List<Map<String, Object>>{
                buildRefRow(todayStr + 'T10:00:00Z', 'Split_Burn_Bot|' + orgId, 5000),
                buildRefRow(todayStr + 'T11:00:00Z', 'Split_Burn_Bot|' + orgId, 5000)
            },
            new List<Map<String, Object>>{
                buildRefRow(todayStr + 'T12:00:00Z', 'Split_Burn_Bot|' + orgId, 5000),
                buildRefRow(todayStr + 'T13:00:00Z', 'Split_Burn_Bot|' + orgId, 5000)
            },
            new List<Map<String, Object>>{
                buildRefRow(todayStr + 'T14:00:00Z', 'Quiet_Bot|' + orgId, 1000)
            }
        };

        System.runAs(auditorUser) {
            DigitalWalletTelemetryService svc = new DigitalWalletTelemetryService(mockSql);
            Assert.isTrue(svc.isDloAvailable(), 'Mock SQL gateway must report DLO accessibility as true.');

            DigitalWalletTelemetryService.TelemetryQueryOptions opts =
                new DigitalWalletTelemetryService.TelemetryQueryOptions();
            opts.startDate = Date.today().addDays(-1);
            opts.endDate = Date.today();
            opts.orgIdFilter = orgId;
            opts.pageSize = 2;
            opts.maxPages = 5;

            DigitalWalletTelemetryService.TelemetryResult res = svc.queryUsageTelemetry(opts);
            Assert.areEqual('OK', res.status, 'Successful multi-page telemetry fetch must return status OK.');
            Assert.areEqual(5, res.rows.size(), 'Pagination must fetch all 5 rows across 3 pages.');
            Assert.isFalse(res.hasMore, 'hasMore must be false once partial final page is returned.');
            Assert.areEqual(3, mockSql.capturedSqlQueries.size(), 'Three paged SQL queries must be issued.');

            String firstSql = mockSql.capturedSqlQueries[0];
            Assert.isTrue(firstSql.contains('eventtime__c'), 'Generated SQL must use reference eventtime__c column.');
            Assert.isTrue(firstSql.contains('resourceidorapiname__c'), 'Generated SQL must use reference resourceidorapiname__c column.');
            Assert.isTrue(firstSql.contains('unitsconsumed__c'), 'Generated SQL must use reference unitsconsumed__c column.');
            Assert.isTrue(firstSql.contains('orgid__c = \'' + orgId + '\''), 'Generated SQL must filter by orgid__c.');
            Assert.isFalse(firstSql.contains('BilledUnitPriceUsd__c'), 'Default SQL must never assume BilledUnitPriceUsd__c exists.');
            Assert.isFalse(firstSql.contains('CorrelationKey__c'), 'Default SQL must never assume CorrelationKey__c exists.');

            // Aggregated 4 x 5,000 = 20,000 vs 5,000 baseline (4.0x) IS detected!
            List<DigitalWalletTelemetryService.BurnRateAnomaly> anomalies =
                svc.detectBurnRateAnomalies(res.rows, 5000);
            Assert.areEqual(1, anomalies.size(), 'Aggregated 4 x 5,000 = 20,000 credits must be detected as 1 anomaly.');
            Assert.areEqual(20000, anomalies[0].observedCredits, 'Aggregated anomaly credits must total 20,000.');
        }
    }

    @IsTest
    static void testMultiCardComputeConsumptionAndUnverifiedMissingCards() {
        User auditorUser = FinOpsTestDataFactory.createUserWithPermissionSet('aud5', 'FinOps_Guard_Auditor');
        FinOpsTestDataFactory.MockSqlQueryGateway mockSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
        mockSql.mockWalletOutput = new Map<String, Object>{
            'available' => true,
            'cards' => new List<Object>{
                new Map<String, Object>{
                    'cardId' => 'C-FLEX-H1',
                    'cardType' => 'FLEX_CREDITS',
                    'unitType' => 'Flex Credits',
                    'periodStart' => '2026-01-01',
                    'periodEnd' => '2026-06-30',
                    'entitledUnits' => 2000000,
                    'consumedUnits' => 500000
                },
                new Map<String, Object>{
                    'cardId' => 'C-FLEX-H2',
                    'cardType' => 'FLEX_CREDITS',
                    'unitType' => 'Flex Credits',
                    'periodStart' => '2026-07-01',
                    'periodEnd' => '2026-12-31',
                    'entitledUnits' => 3000000,
                    'consumedUnits' => 750000
                },
                new Map<String, Object>{
                    'cardId' => 'C-D360',
                    'cardType' => 'DATA_360_CREDITS',
                    'unitType' => 'Data Services Credits',
                    'periodStart' => '2026-01-01',
                    'periodEnd' => '2026-12-31',
                    'entitledUnits' => 1000000,
                    'consumedUnits' => 400000
                }
            }
        };

        System.runAs(auditorUser) {
            DigitalWalletTelemetryService svc = new DigitalWalletTelemetryService(mockSql);

            // Multi-card FLEX_CREDITS aggregation across H1 + H2
            DigitalWalletTelemetryService.DigitalWalletCardSnapshot flexSnap = svc.getDigitalWalletCards('FLEX_CREDITS');
            Assert.isTrue(flexSnap.available, 'Valid cards array must mark snapshot available.');
            Assert.areEqual('OK', flexSnap.status, 'Valid cards array must return status OK.');
            Assert.areEqual(3, flexSnap.parsedCards.size(), 'All 3 returned cards must be captured in parsedCards.');
            Assert.areEqual(5000000, flexSnap.entitledCredits, 'Entitled FLEX_CREDITS across 2 periods must sum to 5,000,000.');
            Assert.areEqual(1250000, flexSnap.consumedCredits, 'Consumed FLEX_CREDITS across 2 periods must sum to 1,250,000.');
            Assert.areEqual(25.00, flexSnap.burnPercentage, 'Burn percentage must equal 25.00%.');

            // Absent / malformed cards must return UNVERIFIED_OR_MISSING_CARDS with NULL balances (NEVER fake 0!)
            mockSql.mockWalletOutput = new Map<String, Object>{ 'available' => true, 'cards' => 'NOT_VALID_JSON' };
            DigitalWalletTelemetryService.DigitalWalletCardSnapshot malformed = svc.getDigitalWalletCards('FLEX_CREDITS');
            Assert.isFalse(malformed.available, 'Malformed cards must mark available=false.');
            Assert.areEqual('UNVERIFIED_OR_MISSING_CARDS', malformed.status, 'Malformed cards must return UNVERIFIED_OR_MISSING_CARDS.');
            Assert.isNull(malformed.entitledCredits, 'Unverified snapshot must leave entitledCredits null, never fake 0.');
            Assert.isNull(malformed.consumedCredits, 'Unverified snapshot must leave consumedCredits null, never fake 0.');
            Assert.isNull(malformed.remainingCredits, 'Unverified snapshot must leave remainingCredits null, never fake 0.');
        }
    }

    @IsTest
    static void testExplicitErrorPermissionStaleStatusesAndSqlSecurity() {
        User auditorUser = FinOpsTestDataFactory.createUserWithPermissionSet('aud4', 'FinOps_Guard_Auditor');

        System.runAs(auditorUser) {
            // 1. Gateway exception must NEVER mask as OK / 0 spend
            FinOpsTestDataFactory.MockSqlQueryGateway errSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
            errSql.throwOnSql = true;
            errSql.sqlErrorMessage = 'Insufficient permission to access TenantEnrichedUsageEvent__dll';
            DigitalWalletTelemetryService errSvc = new DigitalWalletTelemetryService(errSql);

            DigitalWalletTelemetryService.TelemetryResult permRes =
                errSvc.queryUsageTelemetry(Date.today().addDays(-7), Date.today(), null);
            Assert.areEqual('INSUFFICIENT_PERMISSION', permRes.status, 'Permission error must return INSUFFICIENT_PERMISSION, never OK/0.');

            errSql.sqlErrorMessage = 'Transient Data Cloud SQL timeout';
            DigitalWalletTelemetryService.TelemetryResult genErr =
                errSvc.queryUsageTelemetry(Date.today().addDays(-7), Date.today(), null);
            Assert.areEqual('ERROR', genErr.status, 'Runtime exception must return ERROR, never OK/0.');

            // 2. STALE_DATA and NO_DATA classification
            FinOpsTestDataFactory.MockSqlQueryGateway staleSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
            DigitalWalletTelemetryService staleSvc = new DigitalWalletTelemetryService(staleSql);
            Assert.areEqual('NO_DATA', staleSvc.queryUsageTelemetry(Date.today().addDays(-1), Date.today(), null).status, 'Empty result must return NO_DATA.');

            staleSql.mockRows = new List<Map<String, Object>>{
                buildRefRow('2025-01-01T00:00:00Z', 'Old_Bot|' + UserInfo.getOrganizationId(), 100)
            };
            DigitalWalletTelemetryService.TelemetryQueryOptions staleOpts =
                new DigitalWalletTelemetryService.TelemetryQueryOptions();
            staleOpts.startDate = Date.newInstance(2025, 1, 1);
            staleOpts.endDate = Date.today();
            staleOpts.maxStalenessHours = 24;
            Assert.areEqual('STALE_DATA', staleSvc.queryUsageTelemetry(staleOpts).status, 'Old telemetry timestamp must return STALE_DATA.');

            // 3. SQL injection allowlist checks
            DefaultSqlQueryGateway prodGateway = new DefaultSqlQueryGateway();
            DigitalWalletTelemetryService prodSvc = new DigitalWalletTelemetryService(prodGateway);
            Boolean filterBlocked = false;
            try {
                prodSvc.getUsageTelemetryFromDlo(Date.today().addDays(-7), Date.today(), 'Bot\' OR 1=1; --');
            } catch (DefaultSqlQueryGateway.SqlSecurityException ex) {
                filterBlocked = true;
            }
            Assert.isTrue(filterBlocked, 'SQL injection in botApiNameFilter must be blocked.');

            // 4. Default gateway in scratch org reports ERROR/INSUFFICIENT_PERMISSION honestly instead of OK
            DigitalWalletTelemetryService.TelemetryResult prodRes =
                prodSvc.queryUsageTelemetry(Date.today().addDays(-1), Date.today(), null);
            Assert.isTrue(
                prodRes.status == 'ERROR' || prodRes.status == 'INSUFFICIENT_PERMISSION' || prodRes.status == 'NO_DATA',
                'Default gateway without Data 360 must report an explicit non-fabricating status.'
            );
        }
    }

    @IsTest
    static void testCompositeOrderingPartialTruncatedAndContinuationDrain() {
        User auditorUser = FinOpsTestDataFactory.createUserWithPermissionSet('aud7', 'FinOps_Guard_Auditor');
        String orgId = UserInfo.getOrganizationId();
        String sameTs = String.valueOf(Date.today()) + 'T12:00:00Z';

        System.runAs(auditorUser) {
            // 1. Truncated single call exceeding maxPages MUST return PARTIAL_TRUNCATED + isComplete=false (MW-07)
            FinOpsTestDataFactory.MockSqlQueryGateway truncSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
            truncSql.pagedMockRows = new List<List<Map<String, Object>>>{
                new List<Map<String, Object>>{ buildRefRow(sameTs, 'Bot_A|' + orgId, 100), buildRefRow(sameTs, 'Bot_B|' + orgId, 100) },
                new List<Map<String, Object>>{ buildRefRow(sameTs, 'Bot_C|' + orgId, 100), buildRefRow(sameTs, 'Bot_D|' + orgId, 100) },
                new List<Map<String, Object>>{ buildRefRow(sameTs, 'Bot_E|' + orgId, 50000) }
            };
            DigitalWalletTelemetryService svc = new DigitalWalletTelemetryService(truncSql);
            DigitalWalletTelemetryService.TelemetryQueryOptions opts =
                new DigitalWalletTelemetryService.TelemetryQueryOptions();
            opts.startDate = Date.today().addDays(-1);
            opts.endDate = Date.today();
            opts.pageSize = 2;
            opts.maxPages = 2;

            DigitalWalletTelemetryService.TelemetryResult partial = svc.queryUsageTelemetry(opts);
            Assert.areEqual('PARTIAL_TRUNCATED', partial.status, 'Truncated read hitting maxPages must return PARTIAL_TRUNCATED.');
            Assert.isTrue(partial.hasMore, 'Truncated read must report hasMore=true.');
            Assert.isFalse(partial.isComplete, 'Truncated read must report isComplete=false.');
            Assert.isTrue(
                truncSql.capturedSqlQueries[0].contains('ORDER BY eventtime__c ASC, orgid__c ASC'),
                'SQL must enforce deterministic composite tie-breaker ordering.'
            );

            // 2. queryCompleteUsageTelemetry drains continuation batches cleanly to capture final row
            FinOpsTestDataFactory.MockSqlQueryGateway fullSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
            fullSql.pagedMockRows = truncSql.pagedMockRows;
            DigitalWalletTelemetryService fullSvc = new DigitalWalletTelemetryService(fullSql);
            DigitalWalletTelemetryService.TelemetryResult full = fullSvc.queryCompleteUsageTelemetry(opts, 4);
            Assert.areEqual('OK', full.status, 'Complete continuation drain must return OK.');
            Assert.isTrue(full.isComplete, 'Complete continuation drain must set isComplete=true.');
            Assert.isFalse(full.hasMore, 'Complete continuation drain must set hasMore=false.');
            Assert.areEqual(5, full.rows.size(), 'Continuation must retrieve all 5 rows including final page row.');
        }
    }

    private static Map<String, Object> buildRefRow(
        String eventTime,
        String botAndOrg,
        Decimal units
    ) {
        List<String> parts = botAndOrg.split('\\|');
        return new Map<String, Object>{
            'eventtime__c' => eventTime,
            'resourceidorapiname__c' => parts[0],
            'unitsconsumed__c' => units,
            'unittype__c' => 'FLEX_CREDITS',
            'orgid__c' => parts[1],
            'environmenttype__c' => 'PRODUCTION'
        };
    }
}

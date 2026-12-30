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
        Datetime nowUtc = Datetime.now();
        Date todayUtcDate = nowUtc.dateGmt();
        String todayStr = nowUtc.formatGmt('yyyy-MM-dd');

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
            opts.startDate = todayUtcDate.addDays(-1);
            opts.endDate = todayUtcDate;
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
        Date todayUtcDate = Datetime.now().dateGmt();

        System.runAs(auditorUser) {
            // 1. Gateway exception must NEVER mask as OK / 0 spend
            FinOpsTestDataFactory.MockSqlQueryGateway errSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
            errSql.throwOnSql = true;
            errSql.sqlErrorMessage = 'Insufficient permission to access TenantEnrichedUsageEvent__dll';
            DigitalWalletTelemetryService errSvc = new DigitalWalletTelemetryService(errSql);

            DigitalWalletTelemetryService.TelemetryResult permRes =
                errSvc.queryUsageTelemetry(todayUtcDate.addDays(-7), todayUtcDate, null);
            Assert.areEqual('INSUFFICIENT_PERMISSION', permRes.status, 'Permission error must return INSUFFICIENT_PERMISSION, never OK/0.');

            errSql.sqlErrorMessage = 'Transient Data Cloud SQL timeout';
            DigitalWalletTelemetryService.TelemetryResult genErr =
                errSvc.queryUsageTelemetry(todayUtcDate.addDays(-7), todayUtcDate, null);
            Assert.areEqual('ERROR', genErr.status, 'Runtime exception must return ERROR, never OK/0.');

            // 2. STALE_DATA and NO_DATA classification
            FinOpsTestDataFactory.MockSqlQueryGateway staleSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
            DigitalWalletTelemetryService staleSvc = new DigitalWalletTelemetryService(staleSql);
            Assert.areEqual('NO_DATA', staleSvc.queryUsageTelemetry(todayUtcDate.addDays(-1), todayUtcDate, null).status, 'Empty result must return NO_DATA.');

            staleSql.mockRows = new List<Map<String, Object>>{
                buildRefRow('2025-01-01T00:00:00Z', 'Old_Bot|' + UserInfo.getOrganizationId(), 100)
            };
            DigitalWalletTelemetryService.TelemetryQueryOptions staleOpts =
                new DigitalWalletTelemetryService.TelemetryQueryOptions();
            staleOpts.startDate = Date.newInstance(2025, 1, 1);
            staleOpts.endDate = todayUtcDate;
            staleOpts.maxStalenessHours = 24;
            Assert.areEqual('STALE_DATA', staleSvc.queryUsageTelemetry(staleOpts).status, 'Old telemetry timestamp must return STALE_DATA.');

            // 3. SQL injection allowlist checks
            DefaultSqlQueryGateway prodGateway = new DefaultSqlQueryGateway();
            DigitalWalletTelemetryService prodSvc = new DigitalWalletTelemetryService(prodGateway);
            Boolean filterBlocked = false;
            try {
                prodSvc.getUsageTelemetryFromDlo(todayUtcDate.addDays(-7), todayUtcDate, 'Bot\' OR 1=1; --');
            } catch (DefaultSqlQueryGateway.SqlSecurityException ex) {
                filterBlocked = true;
            }
            Assert.isTrue(filterBlocked, 'SQL injection in botApiNameFilter must be blocked.');

            // 4. Default gateway in scratch org reports ERROR/INSUFFICIENT_PERMISSION honestly instead of OK
            DigitalWalletTelemetryService.TelemetryResult prodRes =
                prodSvc.queryUsageTelemetry(todayUtcDate.addDays(-1), todayUtcDate, null);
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
        Datetime nowUtc = Datetime.now();
        Date todayUtcDate = nowUtc.dateGmt();
        String todayUtc = nowUtc.formatGmt('yyyy-MM-dd');
        String sameTs = todayUtc + 'T00:00:00Z';

        System.runAs(auditorUser) {
            // 1. Truncated single call exceeding maxPages MUST return PARTIAL_TRUNCATED + isComplete=false (MW-07)
            FinOpsTestDataFactory.MockSqlQueryGateway truncSql = new FinOpsTestDataFactory.MockSqlQueryGateway();
            truncSql.pagedMockRows = new List<List<Map<String, Object>>>{
                new List<Map<String, Object>>{ buildRefRow(sameTs, 'Bot_A|' + orgId, 100), buildRefRow(sameTs, 'Bot_B|' + orgId, 100) },
                new List<Map<String, Object>>{ buildRefRow(sameTs, 'Bot_C|' + orgId, 100), buildRefRow(sameTs, 'Bot_D|' + orgId, 100) },
                new List<Map<String, Object>>{ buildRefRow(sameTs, 'Bot_E|' + orgId, 50000) }
            };
            DigitalWalletTelemetryService svc = new DigitalWalletTelemetryService(truncSql);
            DigitalWalletTelemetryService.TelemetryQueryOptions partialOpts =
                new DigitalWalletTelemetryService.TelemetryQueryOptions();
            partialOpts.startDate = todayUtcDate.addDays(-1);
            partialOpts.endDate = todayUtcDate;
            partialOpts.pageSize = 2;
            partialOpts.maxPages = 2;

            DigitalWalletTelemetryService.TelemetryResult partial = svc.queryUsageTelemetry(partialOpts);
            Assert.areEqual('PARTIAL_TRUNCATED', partial.status, 'Truncated read hitting maxPages must return PARTIAL_TRUNCATED.');
            Assert.isTrue(partial.hasMore, 'Truncated read must report hasMore=true.');
            Assert.isFalse(partial.isComplete, 'Truncated read must report isComplete=false.');
            Assert.isTrue(
                truncSql.capturedSqlQueries[0].contains('ORDER BY eventtime__c ASC, orgid__c ASC'),
                'SQL must enforce deterministic composite tie-breaker ordering.'
            );

            // 2. queryCompleteUsageTelemetry drains continuation batches cleanly using fresh UTC options
            DigitalWalletTelemetryService.testNowUtcOverride = Datetime.valueOfGmt(todayUtc + ' 12:00:00');
            DigitalWalletTelemetryService.TelemetryQueryOptions fullOpts =
                new DigitalWalletTelemetryService.TelemetryQueryOptions();
            fullOpts.startDate = todayUtcDate.addDays(-1);
            fullOpts.endDate = todayUtcDate;
            fullOpts.pageSize = 2;
            fullOpts.maxPages = 2;
            DynamicMutatingSqlGateway fullTieSql = new DynamicMutatingSqlGateway(
                new List<Map<String, Object>>{
                    buildRefRow(sameTs, 'Bot_A|' + orgId, 100),
                    buildRefRow(sameTs, 'Bot_B|' + orgId, 100),
                    buildRefRow(sameTs, 'Bot_C|' + orgId, 100),
                    buildRefRow(sameTs, 'Bot_D|' + orgId, 100),
                    buildRefRow(sameTs, 'Bot_E|' + orgId, 50000)
                },
                null,
                false
            );
            DigitalWalletTelemetryService fullSvc = new DigitalWalletTelemetryService(fullTieSql);
            DigitalWalletTelemetryService.TelemetryResult full = fullSvc.queryCompleteUsageTelemetry(fullOpts, 4);
            Assert.areEqual('OK', full.status, 'Complete continuation drain must return OK.');
            Assert.isTrue(full.isComplete, 'Complete continuation drain must set isComplete=true.');
            Assert.isTrue(full.tieConsistencyVerified, 'Stable full-page tie group must verify tieConsistencyVerified=true.');
            Assert.isFalse(full.hasMore, 'Complete continuation drain must set hasMore=false.');
            Assert.areEqual(5, full.rows.size(), 'Continuation must retrieve all 5 rows including final page row.');
            Assert.areEqual('KEYSET_CURSOR_COMPOSITE', full.paginationMode, 'Result must report KEYSET_CURSOR_COMPOSITE.');

            // 3. MW-07 REV-0003 regression: keyset cursor prevents boundary row duplication when an earlier
            //    late-arriving row is inserted after Page 1, AND reconciliation recovers the late arrival!
            DigitalWalletTelemetryService.testNowUtcOverride = Datetime.valueOfGmt(todayUtc + ' 20:00:00');
            DynamicMutatingSqlGateway dynSql = new DynamicMutatingSqlGateway(orgId, todayUtc);
            DigitalWalletTelemetryService dynSvc = new DigitalWalletTelemetryService(dynSql);
            DigitalWalletTelemetryService.TelemetryQueryOptions dynOpts =
                new DigitalWalletTelemetryService.TelemetryQueryOptions();
            dynOpts.startDate = todayUtcDate.addDays(-1);
            dynOpts.endDate = todayUtcDate;
            dynOpts.pageSize = 2;
            dynOpts.maxPages = 5;
            dynOpts.reconcileLateArrivals = true;

            DigitalWalletTelemetryService.TelemetryResult dynRes = dynSvc.queryCompleteUsageTelemetry(dynOpts, 3);
            Assert.areEqual('OK', dynRes.status, 'Dynamic keyset scan with reconciliation must complete OK.');
            Assert.areEqual(todayUtc + 'T20:00:00Z', dynRes.snapshotCutoffUtc, 'Dynamic scan must apply fresh 20:00 UTC cutoff.');
            Assert.isTrue(dynRes.isComplete, 'Dynamic scan must report isComplete=true.');
            Assert.areEqual(6, dynRes.rows.size(), '5 initial rows + 1 late earlier arrival must yield exactly 6 distinct rows (0 duplicates).');
            Assert.isTrue(dynRes.duplicatesFilteredCount >= 1, 'Overlap boundary row must be deduplicated cleanly.');
            Assert.areEqual(1, dynRes.lateArrivalsRecoveredCount, 'Late-arriving earlier row must be recovered by reconciliation pass.');

            // 4. MW-07 REV-0004/0005/0006 regression: Strict UTC date options (never local Date.today()),
            //    fresh TelemetryQueryOptions per scenario, bound-intersection SQL mock, and cross-midnight UTC proof!
            String tieT = todayUtc + 'T00:00:00Z';
            String tieT2 = todayUtc + 'T00:00:01Z';
            List<Map<String, Object>> tieSeed = buildTieSeedRows(tieT, tieT2, orgId);
            Map<String, Object> lateTieRow = buildRefRow(tieT, 'Tie_Bot|' + orgId, 1);

            // (a) Primary-pass mutation with reconcileLateArrivals=true at 12:00 UTC cutoff -> exact 202 rows / 1,998 cr
            DigitalWalletTelemetryService.testNowUtcOverride = Datetime.valueOfGmt(todayUtc + ' 12:00:00');
            DynamicMutatingSqlGateway primaryMutGw = new DynamicMutatingSqlGateway(tieSeed, lateTieRow, false);
            DigitalWalletTelemetryService.TelemetryResult primaryRes =
                new DigitalWalletTelemetryService(primaryMutGw).queryCompleteUsageTelemetry(buildTieOptions(todayUtcDate), 4);
            Assert.areEqual(todayUtc + 'T12:00:00Z', primaryRes.snapshotCutoffUtc, 'Primary scenario must stamp effective 12:00 UTC cutoff.');
            Assert.areEqual('OK', primaryRes.status, 'Stabilized primary tie mutation with sweep ON must converge to OK.');
            Assert.isTrue(primaryRes.isComplete && primaryRes.tieConsistencyVerified, 'Converged primary tie must be complete & verified.');
            Assert.isTrue(primaryMutGw.offsetQueryCount >= 1, 'Must execute Page 2 OFFSET query (non-vacuous).');
            Assert.isTrue(primaryMutGw.tieReadQueryCount >= 2, 'Must execute tie-group verification re-reads.');
            assertExactTieTotal(primaryRes, 202, 1998);

            // (b) Sweep-phase mutation (REV-0005 exact SQLite repro) with FRESH options at 20:00 UTC cutoff!
            DigitalWalletTelemetryService.testNowUtcOverride = Datetime.valueOfGmt(todayUtc + ' 20:00:00');
            DynamicMutatingSqlGateway sweepMutGw = new DynamicMutatingSqlGateway(tieSeed, lateTieRow, false);
            sweepMutGw.injectAtCall = 6;
            DigitalWalletTelemetryService.TelemetryResult sweepRes =
                new DigitalWalletTelemetryService(sweepMutGw).queryCompleteUsageTelemetry(buildTieOptions(todayUtcDate), 4);
            Assert.areEqual(todayUtc + 'T20:00:00Z', sweepRes.snapshotCutoffUtc, 'Sweep scenario must stamp fresh effective 20:00 UTC cutoff.');
            Assert.areEqual('OK', sweepRes.status, 'Sweep-phase tie mutation that stabilizes must converge to OK.');
            Assert.isTrue(sweepRes.isComplete && sweepRes.tieConsistencyVerified, 'Sweep-phase stabilized reconciliation must verify cleanly.');
            Assert.isTrue(sweepMutGw.offsetQueryCount >= 2, 'Both primary and sweep must execute OFFSET pagination.');
            Assert.isTrue(sweepMutGw.tieReadQueryCount >= 4, 'Sweep must verify its own tie group cleanly.');
            assertExactTieTotal(sweepRes, 202, 1998);

            // (c) Cross-midnight UTC scenario (00:30 UTC on Dec 30 while America/New_York user local date is Dec 29):
            //     proves UTC date window + bound intersection yield exact 202 rows / 1,998 credits (never 0!).
            Date crossDay = Date.newInstance(2026, 12, 30);
            DigitalWalletTelemetryService.testNowUtcOverride = Datetime.valueOfGmt('2026-12-30 00:30:00');
            List<Map<String, Object>> crossSeed = buildTieSeedRows('2026-12-30T00:00:00Z', '2026-12-30T00:00:01Z', orgId);
            DynamicMutatingSqlGateway crossGw = new DynamicMutatingSqlGateway(
                crossSeed,
                buildRefRow('2026-12-30T00:00:00Z', 'Tie_Bot|' + orgId, 1),
                false
            );
            crossGw.injectAtCall = 6;
            DigitalWalletTelemetryService.TelemetryResult crossRes =
                new DigitalWalletTelemetryService(crossGw).queryCompleteUsageTelemetry(buildTieOptions(crossDay), 4);
            Assert.areEqual('2026-12-30T00:30:00Z', crossRes.snapshotCutoffUtc, 'Cross-midnight scenario must stamp exact 00:30 UTC cutoff.');
            Assert.areEqual('OK', crossRes.status, 'Cross-midnight UTC sweep reconciliation must converge to OK.');
            assertExactTieTotal(crossRes, 202, 1998);

            // (d) Ongoing mutation in sweep phase -> MUST fail closed to PARTIAL_TRUNCATED / isComplete=false!
            DigitalWalletTelemetryService.testNowUtcOverride = Datetime.valueOfGmt(todayUtc + ' 20:00:00');
            DynamicMutatingSqlGateway unstableSweepGw = new DynamicMutatingSqlGateway(tieSeed, lateTieRow, true);
            unstableSweepGw.injectAtCall = 6;
            DigitalWalletTelemetryService.TelemetryResult unstableSweepRes =
                new DigitalWalletTelemetryService(unstableSweepGw).queryCompleteUsageTelemetry(buildTieOptions(todayUtcDate), 4);
            Assert.areEqual('PARTIAL_TRUNCATED', unstableSweepRes.status, 'Persisting sweep tie mutation must return PARTIAL_TRUNCATED.');
            Assert.isFalse(unstableSweepRes.isComplete, 'Persisting sweep tie mutation must mark isComplete=false.');
            Assert.isFalse(unstableSweepRes.tieConsistencyVerified, 'Persisting sweep tie mutation must mark tieConsistencyVerified=false.');

            // (e) Explicit ERROR and INSUFFICIENT_PERMISSION during tie verification / sweep MUST NOT be overwritten!
            DynamicMutatingSqlGateway errTieGw = new DynamicMutatingSqlGateway(tieSeed, null, false);
            errTieGw.failAtCall = 3;
            errTieGw.failMessage = 'Transient Data Cloud tie check timeout';
            DigitalWalletTelemetryService.TelemetryResult errTieRes =
                new DigitalWalletTelemetryService(errTieGw).queryCompleteUsageTelemetry(buildTieOptions(todayUtcDate), 4);
            Assert.areEqual('ERROR', errTieRes.status, 'Runtime error during tie verification must preserve ERROR status verbatim.');
            Assert.isFalse(errTieRes.isComplete, 'Error during tie verification must mark isComplete=false.');

            DynamicMutatingSqlGateway permSweepGw = new DynamicMutatingSqlGateway(tieSeed, null, false);
            permSweepGw.failAtCall = 5;
            permSweepGw.failMessage = 'Insufficient permission during late-arrival sweep';
            DigitalWalletTelemetryService.TelemetryResult permSweepRes =
                new DigitalWalletTelemetryService(permSweepGw).queryCompleteUsageTelemetry(buildTieOptions(todayUtcDate), 4);
            Assert.areEqual('INSUFFICIENT_PERMISSION', permSweepRes.status, 'Permission failure during sweep must preserve INSUFFICIENT_PERMISSION verbatim.');
            Assert.isFalse(permSweepRes.isComplete, 'Permission failure during sweep must mark isComplete=false.');

            DigitalWalletTelemetryService.testNowUtcOverride = null;
        }
    }

    private static DigitalWalletTelemetryService.TelemetryQueryOptions buildTieOptions(Date endUtcDate) {
        DigitalWalletTelemetryService.TelemetryQueryOptions opts =
            new DigitalWalletTelemetryService.TelemetryQueryOptions();
        opts.startDate = endUtcDate.addDays(-1);
        opts.endDate = endUtcDate;
        opts.pageSize = 200;
        opts.maxPages = 5;
        opts.reconcileLateArrivals = true;
        return opts;
    }

    private static List<Map<String, Object>> buildTieSeedRows(String tieT, String tieT2, String orgId) {
        List<Map<String, Object>> seed = new List<Map<String, Object>>();
        for (Integer idx = 0; idx < 199; idx++) {
            seed.add(buildRefRow(tieT, 'Tie_Bot|' + orgId, 4));
        }
        seed.add(buildRefRow(tieT, 'Tie_Bot|' + orgId, 1200));
        seed.add(buildRefRow(tieT2, 'Tie_Bot|' + orgId, 1));
        return seed;
    }

    private static void assertExactTieTotal(
        DigitalWalletTelemetryService.TelemetryResult res,
        Integer expectedRows,
        Decimal expectedCredits
    ) {
        Assert.areEqual(expectedRows, res.rows.size(), 'Exact reconciled row count must match without phantom duplicates.');
        Decimal totalCredits = 0;
        Integer count1200 = 0;
        for (DigitalWalletTelemetryService.TelemetryUsageRow r : res.rows) {
            totalCredits += r.creditsConsumed;
            if (r.creditsConsumed == 1200) {
                count1200 += 1;
            }
        }
        Assert.areEqual(1, count1200, 'High-value 1,200 credit row must appear exactly once, never duplicated by OFFSET shift.');
        Assert.areEqual(expectedCredits, totalCredits, 'Exact credit sum must match reconciled truth.');
    }

    private class DynamicMutatingSqlGateway implements ISqlQueryGateway {
        private final List<Map<String, Object>> backingRows = new List<Map<String, Object>>();
        private final Map<String, Object> delayedInjectRow;
        private final Boolean mutateContinuously;
        public Integer injectAtCall = 2;
        public Integer failAtCall = 0;
        public String failMessage;
        public Integer offsetQueryCount = 0;
        public Integer tieReadQueryCount = 0;
        private Integer callCount = 0;
        private Integer continuousSeq = 0;

        DynamicMutatingSqlGateway(String orgId, String dayStr) {
            this.backingRows.add(buildRefRow(dayStr + 'T00:01:00Z', 'Bot_1|' + orgId, 100));
            this.backingRows.add(buildRefRow(dayStr + 'T00:02:00Z', 'Bot_2|' + orgId, 100));
            this.backingRows.add(buildRefRow(dayStr + 'T00:03:00Z', 'Bot_3|' + orgId, 100));
            this.backingRows.add(buildRefRow(dayStr + 'T00:04:00Z', 'Bot_4|' + orgId, 100));
            this.backingRows.add(buildRefRow(dayStr + 'T00:05:00Z', 'Bot_5|' + orgId, 100));
            this.delayedInjectRow = buildRefRow(dayStr + 'T00:01:30Z', 'Bot_Late|' + orgId, 250);
            this.mutateContinuously = false;
        }

        DynamicMutatingSqlGateway(
            List<Map<String, Object>> initialRows,
            Map<String, Object> lateRow,
            Boolean keepMutating
        ) {
            this.backingRows.addAll(initialRows);
            this.delayedInjectRow = lateRow;
            this.mutateContinuously = (keepMutating == true);
        }

        public List<Map<String, Object>> executeDataCloudSql(String sqlQuery, Map<String, Object> bindParams) {
            DefaultSqlQueryGateway.validateReadOnlyTelemetrySql(sqlQuery);
            this.callCount += 1;
            if (this.failAtCall > 0 && this.callCount == this.failAtCall) {
                throw new CalloutException(String.isBlank(this.failMessage) ? 'Simulated SQL error' : this.failMessage);
            }
            if (this.delayedInjectRow != null && this.callCount == this.injectAtCall) {
                insertSorted(this.delayedInjectRow);
            } else if (this.delayedInjectRow != null && this.mutateContinuously && this.callCount > this.injectAtCall) {
                this.continuousSeq += 1;
                Map<String, Object> extra = new Map<String, Object>(this.delayedInjectRow);
                extra.put('unitsconsumed__c', 1 + this.continuousSeq);
                insertSorted(extra);
            }
            String lowerBound = extractTimestampBound(sqlQuery, '>=');
            String upperBound = extractTimestampBound(sqlQuery, '<=');
            Integer lim = extractIntToken(sqlQuery, 'LIMIT ', 2000);
            Integer off = extractIntToken(sqlQuery, 'OFFSET ', 0);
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
            return page;
        }

        private void insertSorted(Map<String, Object> row) {
            String rowKey = buildSortKey(row);
            for (Integer i = 0; i < this.backingRows.size(); i++) {
                if (rowKey < buildSortKey(this.backingRows[i])) {
                    this.backingRows.add(i, row);
                    return;
                }
            }
            this.backingRows.add(row);
        }

        private String buildSortKey(Map<String, Object> r) {
            Decimal units = Decimal.valueOf(String.valueOf(r.get('unitsconsumed__c')));
            String paddedUnits = String.valueOf(units.longValue()).leftPad(12, '0');
            return String.valueOf(r.get('eventtime__c')) + '|'
                + String.valueOf(r.get('orgid__c')) + '|'
                + String.valueOf(r.get('environmenttype__c')) + '|'
                + String.valueOf(r.get('resourceidorapiname__c')) + '|'
                + String.valueOf(r.get('unittype__c')) + '|'
                + paddedUnits;
        }

        public Map<String, Object> invokeComputeConsumption(Map<String, Object> inputs) {
            return new Map<String, Object>();
        }

        public Boolean isTelemetryDloAccessible() {
            return true;
        }

        private String extractTimestampBound(String sql, String op) {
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

        private Integer extractIntToken(String sql, String prefix, Integer fallback) {
            Matcher m = Pattern.compile(prefix + '(\\d+)').matcher(sql);
            return m.find() ? Integer.valueOf(m.group(1)) : fallback;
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

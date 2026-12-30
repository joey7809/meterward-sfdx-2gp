/**
 * @description Layer 3 Forensic Telemetry Service.
 *              Queries TenantEnrichedUsageEvent__dll through an injectable ISqlQueryGateway
 *              using official reference columns with configurable field mapping and pagination
 *              beyond 2,000 rows, parses Digital Wallet consumption cards via computeConsumption,
 *              and returns explicit TelemetryResult statuses (OK, ERROR, INSUFFICIENT_PERMISSION,
 *              STALE_DATA, NO_DATA) without masking exceptions as zero spend.
 */
public with sharing class DigitalWalletTelemetryService {

    public static final Decimal DEFAULT_ANOMALY_MULTIPLIER = 3.0;
    public static final Decimal STANDARD_USD_PER_CREDIT = 0.005;
    public static final Integer DEFAULT_MAX_PAGES = 5;

    @TestVisible
    private static Datetime testNowUtcOverride;

    private final ISqlQueryGateway sqlGateway;
    private TelemetryResult lastTelemetryResult;

    /**
     * @description Configurable Data 360 DLO column mapping aligned by default to Salesforce's
     *              reference TenantEnrichedUsageEvent__dll schema.
     */
    public class DloSchemaMapping {
        /** @description Event timestamp column (default: eventtime__c). */
        public String eventTimeColumn = 'eventtime__c';
        /** @description Resource or bot API name column (default: resourceidorapiname__c). */
        public String resourceApiNameColumn = 'resourceidorapiname__c';
        /** @description Metered units consumed column (default: unitsconsumed__c). */
        public String unitsConsumedColumn = 'unitsconsumed__c';
        /** @description Metered unit type column (default: unittype__c). */
        public String unitTypeColumn = 'unittype__c';
        /** @description Source Salesforce Organization Id column (default: orgid__c). */
        public String orgIdColumn = 'orgid__c';
        /** @description Execution environment type column (default: environmenttype__c). */
        public String environmentTypeColumn = 'environmenttype__c';
        /** @description Optional custom cost-center enrichment column (null by default). */
        public String costCenterColumn;
        /** @description Optional custom usage-category enrichment column (null by default). */
        public String usageCategoryColumn;
        /** @description Optional custom correlation-key enrichment column (null by default). */
        public String correlationKeyColumn;
        /** @description Optional custom billed unit price column (null by default). */
        public String billedUnitPriceColumn;
        /** @description Optional custom downstream trigger flag column (null by default). */
        public String triggeredFlowColumn;
    }

    /**
     * @description Query options supporting date range, org/bot filters, pagination, and staleness checks.
     */
    public class TelemetryQueryOptions {
        /** @description Inclusive UTC start date. */
        public Date startDate;
        /** @description Inclusive UTC end date. */
        public Date endDate;
        /** @description Optional Bot / resource API name filter. */
        public String botApiNameFilter;
        /** @description Optional Salesforce Organization Id filter. */
        public String orgIdFilter;
        /** @description Target Data Space API name (defaults to 'default'). */
        public String dataSpace = 'default';
        /** @description Rows requested per SQL page (1..2000; defaults to 2000). */
        public Integer pageSize = 2000;
        /** @description Initial row offset for offset pagination (defaults to 0). */
        public Integer offset = 0;
        /** @description Optional ISO-8601 cursor timestamp for cursor-based pagination. */
        public String cursorToken;
        /** @description Optional ISO-8601 snapshot upper-bound timestamp to stabilize multi-page reads (MW-07). */
        public String snapshotCutoffUtc;
        /** @description When true, runs a post-scan reconciliation pass for late-arriving earlier rows (MW-07). */
        public Boolean reconcileLateArrivals = false;
        /** @description When true (default), re-reads full-page timestamp tie groups to purge OFFSET-shift duplicates or fail closed to PARTIAL_TRUNCATED (MW-07). */
        public Boolean verifyTieGroupConsistency = true;
        /** @description Maximum verification re-reads per full-page tie timestamp (1..4; defaults to 2) (MW-07). */
        public Integer maxTieVerificationPasses = 2;
        /** @description Maximum number of pages fetched in one call (defaults to 5). */
        public Integer maxPages = DEFAULT_MAX_PAGES;
        /** @description Optional staleness threshold in hours (0 disables STALE_DATA classification). */
        public Integer maxStalenessHours = 0;
        /** @description Optional custom DLO column mapping override. */
        public DloSchemaMapping schemaMapping;
    }

    /**
     * @description Explicit telemetry query envelope preventing silent exception-to-zero masking.
     */
    public class TelemetryResult {
        /** @description Explicit status: OK, PARTIAL_TRUNCATED, ERROR, INSUFFICIENT_PERMISSION, STALE_DATA, or NO_DATA. */
        public String status;
        /** @description Diagnostic detail for error, permission, staleness, or pagination states. */
        public String statusDetail;
        /** @description Normalized telemetry rows returned across fetched pages. */
        public List<TelemetryUsageRow> rows;
        /** @description True when maxPages was reached while additional rows may remain. */
        public Boolean hasMore;
        /** @description True ONLY when the query completed cleanly through the final partial page with zero errors. */
        public Boolean isComplete;
        /** @description Total SQL pages fetched during this call. */
        public Integer pagesFetched;
        /** @description Next offset for continued pagination when hasMore is true. */
        public Integer nextOffset;
        /** @description Timestamp cursor of the last fetched row for cursor pagination. */
        public String nextCursor;
        /** @description Pagination strategy used ('KEYSET_CURSOR_COMPOSITE'). */
        public String paginationMode;
        /** @description Snapshot upper-bound UTC timestamp applied to stabilize multi-page reads (MW-07). */
        public String snapshotCutoffUtc;
        /** @description Count of boundary-overlap duplicate rows filtered cleanly across pages (MW-07). */
        public Integer duplicatesFilteredCount;
        /** @description Count of late-arriving earlier rows recovered during reconciliation sweep (MW-07). */
        public Integer lateArrivalsRecoveredCount;
        /** @description False if any full-page timestamp tie group remained unstable or hit page caps during verification (MW-07). */
        public Boolean tieConsistencyVerified;
        /** @description Latest event timestamp observed in the returned rows. */
        public Datetime latestEventAt;
        /** @description UTC timestamp when this telemetry query completed. */
        public Datetime queriedAt;

        /**
         * @description Initializes an empty NO_DATA TelemetryResult.
         */
        public TelemetryResult() {
            this.status = 'NO_DATA';
            this.rows = new List<TelemetryUsageRow>();
            this.hasMore = false;
            this.isComplete = false;
            this.pagesFetched = 0;
            this.nextOffset = 0;
            this.paginationMode = 'KEYSET_CURSOR_COMPOSITE';
            this.duplicatesFilteredCount = 0;
            this.lateArrivalsRecoveredCount = 0;
            this.tieConsistencyVerified = true;
            this.queriedAt = Datetime.now();
        }
    }

    /**
     * @description Normalized row returned from TenantEnrichedUsageEvent__dll forensic queries.
     */
    public class TelemetryUsageRow {
        /** @description UTC event date formatted YYYY-MM-DD. */
        public String eventDate;
        /** @description Raw ISO-8601 event timestamp from eventtime__c. */
        public String eventTime;
        /** @description API name of the metered Agentforce bot or Data 360 resource. */
        public String resourceApiName;
        /** @description Metered unit type reported by unittype__c. */
        public String unitType;
        /** @description Action classification metered for this telemetry row. */
        public String actionType;
        /** @description Salesforce Organization Id reported by orgid__c. */
        public String orgId;
        /** @description Department cost center code attributed to this consumption row. */
        public String departmentCostCenter;
        /** @description Billing usage category (e.g., AGENTFORCE_FLEX or CXI_DATA360). */
        public String usageCategory;
        /** @description Execution environment classification (PRODUCTION or SANDBOX). */
        public String environmentType;
        /** @description Optional correlation identifier when enriched. */
        public String correlationKey;
        /** @description Aggregated count of executed actions for the telemetry row (null when absent in DLO SELECT). */
        public Decimal actionCount;
        /** @description True ONLY when the telemetry row supplied an explicit positive action count (MW-20). */
        public Boolean hasExplicitActionCount;
        /** @description True ONLY when ActionType__c/actionType was explicitly supplied rather than inferred from unittype__c (MW-20). */
        public Boolean hasExplicitActionType;
        /** @description True ONLY when an explicit billed unit price was supplied by telemetry (MW-20). */
        public Boolean hasExplicitUnitPrice;
        /** @description Total Flex Credits or units consumed in this telemetry row. */
        public Decimal creditsConsumed;
        /** @description Reference or billed unit price in USD per Flex Credit (null when absent in DLO SELECT). */
        public Decimal billedUnitPriceUsd;
        /** @description Indicates whether the metered action triggered a downstream Flow or Apex cascade (tri-state: true, false, or null when absent/invalid). */
        public Boolean triggeredDownstreamFlow;
        /** @description True ONLY when TriggeredFlow/triggeredDownstreamFlow was explicitly supplied as a valid boolean (MW-20). */
        public Boolean hasExplicitTriggerCascade;
        /** @description Metering stage classification (BILLED_EXECUTION for Data 360 DLO rows). */
        public String meteringStage;

        /**
         * @description Initializes safe defaults for a telemetry usage row without fabricating action counts, cascade state, or billed unit prices.
         */
        public TelemetryUsageRow() {
            this.actionCount = null;
            this.hasExplicitActionCount = false;
            this.hasExplicitActionType = false;
            this.hasExplicitUnitPrice = false;
            this.creditsConsumed = 0;
            this.billedUnitPriceUsd = null;
            this.triggeredDownstreamFlow = null;
            this.hasExplicitTriggerCascade = false;
            this.meteringStage = 'BILLED_EXECUTION';
        }
    }

    /**
     * @description Parsed individual ConsumptionCard element from Digital Wallet computeConsumption.
     */
    public class ConsumptionCardDetail {
        /** @description Card identifier returned by computeConsumption. */
        public String cardId;
        /** @description Card type or developer name. */
        public String cardName;
        /** @description Metered unit type (e.g., Flex Credits, Data Services Credits). */
        public String unitType;
        /** @description Billing period start date string. */
        public String periodStart;
        /** @description Billing period end date string. */
        public String periodEnd;
        /** @description Entitled units on this card (null if omitted). */
        public Decimal entitledUnits;
        /** @description Consumed units on this card (null if omitted). */
        public Decimal consumedUnits;
        /** @description Remaining units on this card (null if unavailable). */
        public Decimal remainingUnits;
    }

    /**
     * @description Digital Wallet consumption card summary retrieved via computeConsumption.
     */
    public class DigitalWalletCardSnapshot {
        /** @description Indicates whether Digital Wallet computeConsumption returned verified card data. */
        public Boolean available;
        /** @description Explicit status: OK or UNVERIFIED_OR_MISSING_CARDS. */
        public String status;
        /** @description Target consumption card identifier (e.g., FLEX_CREDITS). */
        public String cardType;
        /** @description Unit type(s) observed across matched cards. */
        public String unitType;
        /** @description Billing period window(s) observed across matched cards. */
        public String periodWindow;
        /** @description Total entitled credits across matched cards (null when unverified). */
        public Decimal entitledCredits;
        /** @description Total consumed credits across matched cards (null when unverified). */
        public Decimal consumedCredits;
        /** @description Remaining credit balance across matched cards (null when unverified). */
        public Decimal remainingCredits;
        /** @description Percentage of entitled credits consumed (null when unverified). */
        public Decimal burnPercentage;
        /** @description Reference USD value of remaining credits (null when unverified). */
        public Decimal estimatedRemainingUsd;
        /** @description All parsed ConsumptionCard entries from the computeConsumption cards array. */
        public List<ConsumptionCardDetail> parsedCards;
        /** @description Diagnostic or synchronization status message for UI display. */
        public String statusNote;
        /** @description UTC timestamp when the Digital Wallet snapshot was captured. */
        public Datetime retrievedAt;

        /**
         * @description Initializes an unverified snapshot with null balances (never fakes zero).
         */
        public DigitalWalletCardSnapshot() {
            this.available = false;
            this.status = DigitalWalletCardParser.STATUS_UNVERIFIED;
            this.parsedCards = new List<ConsumptionCardDetail>();
            this.retrievedAt = Datetime.now();
        }
    }

    /**
     * @description Forensic burn-rate anomaly flagged by aggregated Layer 3 analysis.
     */
    public class BurnRateAnomaly {
        /** @description Source Salesforce Organization Id for the anomalous bucket. */
        public String orgId;
        /** @description Execution environment (PRODUCTION or SANDBOX) for the anomalous bucket. */
        public String environmentType;
        /** @description API name of the anomalous bot or metered resource. */
        public String resourceApiName;
        /** @description UTC date of the observed anomaly (YYYY-MM-DD). */
        public String eventDate;
        /** @description Machine-readable anomaly code (e.g., RUNAWAY_BURN_SPIKE, TRIGGER_10X_CASCADE). */
        public String anomalyCode;
        /** @description Severity tier assigned to the anomaly (HIGH or CRITICAL). */
        public String severity;
        /** @description Observed aggregated Flex Credits consumed during the bucket. */
        public Decimal observedCredits;
        /** @description Expected baseline Flex Credits used for ratio computation. */
        public Decimal baselineCredits;
        /** @description Multiplier ratio of observed credits divided by baseline credits. */
        public Decimal spikeRatio;
        /** @description Human-readable summary explaining the burn-rate anomaly. */
        public String description;
    }

    /**
     * @description Default constructor using Zero-Egress DefaultSqlQueryGateway.
     */
    public DigitalWalletTelemetryService() {
        this(new DefaultSqlQueryGateway());
    }

    /**
     * @description Dependency-injection constructor for deterministic unit tests and mocks.
     * @param gateway ISqlQueryGateway implementation.
     */
    public DigitalWalletTelemetryService(ISqlQueryGateway gateway) {
        this.sqlGateway = (gateway == null) ? new DefaultSqlQueryGateway() : gateway;
    }

    /**
     * @description Returns the most recent TelemetryResult metadata produced by this service instance.
     * @return Last TelemetryResult, or null if no query has executed yet.
     */
    public TelemetryResult getLastTelemetryResult() {
        return this.lastTelemetryResult;
    }

    /**
     * @description Queries TenantEnrichedUsageEvent__dll with pagination and explicit TelemetryResult status.
     * @param options TelemetryQueryOptions specifying dates, org/bot filters, pagination, and column mapping.
     * @return TelemetryResult carrying explicit status (OK, ERROR, INSUFFICIENT_PERMISSION, STALE_DATA, NO_DATA).
     */
    public TelemetryResult queryUsageTelemetry(TelemetryQueryOptions options) {
        TelemetryQueryOptions safeOpts = DigitalWalletSqlBuilder.normalizeOptions(options);
        TelemetryResult result = new TelemetryResult();
        result.snapshotCutoffUtc = safeOpts.snapshotCutoffUtc;
        DigitalWalletTelemetryHelper.PaginationState state = initPaginationState(safeOpts);
        fetchPages(safeOpts, state, result);
        if (result.status != 'ERROR' && result.status != 'INSUFFICIENT_PERMISSION') {
            if (result.isComplete == true && !state.ambiguousTieTimestamps.isEmpty()
                && safeOpts.verifyTieGroupConsistency == true) {
                verifyAmbiguousTieGroups(safeOpts, state, result, 1);
            }
            DigitalWalletTelemetryHelper.finalizeStatus(result, safeOpts);
        }
        this.lastTelemetryResult = result;
        return result;
    }

    /**
     * @description Iterates verifiable keyset-cursor continuation batches across deterministic
     *              composite-ordered pages with snapshot upper-bound stabilization and optional
     *              late-arrival reconciliation until the window completes or the cap is hit (MW-07).
     * @param options                Base TelemetryQueryOptions specifying dates, filters, and pageSize.
     * @param maxContinuationBatches Maximum continuation rounds (1..10; defaults to 4).
     * @return Combined TelemetryResult with truthful isComplete, hasMore, dedupe, and late-arrival counts.
     */
    public TelemetryResult queryCompleteUsageTelemetry(
        TelemetryQueryOptions options,
        Integer maxContinuationBatches
    ) {
        TelemetryQueryOptions safeOpts = DigitalWalletSqlBuilder.normalizeOptions(options);
        if (String.isBlank(safeOpts.snapshotCutoffUtc)) {
            safeOpts.snapshotCutoffUtc = resolveNowUtc().formatGmt('yyyy-MM-dd\'T\'HH:mm:ss\'Z\'');
        }
        Integer safeBatches = (maxContinuationBatches == null || maxContinuationBatches <= 0)
            ? 4
            : Math.min(10, maxContinuationBatches);
        TelemetryResult combined = new TelemetryResult();
        combined.snapshotCutoffUtc = safeOpts.snapshotCutoffUtc;
        DigitalWalletTelemetryHelper.PaginationState state = initPaginationState(safeOpts);

        for (Integer batchIdx = 0; batchIdx < safeBatches; batchIdx++) {
            safeOpts.cursorToken = state.currentCursorTs;
            safeOpts.offset = state.intraTsOffset;
            fetchPages(safeOpts, state, combined);
            if (combined.status == 'ERROR' || combined.status == 'INSUFFICIENT_PERMISSION') {
                combined.isComplete = false;
                combined.hasMore = false;
                this.lastTelemetryResult = combined;
                return combined;
            }
            if (combined.hasMore != true) {
                break;
            }
        }
        if (combined.isComplete == true && !state.ambiguousTieTimestamps.isEmpty()
            && safeOpts.verifyTieGroupConsistency == true) {
            verifyAmbiguousTieGroups(safeOpts, state, combined, safeBatches);
        }
        if (combined.isComplete == true && combined.pagesFetched > 1 && safeOpts.reconcileLateArrivals == true) {
            runLateArrivalReconciliationPass(safeOpts, state, combined, safeBatches);
        }
        if (combined.status != 'ERROR' && combined.status != 'INSUFFICIENT_PERMISSION') {
            DigitalWalletTelemetryHelper.finalizeStatus(combined, safeOpts);
        }
        this.lastTelemetryResult = combined;
        return combined;
    }

    /**
     * @description Convenience overload returning explicit TelemetryResult for a date range and optional bot filter.
     * @param startDate        Inclusive UTC start date.
     * @param endDate          Inclusive UTC end date.
     * @param botApiNameFilter Optional Bot API Name filter.
     * @return TelemetryResult with explicit status and normalized rows.
     */
    public TelemetryResult queryUsageTelemetry(Date startDate, Date endDate, String botApiNameFilter) {
        TelemetryQueryOptions opts = new TelemetryQueryOptions();
        opts.startDate = startDate;
        opts.endDate = endDate;
        opts.botApiNameFilter = botApiNameFilter;
        return queryUsageTelemetry(opts);
    }

    /**
     * @description Backwards-compatible wrapper returning normalized TelemetryUsageRow items.
     * @param startDate        Inclusive UTC start date.
     * @param endDate          Inclusive UTC end date.
     * @param botApiNameFilter Optional Bot API Name filter.
     * @return List of TelemetryUsageRow items.
     */
    public List<TelemetryUsageRow> getUsageTelemetryFromDlo(
        Date startDate,
        Date endDate,
        String botApiNameFilter
    ) {
        return queryUsageTelemetry(startDate, endDate, botApiNameFilter).rows;
    }

    /**
     * @description Retrieves Digital Wallet card consumption summary via native 'computeConsumption' action.
     * @param consumptionCardType Target card type (e.g., 'FLEX_CREDITS', 'DATA_360_CREDITS', or 'ALL').
     * @return DigitalWalletCardSnapshot populated with verified card balances or UNVERIFIED_OR_MISSING_CARDS.
     */
    public DigitalWalletCardSnapshot getDigitalWalletCards(String consumptionCardType) {
        String candidate = String.isBlank(consumptionCardType) ? 'FLEX_CREDITS' : consumptionCardType.trim();
        String safeCardType = DefaultSqlQueryGateway.isSafeIdentifier(candidate) ? candidate : 'FLEX_CREDITS';
        Map<String, Object> outputs = this.sqlGateway.invokeComputeConsumption(
            new Map<String, Object>{ 'consumptionCardType' => safeCardType }
        );
        return DigitalWalletCardParser.parseWalletSnapshot(safeCardType, outputs);
    }

    /**
     * @description Aggregates usage rows per (orgId, environmentType, resourceApiName, eventDate)
     *              before detecting runaway spikes (>=3x baseline) and 10x trigger cascade anomalies.
     * @param rows                 Telemetry usage rows to aggregate and inspect.
     * @param baselineDailyCredits Expected daily baseline Flex Credits per agent.
     * @return List of detected BurnRateAnomaly findings.
     */
    public List<BurnRateAnomaly> detectBurnRateAnomalies(
        List<TelemetryUsageRow> rows,
        Decimal baselineDailyCredits
    ) {
        return DigitalWalletAnomalyHelper.detectAnomalies(rows, baselineDailyCredits);
    }

    /**
     * @description Indicates whether the underlying Data 360 DLO is reachable in this org.
     * @return True if TenantEnrichedUsageEvent__dll is accessible.
     */
    public Boolean isDloAvailable() {
        return this.sqlGateway.isTelemetryDloAccessible();
    }

    private static DigitalWalletTelemetryHelper.PaginationState initPaginationState(TelemetryQueryOptions opts) {
        DigitalWalletTelemetryHelper.PaginationState state = new DigitalWalletTelemetryHelper.PaginationState();
        state.currentCursorTs = opts.cursorToken;
        state.intraTsOffset = Math.max(0, opts.offset == null ? 0 : opts.offset);
        return state;
    }

    private void fetchPages(
        TelemetryQueryOptions opts,
        DigitalWalletTelemetryHelper.PaginationState state,
        TelemetryResult result
    ) {
        Integer pageSize = DigitalWalletSqlBuilder.clampPageSize(opts.pageSize);
        Integer maxPages = Math.min(20, (opts.maxPages == null || opts.maxPages <= 0) ? DEFAULT_MAX_PAGES : opts.maxPages);

        for (Integer page = 0; page < maxPages; page++) {
            opts.cursorToken = state.currentCursorTs;
            List<Map<String, Object>> pageRows = executePageQuery(
                DigitalWalletSqlBuilder.buildTelemetrySql(opts, state.intraTsOffset),
                opts,
                result
            );
            result.pagesFetched += 1;
            if (result.status == 'ERROR' || result.status == 'INSUFFICIENT_PERMISSION') {
                result.isComplete = false;
                result.hasMore = false;
                return;
            }
            List<TelemetryUsageRow> mapped = DigitalWalletTelemetryHelper.mapUsageRows(pageRows);
            DigitalWalletTelemetryHelper.mergePageWithKeysetCursor(mapped, state, result, pageSize);
            result.nextCursor = state.currentCursorTs;
            result.nextOffset = state.intraTsOffset;

            if (pageRows.size() < pageSize) {
                result.hasMore = false;
                result.isComplete = true;
                return;
            }
            result.hasMore = (page == maxPages - 1);
            result.isComplete = false;
            if (result.hasMore == true) {
                result.status = 'PARTIAL_TRUNCATED';
                result.statusDetail = 'Keyset pagination reached maxPages=' + maxPages
                    + ' with additional rows remaining; continue from nextCursor=' + String.valueOf(result.nextCursor)
                    + ', nextOffset=' + result.nextOffset + '.';
            }
        }
    }

    private void runLateArrivalReconciliationPass(
        TelemetryQueryOptions baseOpts,
        DigitalWalletTelemetryHelper.PaginationState state,
        TelemetryResult result,
        Integer maxBatches
    ) {
        if (String.isBlank(state.firstPageLastTs)) {
            return;
        }
        TelemetryQueryOptions sweepOpts = new TelemetryQueryOptions();
        sweepOpts.startDate = baseOpts.startDate;
        sweepOpts.endDate = baseOpts.endDate;
        sweepOpts.botApiNameFilter = baseOpts.botApiNameFilter;
        sweepOpts.orgIdFilter = baseOpts.orgIdFilter;
        sweepOpts.dataSpace = baseOpts.dataSpace;
        sweepOpts.pageSize = baseOpts.pageSize;
        sweepOpts.maxPages = baseOpts.maxPages;
        sweepOpts.schemaMapping = baseOpts.schemaMapping;
        sweepOpts.verifyTieGroupConsistency = baseOpts.verifyTieGroupConsistency;
        sweepOpts.maxTieVerificationPasses = baseOpts.maxTieVerificationPasses;
        sweepOpts.cursorToken = null;
        sweepOpts.snapshotCutoffUtc = state.firstPageLastTs;

        TelemetryResult sweepResult = new TelemetryResult();
        DigitalWalletTelemetryHelper.PaginationState sweepState = initPaginationState(sweepOpts);
        Integer safeBatches = Math.max(1, maxBatches == null ? 1 : maxBatches);
        for (Integer b = 0; b < safeBatches; b++) {
            sweepOpts.cursorToken = sweepState.currentCursorTs;
            sweepOpts.offset = sweepState.intraTsOffset;
            fetchPages(sweepOpts, sweepState, sweepResult);
            if (sweepResult.status == 'ERROR' || sweepResult.status == 'INSUFFICIENT_PERMISSION'
                || sweepResult.hasMore != true) {
                break;
            }
        }
        if (sweepResult.isComplete == true && !sweepState.ambiguousTieTimestamps.isEmpty()
            && sweepOpts.verifyTieGroupConsistency == true) {
            verifyAmbiguousTieGroups(sweepOpts, sweepState, sweepResult, safeBatches);
        }
        if (sweepResult.status == 'ERROR' || sweepResult.status == 'INSUFFICIENT_PERMISSION') {
            result.status = sweepResult.status;
            result.statusDetail = 'Late-arrival reconciliation pass failed: ' + sweepResult.statusDetail;
            result.isComplete = false;
            result.hasMore = false;
            result.tieConsistencyVerified = false;
            return;
        }
        if (sweepResult.hasMore == true || sweepResult.isComplete != true || sweepResult.tieConsistencyVerified != true) {
            markTieUncertainty(
                result,
                String.isNotBlank(sweepResult.statusDetail)
                    ? sweepResult.statusDetail
                    : 'Late-arrival reconciliation pass reached page cap or detected unstable tie mutation; window marked incomplete.'
            );
            return;
        }
        DigitalWalletTelemetryHelper.replaceRowsUpToTimestamp(state.firstPageLastTs, sweepResult.rows, state, result);
    }

    /**
     * @description Returns current UTC timestamp (or deterministic test override when running Apex tests).
     * @return Current UTC Datetime.
     */
    public static Datetime resolveNowUtc() {
        return (Test.isRunningTest() && testNowUtcOverride != null) ? testNowUtcOverride : Datetime.now();
    }

    private class TieVerificationContext {
        public TelemetryQueryOptions baseOpts;
        public DigitalWalletTelemetryHelper.PaginationState state;
        public TelemetryResult result;
        public Integer maxBatches;
        public Integer maxPasses;
    }

    private void verifyAmbiguousTieGroups(
        TelemetryQueryOptions baseOpts,
        DigitalWalletTelemetryHelper.PaginationState state,
        TelemetryResult result,
        Integer maxBatches
    ) {
        TieVerificationContext vCtx = new TieVerificationContext();
        vCtx.baseOpts = baseOpts;
        vCtx.state = state;
        vCtx.result = result;
        vCtx.maxBatches = maxBatches;
        vCtx.maxPasses = (baseOpts.maxTieVerificationPasses == null || baseOpts.maxTieVerificationPasses <= 0)
            ? 2
            : Math.min(4, baseOpts.maxTieVerificationPasses);
        for (String tieTs : state.ambiguousTieTimestamps) {
            if (!reconcileSingleTieGroup(tieTs, vCtx)) {
                return;
            }
        }
    }

    private Boolean reconcileSingleTieGroup(String tieTs, TieVerificationContext vCtx) {
        Map<String, Integer> previousMultiset =
            DigitalWalletTelemetryHelper.buildTimestampMultiset(vCtx.result.rows, tieTs);
        for (Integer passIdx = 0; passIdx < vCtx.maxPasses; passIdx++) {
            TelemetryResult groupRead = readExactTimestampGroup(tieTs, vCtx.baseOpts, vCtx.maxBatches);
            if (groupRead.status == 'ERROR' || groupRead.status == 'INSUFFICIENT_PERMISSION') {
                vCtx.result.status = groupRead.status;
                vCtx.result.statusDetail = 'Tie-group consistency check failed at ' + tieTs + ': ' + groupRead.statusDetail;
                vCtx.result.isComplete = false;
                vCtx.result.hasMore = false;
                vCtx.result.tieConsistencyVerified = false;
                return false;
            }
            if (groupRead.hasMore == true || groupRead.isComplete != true) {
                markTieUncertainty(
                    vCtx.result,
                    'Full-page tie group ' + tieTs + ' exceeded reconciliation page cap; window marked incomplete.'
                );
                return false;
            }
            Map<String, Integer> currentMultiset = DigitalWalletTelemetryHelper.buildRowMultiset(groupRead.rows);
            if (DigitalWalletTelemetryHelper.multisetsEqual(previousMultiset, currentMultiset)) {
                return true;
            }
            DigitalWalletTelemetryHelper.replaceTimestampRows(tieTs, groupRead.rows, vCtx.state, vCtx.result);
            previousMultiset = currentMultiset;
        }
        markTieUncertainty(
            vCtx.result,
            'Concurrent mutation persisted across full-page tie timestamp ' + tieTs
                + '; window marked incomplete to prevent phantom totals or false enforcement.'
        );
        return false;
    }

    private TelemetryResult readExactTimestampGroup(
        String tieTs,
        TelemetryQueryOptions baseOpts,
        Integer maxBatches
    ) {
        TelemetryQueryOptions tieOpts = new TelemetryQueryOptions();
        tieOpts.startDate = baseOpts.startDate;
        tieOpts.endDate = baseOpts.endDate;
        tieOpts.botApiNameFilter = baseOpts.botApiNameFilter;
        tieOpts.orgIdFilter = baseOpts.orgIdFilter;
        tieOpts.dataSpace = baseOpts.dataSpace;
        tieOpts.pageSize = baseOpts.pageSize;
        tieOpts.maxPages = baseOpts.maxPages;
        tieOpts.schemaMapping = baseOpts.schemaMapping;
        tieOpts.cursorToken = tieTs;
        tieOpts.snapshotCutoffUtc = tieTs;
        tieOpts.verifyTieGroupConsistency = false;

        TelemetryResult groupResult = new TelemetryResult();
        DigitalWalletTelemetryHelper.PaginationState groupState = initPaginationState(tieOpts);
        Integer safeBatches = Math.max(1, maxBatches == null ? 1 : maxBatches);
        for (Integer b = 0; b < safeBatches; b++) {
            tieOpts.cursorToken = tieTs;
            tieOpts.offset = groupState.intraTsOffset;
            fetchPages(tieOpts, groupState, groupResult);
            if (groupResult.status == 'ERROR' || groupResult.status == 'INSUFFICIENT_PERMISSION'
                || groupResult.hasMore != true) {
                break;
            }
        }
        return groupResult;
    }

    private static void markTieUncertainty(TelemetryResult result, String detail) {
        result.status = 'PARTIAL_TRUNCATED';
        result.isComplete = false;
        result.hasMore = true;
        result.tieConsistencyVerified = false;
        result.statusDetail = detail;
    }

    private List<Map<String, Object>> executePageQuery(
        String ansiSql,
        TelemetryQueryOptions opts,
        TelemetryResult result
    ) {
        Map<String, Object> bindMetadata = new Map<String, Object>{
            'startDate' => String.valueOf(opts.startDate),
            'endDate' => String.valueOf(opts.endDate),
            'botApiNameFilter' => opts.botApiNameFilter,
            'orgIdFilter' => opts.orgIdFilter,
            'dataSpace' => String.isBlank(opts.dataSpace) ? 'default' : opts.dataSpace
        };
        try {
            List<Map<String, Object>> rows = this.sqlGateway.executeDataCloudSql(ansiSql, bindMetadata);
            if (this.sqlGateway instanceof DefaultSqlQueryGateway) {
                DefaultSqlQueryGateway prodGw = (DefaultSqlQueryGateway) this.sqlGateway;
                if (prodGw.lastQueryStatus == 'ERROR' || prodGw.lastQueryStatus == 'INSUFFICIENT_PERMISSION') {
                    result.status = prodGw.lastQueryStatus;
                    result.statusDetail = prodGw.lastQueryError;
                }
            }
            return rows == null ? new List<Map<String, Object>>() : rows;
        } catch (DefaultSqlQueryGateway.SqlSecurityException secEx) {
            throw secEx;
        } catch (Exception ex) {
            result.status = DefaultSqlQueryGateway.classifyMessageStatus(ex.getMessage());
            result.statusDetail = String.valueOf(ex.getMessage()).left(240);
            return new List<Map<String, Object>>();
        }
    }
}

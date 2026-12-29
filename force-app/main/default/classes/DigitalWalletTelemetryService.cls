/**
 * @description Layer 3 Forensic Telemetry Service (0 extra Flex Credits).
 *              Queries TenantEnrichedUsageEvent__dll through an injectable ISqlQueryGateway
 *              backed by Salesforce native 'sfsqlquery' action, and fetches Digital Wallet
 *              consumption cards via Invocable.Action.createStandardAction('computeConsumption').
 *              100% On-Platform Zero-Egress: zero external callouts, zero Data Kit dependency.
 */
public with sharing class DigitalWalletTelemetryService {

    public static final Decimal DEFAULT_ANOMALY_MULTIPLIER = 3.0;
    public static final Decimal STANDARD_USD_PER_CREDIT = 0.005;

    private final ISqlQueryGateway sqlGateway;

    /**
     * @description Normalized row returned from TenantEnrichedUsageEvent__dll forensic queries.
     */
    public class TelemetryUsageRow {
        /**
         * @description UTC event date formatted YYYY-MM-DD.
         */
        @AuraEnabled public String eventDate { get; set; }
        /**
         * @description API name of the metered Agentforce bot or Data 360 resource.
         */
        @AuraEnabled public String resourceApiName { get; set; }
        /**
         * @description Action classification metered for this telemetry bucket.
         */
        @AuraEnabled public String actionType { get; set; }
        /**
         * @description Department cost center code attributed to this consumption row.
         */
        @AuraEnabled public String departmentCostCenter { get; set; }
        /**
         * @description Billing usage category (e.g., AGENTFORCE_FLEX or CXI_DATA360).
         */
        @AuraEnabled public String usageCategory { get; set; }
        /**
         * @description Execution environment classification (PRODUCTION or SANDBOX).
         */
        @AuraEnabled public String environmentType { get; set; }
        /**
         * @description Correlation window identifier linking concurrent meter events.
         */
        @AuraEnabled public String correlationKey { get; set; }
        /**
         * @description Aggregated count of executed actions for the telemetry row.
         */
        @AuraEnabled public Decimal actionCount { get; set; }
        /**
         * @description Total Flex Credits consumed in this telemetry bucket.
         */
        @AuraEnabled public Decimal creditsConsumed { get; set; }
        /**
         * @description Effective billed unit price in USD per Flex Credit.
         */
        @AuraEnabled public Decimal billedUnitPriceUsd { get; set; }
        /**
         * @description Indicates whether the metered action triggered a downstream Flow or Apex cascade.
         */
        @AuraEnabled public Boolean triggeredDownstreamFlow { get; set; }

        /**
         * @description Initializes safe zero-consumption defaults for a telemetry usage row.
         */
        public TelemetryUsageRow() {
            this.actionCount = 0;
            this.creditsConsumed = 0;
            this.billedUnitPriceUsd = STANDARD_USD_PER_CREDIT;
            this.triggeredDownstreamFlow = false;
        }
    }

    /**
     * @description Digital Wallet consumption card summary retrieved via computeConsumption.
     */
    public class DigitalWalletCardSnapshot {
        /**
         * @description Indicates whether Digital Wallet computeConsumption returned live entitlement data.
         */
        @AuraEnabled public Boolean available { get; set; }
        /**
         * @description Target consumption card identifier (e.g., FLEX_CREDITS).
         */
        @AuraEnabled public String cardType { get; set; }
        /**
         * @description Total entitled Flex Credits on the consumption card.
         */
        @AuraEnabled public Decimal entitledCredits { get; set; }
        /**
         * @description Total Flex Credits consumed to date on the card.
         */
        @AuraEnabled public Decimal consumedCredits { get; set; }
        /**
         * @description Remaining non-negative Flex Credit balance on the card.
         */
        @AuraEnabled public Decimal remainingCredits { get; set; }
        /**
         * @description Percentage of entitled Flex Credits consumed (0-100+).
         */
        @AuraEnabled public Decimal burnPercentage { get; set; }
        /**
         * @description Estimated USD value of remaining Flex Credits at standard rate.
         */
        @AuraEnabled public Decimal estimatedRemainingUsd { get; set; }
        /**
         * @description Diagnostic or synchronization status message for UI display.
         */
        @AuraEnabled public String statusNote { get; set; }
        /**
         * @description UTC timestamp when the Digital Wallet snapshot was captured.
         */
        @AuraEnabled public Datetime retrievedAt { get; set; }

        /**
         * @description Initializes a safe unavailable snapshot with zero balances.
         */
        public DigitalWalletCardSnapshot() {
            this.available = false;
            this.entitledCredits = 0;
            this.consumedCredits = 0;
            this.remainingCredits = 0;
            this.burnPercentage = 0;
            this.estimatedRemainingUsd = 0;
            this.retrievedAt = Datetime.now();
        }
    }

    /**
     * @description Forensic burn-rate anomaly flagged by Layer 3 analysis.
     */
    public class BurnRateAnomaly {
        /**
         * @description API name of the anomalous bot or metered resource.
         */
        @AuraEnabled public String resourceApiName { get; set; }
        /**
         * @description UTC date of the observed anomaly.
         */
        @AuraEnabled public String eventDate { get; set; }
        /**
         * @description Machine-readable anomaly code (e.g., RUNAWAY_BURN_SPIKE, TRIGGER_10X_CASCADE).
         */
        @AuraEnabled public String anomalyCode { get; set; }
        /**
         * @description Severity tier assigned to the anomaly (HIGH or CRITICAL).
         */
        @AuraEnabled public String severity { get; set; }
        /**
         * @description Observed Flex Credits consumed during the anomalous bucket.
         */
        @AuraEnabled public Decimal observedCredits { get; set; }
        /**
         * @description Expected baseline Flex Credits used for ratio computation.
         */
        @AuraEnabled public Decimal baselineCredits { get; set; }
        /**
         * @description Multiplier ratio of observed credits divided by baseline credits.
         */
        @AuraEnabled public Decimal spikeRatio { get; set; }
        /**
         * @description Human-readable summary explaining the burn-rate anomaly.
         */
        @AuraEnabled public String description { get; set; }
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
     * @description Queries TenantEnrichedUsageEvent__dll for a validated UTC date range and optional bot filter.
     *              All SQL literals are strictly type-derived (Date -> ISO string, regex-validated identifier)
     *              and checked against DefaultSqlQueryGateway.validateReadOnlyTelemetrySql.
     * @param startDate        Inclusive UTC start date.
     * @param endDate          Inclusive UTC end date.
     * @param botApiNameFilter Optional Bot API Name filter (must pass strict identifier regex).
     * @return List of TelemetryUsageRow items.
     */
    public List<TelemetryUsageRow> getUsageTelemetryFromDlo(
        Date startDate,
        Date endDate,
        String botApiNameFilter
    ) {
        Date safeStart = (startDate == null) ? Date.today().addDays(-30) : startDate;
        Date safeEnd = (endDate == null) ? Date.today() : endDate;
        if (safeEnd < safeStart) {
            Date swap = safeStart;
            safeStart = safeEnd;
            safeEnd = swap;
        }

        String startIso = String.valueOf(safeStart);
        String endIso = String.valueOf(safeEnd);
        String ansiSql = buildTelemetrySql(startIso, endIso, botApiNameFilter);

        Map<String, Object> bindMetadata = new Map<String, Object>{
            'startDate' => startIso,
            'endDate' => endIso,
            'botApiNameFilter' => botApiNameFilter,
            'dataSpace' => 'default'
        };

        List<Map<String, Object>> rawRows = this.sqlGateway.executeDataCloudSql(ansiSql, bindMetadata);
        return DigitalWalletTelemetryHelper.mapUsageRows(rawRows);
    }

    /**
     * @description Retrieves Digital Wallet card consumption summary via native 'computeConsumption' action.
     * @param consumptionCardType Target card type (e.g., 'FLEX_CREDITS', 'DATA_360_CREDITS').
     * @return DigitalWalletCardSnapshot populated with entitled/consumed/remaining credits.
     */
    public DigitalWalletCardSnapshot getDigitalWalletCards(String consumptionCardType) {
        String safeCardType = String.isBlank(consumptionCardType) ? 'FLEX_CREDITS' : consumptionCardType.trim();
        if (!DefaultSqlQueryGateway.isSafeIdentifier(safeCardType)) {
            safeCardType = 'FLEX_CREDITS';
        }
        Map<String, Object> inputs = new Map<String, Object>{
            'consumptionCardType' => safeCardType
        };
        Map<String, Object> outputs = this.sqlGateway.invokeComputeConsumption(inputs);
        return DigitalWalletTelemetryHelper.buildWalletSnapshot(safeCardType, outputs);
    }

    /**
     * @description Detects runaway spikes (>3x baseline) and Flow/Trigger 10x multiplier anomalies.
     * @param rows                  Telemetry usage rows to inspect.
     * @param baselineDailyCredits  Expected daily baseline Flex Credits per agent.
     * @return List of detected BurnRateAnomaly findings.
     */
    public List<BurnRateAnomaly> detectBurnRateAnomalies(
        List<TelemetryUsageRow> rows,
        Decimal baselineDailyCredits
    ) {
        List<BurnRateAnomaly> anomalies = new List<BurnRateAnomaly>();
        if (rows == null || rows.isEmpty()) {
            return anomalies;
        }
        Decimal safeBaseline = (baselineDailyCredits == null || baselineDailyCredits <= 0)
            ? 5000
            : baselineDailyCredits;

        for (TelemetryUsageRow row : rows) {
            if (row != null) {
                inspectRowAnomalies(row, safeBaseline, anomalies);
            }
        }
        return anomalies;
    }

    /**
     * @description Indicates whether the underlying Data 360 DLO is reachable in this org.
     * @return True if TenantEnrichedUsageEvent__dll is accessible.
     */
    public Boolean isDloAvailable() {
        return this.sqlGateway.isTelemetryDloAccessible();
    }

    private static String buildTelemetrySql(String startIso, String endIso, String botApiNameFilter) {
        String whereClause =
            'WHERE EventDate__c >= \'' + startIso + '\' AND EventDate__c <= \'' + endIso + '\'';
        if (String.isNotBlank(botApiNameFilter)) {
            String trimmedFilter = botApiNameFilter.trim();
            if (!DefaultSqlQueryGateway.isSafeIdentifier(trimmedFilter)) {
                throw new DefaultSqlQueryGateway.SqlSecurityException(
                    'Invalid botApiNameFilter format. Only alphanumeric, underscore, and hyphen characters are allowed.'
                );
            }
            whereClause += ' AND ResourceApiName__c = \'' + trimmedFilter + '\'';
        }

        String ansiSql =
            'SELECT EventDate__c, ResourceApiName__c, ActionType__c, CostCenter__c, UsageCategory__c, ' +
            'EnvironmentType__c, CorrelationKey__c, SUM(ActionCount__c) AS TotalActions, ' +
            'SUM(CreditsConsumed__c) AS TotalCredits, MAX(BilledUnitPriceUsd__c) AS UnitPriceUsd, ' +
            'MAX(TriggeredFlowFlag__c) AS TriggeredFlow ' +
            'FROM TenantEnrichedUsageEvent__dll ' +
            whereClause + ' ' +
            'GROUP BY EventDate__c, ResourceApiName__c, ActionType__c, CostCenter__c, UsageCategory__c, ' +
            'EnvironmentType__c, CorrelationKey__c ' +
            'ORDER BY EventDate__c DESC LIMIT 2000';

        DefaultSqlQueryGateway.validateReadOnlyTelemetrySql(ansiSql);
        return ansiSql;
    }

    private static void inspectRowAnomalies(
        TelemetryUsageRow row,
        Decimal safeBaseline,
        List<BurnRateAnomaly> anomalies
    ) {
        Decimal observed = row.creditsConsumed == null ? 0 : row.creditsConsumed;
        Decimal ratio = (observed / safeBaseline).setScale(2);

        if (ratio >= DEFAULT_ANOMALY_MULTIPLIER) {
            BurnRateAnomaly spike = new BurnRateAnomaly();
            spike.resourceApiName = row.resourceApiName;
            spike.eventDate = row.eventDate;
            spike.anomalyCode = 'RUNAWAY_BURN_SPIKE';
            spike.severity = (ratio >= 6.0) ? 'CRITICAL' : 'HIGH';
            spike.observedCredits = observed;
            spike.baselineCredits = safeBaseline;
            spike.spikeRatio = ratio;
            spike.description = 'Observed ' + observed.setScale(0) + ' Flex Credits (' + ratio
                + 'x daily baseline of ' + safeBaseline.setScale(0) + ').';
            anomalies.add(spike);
        }

        if (row.triggeredDownstreamFlow == true
            && row.actionCount != null
            && row.actionCount > 0
            && (observed / row.actionCount) >= 18) {
            BurnRateAnomaly trap = new BurnRateAnomaly();
            trap.resourceApiName = row.resourceApiName;
            trap.eventDate = row.eventDate;
            trap.anomalyCode = 'TRIGGER_10X_CASCADE';
            trap.severity = 'HIGH';
            trap.observedCredits = observed;
            trap.baselineCredits = row.actionCount * 2;
            trap.spikeRatio = (observed / (row.actionCount * 2)).setScale(2);
            trap.description = 'Downstream Flow/Apex trigger cascade escalated simple actions to '
                + (observed / row.actionCount).setScale(1) + ' credits/action (10x billing trap).';
            anomalies.add(trap);
        }
    }
}

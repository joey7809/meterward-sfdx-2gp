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
        @AuraEnabled public String eventDate { get; set; }
        @AuraEnabled public String resourceApiName { get; set; }
        @AuraEnabled public String actionType { get; set; }
        @AuraEnabled public String departmentCostCenter { get; set; }
        @AuraEnabled public String usageCategory { get; set; }
        @AuraEnabled public String environmentType { get; set; }
        @AuraEnabled public String correlationKey { get; set; }
        @AuraEnabled public Decimal actionCount { get; set; }
        @AuraEnabled public Decimal creditsConsumed { get; set; }
        @AuraEnabled public Decimal billedUnitPriceUsd { get; set; }
        @AuraEnabled public Boolean triggeredDownstreamFlow { get; set; }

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
        @AuraEnabled public Boolean available { get; set; }
        @AuraEnabled public String cardType { get; set; }
        @AuraEnabled public Decimal entitledCredits { get; set; }
        @AuraEnabled public Decimal consumedCredits { get; set; }
        @AuraEnabled public Decimal remainingCredits { get; set; }
        @AuraEnabled public Decimal burnPercentage { get; set; }
        @AuraEnabled public Decimal estimatedRemainingUsd { get; set; }
        @AuraEnabled public String statusNote { get; set; }
        @AuraEnabled public Datetime retrievedAt { get; set; }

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
        @AuraEnabled public String resourceApiName { get; set; }
        @AuraEnabled public String eventDate { get; set; }
        @AuraEnabled public String anomalyCode { get; set; }
        @AuraEnabled public String severity { get; set; }
        @AuraEnabled public Decimal observedCredits { get; set; }
        @AuraEnabled public Decimal baselineCredits { get; set; }
        @AuraEnabled public Decimal spikeRatio { get; set; }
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

        // Strict ISO YYYY-MM-DD formatting directly from Date primitives (zero injection surface)
        String startIso = String.valueOf(safeStart);
        String endIso = String.valueOf(safeEnd);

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

        Map<String, Object> bindMetadata = new Map<String, Object>{
            'startDate' => startIso,
            'endDate' => endIso,
            'botApiNameFilter' => botApiNameFilter,
            'dataSpace' => 'default'
        };

        List<Map<String, Object>> rawRows = this.sqlGateway.executeDataCloudSql(ansiSql, bindMetadata);
        List<TelemetryUsageRow> results = new List<TelemetryUsageRow>();
        if (rawRows == null) {
            return results;
        }

        for (Map<String, Object> raw : rawRows) {
            if (raw == null || raw.isEmpty()) {
                continue;
            }
            TelemetryUsageRow row = new TelemetryUsageRow();
            row.eventDate = readString(raw, new List<String>{ 'EventDate__c', 'eventDate' });
            row.resourceApiName = readString(raw, new List<String>{ 'ResourceApiName__c', 'resourceApiName' });
            row.actionType = readString(raw, new List<String>{ 'ActionType__c', 'actionType' });
            row.departmentCostCenter = readString(raw, new List<String>{ 'CostCenter__c', 'departmentCostCenter' });
            row.usageCategory = readString(raw, new List<String>{ 'UsageCategory__c', 'usageCategory' });
            row.environmentType = readString(raw, new List<String>{ 'EnvironmentType__c', 'environmentType' });
            row.correlationKey = readString(raw, new List<String>{ 'CorrelationKey__c', 'correlationKey' });
            row.actionCount = readDecimal(raw, new List<String>{ 'TotalActions', 'actionCount' }, 0);
            row.creditsConsumed = readDecimal(raw, new List<String>{ 'TotalCredits', 'creditsConsumed' }, 0);
            row.billedUnitPriceUsd = readDecimal(raw, new List<String>{ 'UnitPriceUsd', 'billedUnitPriceUsd' }, STANDARD_USD_PER_CREDIT);
            row.triggeredDownstreamFlow = readBoolean(raw, new List<String>{ 'TriggeredFlow', 'triggeredDownstreamFlow' });
            results.add(row);
        }

        return results;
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

        DigitalWalletCardSnapshot snapshot = new DigitalWalletCardSnapshot();
        snapshot.cardType = safeCardType;
        snapshot.retrievedAt = Datetime.now();

        if (outputs == null || outputs.isEmpty()) {
            snapshot.available = false;
            snapshot.statusNote = 'No output returned from standard computeConsumption action.';
            return snapshot;
        }

        snapshot.available = readBoolean(outputs, new List<String>{ 'available' });
        snapshot.entitledCredits = readDecimal(outputs, new List<String>{ 'entitledCredits', 'totalEntitlement' }, 0);
        snapshot.consumedCredits = readDecimal(outputs, new List<String>{ 'consumedCredits', 'totalConsumption' }, 0);
        snapshot.remainingCredits = Math.max(0, snapshot.entitledCredits - snapshot.consumedCredits);
        snapshot.burnPercentage = (snapshot.entitledCredits > 0)
            ? ((snapshot.consumedCredits / snapshot.entitledCredits) * 100).setScale(2)
            : 0;
        snapshot.estimatedRemainingUsd = (snapshot.remainingCredits * STANDARD_USD_PER_CREDIT).setScale(2);
        snapshot.statusNote = readString(outputs, new List<String>{ 'reason', 'statusNote' });
        if (String.isBlank(snapshot.statusNote)) {
            snapshot.statusNote = snapshot.available
                ? 'Digital Wallet telemetry synchronized (0 extra Flex Credits).'
                : 'Digital Wallet action unavailable; operating on Layer 1/Audit Log telemetry.';
        }

        return snapshot;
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
            if (row == null) {
                continue;
            }
            Decimal observed = row.creditsConsumed == null ? 0 : row.creditsConsumed;
            Decimal ratio = (safeBaseline > 0) ? (observed / safeBaseline).setScale(2) : 0;

            if (ratio >= DEFAULT_ANOMALY_MULTIPLIER) {
                BurnRateAnomaly spike = new BurnRateAnomaly();
                spike.resourceApiName = row.resourceApiName;
                spike.eventDate = row.eventDate;
                spike.anomalyCode = 'RUNAWAY_BURN_SPIKE';
                spike.severity = (ratio >= 6.0) ? 'CRITICAL' : 'HIGH';
                spike.observedCredits = observed;
                spike.baselineCredits = safeBaseline;
                spike.spikeRatio = ratio;
                spike.description = 'Observed ' + observed.setScale(0) + ' Flex Credits (' + ratio + 'x daily baseline of ' + safeBaseline.setScale(0) + ').';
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
        return anomalies;
    }

    /**
     * @description Indicates whether the underlying Data 360 DLO is reachable in this org.
     * @return True if TenantEnrichedUsageEvent__dll is accessible.
     */
    public Boolean isDloAvailable() {
        return this.sqlGateway.isTelemetryDloAccessible();
    }

    private static String readString(Map<String, Object> source, List<String> keys) {
        for (String key : keys) {
            if (source.containsKey(key) && source.get(key) != null) {
                return String.valueOf(source.get(key));
            }
        }
        return null;
    }

    private static Decimal readDecimal(Map<String, Object> source, List<String> keys, Decimal fallback) {
        for (String key : keys) {
            if (source.containsKey(key) && source.get(key) != null) {
                try {
                    return Decimal.valueOf(String.valueOf(source.get(key)));
                } catch (Exception ex) {
                    return fallback;
                }
            }
        }
        return fallback;
    }

    private static Boolean readBoolean(Map<String, Object> source, List<String> keys) {
        for (String key : keys) {
            if (source.containsKey(key) && source.get(key) != null) {
                Object val = source.get(key);
                if (val instanceof Boolean) {
                    return (Boolean) val;
                }
                String strVal = String.valueOf(val).trim().toLowerCase();
                return (strVal == 'true' || strVal == '1' || strVal == 'yes');
            }
        }
        return false;
    }
}

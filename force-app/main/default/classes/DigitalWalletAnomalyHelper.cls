/**
 * @description Aggregation and anomaly detection helper for DigitalWalletTelemetryService and
 *              FinOpsWatchdogHelper. Aggregates metered telemetry rows per
 *              (orgId, environmentType, resourceApiName, utcDay) before evaluating baseline burn
 *              spikes, policy daily caps, and downstream trigger cascade ratios.
 */
public with sharing class DigitalWalletAnomalyHelper {

    /**
     * @description Aggregated daily consumption bucket keyed by (orgId, environment, bot, utcDay).
     */
    public class DailyBucket {
        public String orgId;
        public String environmentType;
        public String resourceApiName;
        public String eventDate;
        public Decimal totalCredits = 0;
        public Decimal totalActions = 0;
        public Boolean triggeredFlow = false;
    }

    /**
     * @description Aggregates rows per (orgId, environment, bot, utcDay) with optional strict org filtering.
     * @param rows          Normalized TelemetryUsageRow items.
     * @param requiredOrgId Optional Salesforce Organization Id; when non-blank, foreign org rows are skipped.
     * @return Map of composite bucket keys to aggregated DailyBucket summaries.
     */
    public static Map<String, DailyBucket> aggregateByOrgEnvBotDay(
        List<DigitalWalletTelemetryService.TelemetryUsageRow> rows,
        String requiredOrgId
    ) {
        Map<String, DailyBucket> buckets = new Map<String, DailyBucket>();
        if (rows == null) {
            return buckets;
        }
        for (DigitalWalletTelemetryService.TelemetryUsageRow row : rows) {
            if (row != null && matchesOrgFilter(row.orgId, requiredOrgId)) {
                accumulateRow(buckets, row, requiredOrgId);
            }
        }
        return buckets;
    }

    /**
     * @description Evaluates aggregated daily buckets against a baseline threshold and 10x cascade ratio.
     * @param rows                 Normalized TelemetryUsageRow items.
     * @param baselineDailyCredits Expected daily baseline Flex Credits per agent.
     * @return List of detected BurnRateAnomaly findings.
     */
    public static List<DigitalWalletTelemetryService.BurnRateAnomaly> detectAnomalies(
        List<DigitalWalletTelemetryService.TelemetryUsageRow> rows,
        Decimal baselineDailyCredits
    ) {
        List<DigitalWalletTelemetryService.BurnRateAnomaly> anomalies =
            new List<DigitalWalletTelemetryService.BurnRateAnomaly>();
        Decimal safeBaseline = (baselineDailyCredits == null || baselineDailyCredits <= 0) ? 5000 : baselineDailyCredits;
        for (DailyBucket bucket : aggregateByOrgEnvBotDay(rows, null).values()) {
            DigitalWalletTelemetryService.BurnRateAnomaly spike = buildWatchdogAnomaly(bucket, 0, safeBaseline);
            if (spike != null) {
                anomalies.add(spike);
            }
            appendCascadeAnomaly(bucket, anomalies);
        }
        return anomalies;
    }

    /**
     * @description Evaluates org-filtered aggregated buckets against both policy daily caps and baseline spikes.
     * @param buckets         Aggregated DailyBucket list for the current org.
     * @param activePolicies  Map of lowercased bot API names to active FinOps_Budget_Policy__mdt rows.
     * @param baselineCredits Fallback daily baseline credits for unwrapped bots.
     * @return List of detected BurnRateAnomaly findings.
     */
    public static List<DigitalWalletTelemetryService.BurnRateAnomaly> evaluateWatchdogBuckets(
        List<DailyBucket> buckets,
        Map<String, FinOps_Budget_Policy__mdt> activePolicies,
        Decimal baselineCredits
    ) {
        Decimal safeBaseline = (baselineCredits == null || baselineCredits <= 0) ? 5000 : baselineCredits;
        List<DigitalWalletTelemetryService.BurnRateAnomaly> findings =
            new List<DigitalWalletTelemetryService.BurnRateAnomaly>();
        for (DailyBucket bucket : buckets) {
            FinOps_Budget_Policy__mdt policy = activePolicies.get(bucket.resourceApiName.toLowerCase());
            Decimal cap = (policy == null || policy.Daily_Credit_Cap__c == null) ? 0 : policy.Daily_Credit_Cap__c;
            DigitalWalletTelemetryService.BurnRateAnomaly hit = buildWatchdogAnomaly(bucket, cap, safeBaseline);
            if (hit != null) {
                findings.add(hit);
            }
        }
        return findings;
    }

    /**
     * @description Checks whether a row's orgId belongs to the target Salesforce org (15-char normalized).
     * @param rowOrgId      Organization Id on the telemetry row.
     * @param requiredOrgId Current Salesforce Organization Id (blank disables filtering).
     * @return True when row belongs to requiredOrgId or filter is omitted.
     */
    public static Boolean matchesOrgFilter(String rowOrgId, String requiredOrgId) {
        if (String.isBlank(requiredOrgId) || String.isBlank(rowOrgId)) {
            return true;
        }
        return rowOrgId.trim().left(15).equalsIgnoreCase(requiredOrgId.trim().left(15));
    }

    private static void accumulateRow(
        Map<String, DailyBucket> buckets,
        DigitalWalletTelemetryService.TelemetryUsageRow row,
        String requiredOrgId
    ) {
        String orgPart = orDefault(row.orgId, orDefault(requiredOrgId, 'CURRENT_ORG'));
        String envPart = orDefault(row.environmentType, 'PRODUCTION').toUpperCase();
        String botPart = orDefault(row.resourceApiName, 'UNWRAPPED_AGENT');
        String dayPart = orDefault(row.eventDate, String.valueOf(Date.today()));
        String key = orgPart.left(15).toLowerCase() + '|' + envPart + '|' + botPart.toLowerCase() + '|' + dayPart;

        DailyBucket b = buckets.get(key);
        if (b == null) {
            b = new DailyBucket();
            b.orgId = orgPart;
            b.environmentType = envPart;
            b.resourceApiName = botPart;
            b.eventDate = dayPart;
            buckets.put(key, b);
        }
        if (row.creditsConsumed != null) {
            b.totalCredits += row.creditsConsumed;
        }
        if (row.actionCount != null) {
            b.totalActions += row.actionCount;
        }
        if (row.triggeredDownstreamFlow == true) {
            b.triggeredFlow = true;
        }
    }

    private static void appendCascadeAnomaly(
        DailyBucket bucket,
        List<DigitalWalletTelemetryService.BurnRateAnomaly> anomalies
    ) {
        if (!bucket.triggeredFlow || bucket.totalActions <= 0 || (bucket.totalCredits / bucket.totalActions) < 18) {
            return;
        }
        DigitalWalletTelemetryService.BurnRateAnomaly trap = new DigitalWalletTelemetryService.BurnRateAnomaly();
        trap.orgId = bucket.orgId;
        trap.environmentType = bucket.environmentType;
        trap.resourceApiName = bucket.resourceApiName;
        trap.eventDate = bucket.eventDate;
        trap.observedCredits = bucket.totalCredits;
        trap.anomalyCode = 'TRIGGER_10X_CASCADE';
        trap.severity = 'HIGH';
        trap.baselineCredits = bucket.totalActions * 2;
        trap.spikeRatio = (bucket.totalCredits / trap.baselineCredits).setScale(2);
        trap.description = 'Downstream Flow/Apex trigger cascade escalated actions to '
            + (bucket.totalCredits / bucket.totalActions).setScale(1) + ' credits/action.';
        anomalies.add(trap);
    }

    private static DigitalWalletTelemetryService.BurnRateAnomaly buildWatchdogAnomaly(
        DailyBucket bucket,
        Decimal dailyCap,
        Decimal safeBaseline
    ) {
        Boolean capBreached = (dailyCap > 0 && bucket.totalCredits > dailyCap);
        Decimal ratio = (bucket.totalCredits / safeBaseline).setScale(2);
        if (!capBreached && ratio < DigitalWalletTelemetryService.DEFAULT_ANOMALY_MULTIPLIER) {
            return null;
        }
        Decimal threshold = capBreached ? dailyCap : safeBaseline;
        DigitalWalletTelemetryService.BurnRateAnomaly anomaly = new DigitalWalletTelemetryService.BurnRateAnomaly();
        anomaly.orgId = bucket.orgId;
        anomaly.environmentType = bucket.environmentType;
        anomaly.resourceApiName = bucket.resourceApiName;
        anomaly.eventDate = bucket.eventDate;
        anomaly.observedCredits = bucket.totalCredits;
        anomaly.anomalyCode = capBreached ? 'DAILY_CAP_AGGREGATED_BREACH' : 'RUNAWAY_BURN_SPIKE';
        anomaly.severity = (capBreached || ratio >= 6.0) ? 'CRITICAL' : 'HIGH';
        anomaly.baselineCredits = threshold;
        anomaly.spikeRatio = (bucket.totalCredits / threshold).setScale(2);
        anomaly.description = 'Aggregated ' + bucket.totalCredits.setScale(0) + ' Flex Credits on '
            + bucket.eventDate + ' (threshold: ' + threshold.setScale(0) + ').';
        return anomaly;
    }

    private static String orDefault(String raw, String fallback) {
        return String.isBlank(raw) ? fallback : raw.trim();
    }
}

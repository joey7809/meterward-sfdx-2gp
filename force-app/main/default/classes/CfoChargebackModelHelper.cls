/**
 * @description Supporting helper for CfoChargebackQueueable handling Salesforce contract
 *              model evaluation, idempotent FinOps_Chargeback_Snapshot__c upsert under USER_MODE,
 *              and OWASP-safe FOCUS 1.0 CSV generation.
 */
public with sharing class CfoChargebackModelHelper {

    private static final Set<String> CSV_FORMULA_PREFIXES = new Set<String>{
        '=', '+', '-', '@', '\t'
    };

    private static final String FOCUS_CSV_HEADER =
        'BillingPeriodStart,ChargeCategory,SubAccountName,BusinessUnit,ResourceName,'
        + 'ConsumedQuantity,ConsumedUnit,BilledCost,BudgetUSD,VarianceUSD,BillingCurrency,'
        + 'ContractRecommendation,FlexAnnualUSD,ProfileAnnualUSD,AELAFloorUSD';

    /**
     * @description Evaluates annual cost across Flex Credits PayGo, Flex Commit Pack,
     *              Profile Pricing (UE+ per-seat), and AELA Enterprise thresholds.
     * @param projectedAnnualCredits Projected annual Flex Credits volume.
     * @param activeSeats            Estimated active seats using Agentforce.
     * @return ContractComparison with lowest-cost contractual recommendation and savings.
     */
    public static CfoChargebackQueueable.ContractComparison evaluateContractModels(
        Decimal projectedAnnualCredits,
        Integer activeSeats
    ) {
        Decimal safeCredits = projectedAnnualCredits == null ? 0 : Math.max(0, projectedAnnualCredits);
        Integer safeSeats = (activeSeats == null || activeSeats <= 0)
            ? CfoChargebackQueueable.DEFAULT_ESTIMATED_SEATS
            : activeSeats;

        CfoChargebackQueueable.ContractComparison comp = new CfoChargebackQueueable.ContractComparison();
        comp.flexPayGoAnnualUsd = (safeCredits * CfoChargebackQueueable.PAYGO_USD_PER_CREDIT).setScale(2);
        comp.flexCommitAnnualUsd = (safeCredits >= CfoChargebackQueueable.COMMIT_PACK_ANNUAL_CREDIT_THRESHOLD)
            ? (comp.flexPayGoAnnualUsd * CfoChargebackQueueable.COMMIT_PACK_DISCOUNT_RATE).setScale(2)
            : comp.flexPayGoAnnualUsd;
        comp.profilePricingAnnualUsd =
            (Decimal.valueOf(safeSeats) * CfoChargebackQueueable.PROFILE_PRICING_ANNUAL_PER_SEAT_USD).setScale(2);
        comp.aelaThresholdAnnualUsd = CfoChargebackQueueable.AELA_ENTERPRISE_ANNUAL_FLOOR_USD;

        applyBestModelRecommendation(comp);
        return comp;
    }

    /**
     * @description Builds FinOps_Chargeback_Snapshot__c records from aggregated cost-center rollups.
     * @param snapshotPeriod     Billing period in YYYY-MM format.
     * @param licensedAgentSeats Estimated licensed Agentforce seats for contract comparison.
     * @param rollups            Aggregated cost-center rollups.
     * @return List of FinOps_Chargeback_Snapshot__c records prepared for external-id upsert.
     */
    public static List<FinOps_Chargeback_Snapshot__c> buildSnapshots(
        String snapshotPeriod,
        Integer licensedAgentSeats,
        List<CfoChargebackRollupHelper.CostCenterRollup> rollups
    ) {
        List<FinOps_Chargeback_Snapshot__c> snapshots = new List<FinOps_Chargeback_Snapshot__c>();
        Datetime generatedNow = Datetime.now();

        for (CfoChargebackRollupHelper.CostCenterRollup agg : rollups) {
            CfoChargebackQueueable.ContractComparison comparison =
                evaluateContractModels(agg.totalCredits * 12, licensedAgentSeats);
            Decimal allocatedUsd = agg.totalCostUsd.setScale(2);
            Decimal budgetUsd = agg.monthlyBudgetUsd.setScale(2);
            Decimal varianceUsd = (allocatedUsd - budgetUsd).setScale(2);
            String exportKey = (snapshotPeriod + '|' + agg.costCenter + '|' + agg.botApiName).left(120);

            snapshots.add(new FinOps_Chargeback_Snapshot__c(
                Snapshot_Period__c = snapshotPeriod,
                Department_Cost_Center__c = agg.costCenter.left(80),
                Business_Unit__c = agg.businessUnit.left(80),
                Bot_Api_Name__c = agg.botApiName.left(80),
                Total_Actions__c = agg.totalActions.setScale(0),
                Total_Flex_Credits__c = agg.totalCredits.setScale(4),
                Allocated_Cost_USD__c = allocatedUsd,
                Budget_USD__c = budgetUsd,
                Variance_USD__c = varianceUsd,
                Flex_Model_Projected_Annual_USD__c = comparison.flexPayGoAnnualUsd,
                Profile_Pricing_Annual_USD__c = comparison.profilePricingAnnualUsd,
                AELA_Threshold_Annual_USD__c = comparison.aelaThresholdAnnualUsd,
                Recommended_Contract_Model__c = comparison.recommendedModel,
                Focus_Export_Key__c = exportKey,
                Generated_At__c = generatedNow
            ));
        }
        return snapshots;
    }

    /**
     * @description Upserts FinOps_Chargeback_Snapshot__c records using Focus_Export_Key__c under USER_MODE.
     * @param snapshots Prepared chargeback snapshot records.
     */
    public static void upsertSnapshots(List<FinOps_Chargeback_Snapshot__c> snapshots) {
        if (snapshots == null
            || snapshots.isEmpty()
            || !Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isCreateable()
            || !Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isUpdateable()) {
            return;
        }
        SObjectAccessDecision upsertDecision = Security.stripInaccessible(
            AccessType.UPSERTABLE,
            snapshots
        );
        List<FinOps_Chargeback_Snapshot__c> cleanSnapshots = new List<FinOps_Chargeback_Snapshot__c>();
        for (SObject sobj : upsertDecision.getRecords()) {
            cleanSnapshots.add((FinOps_Chargeback_Snapshot__c) sobj);
        }
        Database.upsert(
            cleanSnapshots,
            FinOps_Chargeback_Snapshot__c.Focus_Export_Key__c,
            false,
            AccessLevel.USER_MODE
        );
    }

    /**
     * @description Generates a FinOps FOCUS 1.0 / NetSuite / SAP GL compatible CSV string
     *              with OWASP CSV Formula Injection neutralization.
     * @param snapshots List of FinOps_Chargeback_Snapshot__c records.
     * @return RFC 4180 compliant, formula-safe CSV text.
     */
    public static String generateFocusCsv(List<FinOps_Chargeback_Snapshot__c> snapshots) {
        List<String> lines = new List<String>{ FOCUS_CSV_HEADER };
        if (snapshots == null) {
            return String.join(lines, '\n');
        }
        for (FinOps_Chargeback_Snapshot__c snap : snapshots) {
            lines.add(formatCsvRow(snap));
        }
        return String.join(lines, '\n');
    }

    /**
     * @description Neutralizes CSV formula injection (=, +, -, @, tab, CR) and applies RFC 4180 quoting.
     * @param rawCell Untrusted cell value.
     * @return Safe CSV cell token.
     */
    public static String escapeCsvCell(String rawCell) {
        if (String.isBlank(rawCell)) {
            return '""';
        }
        String sanitized = rawCell.replace('\r', ' ').replace('\n', ' ');
        if (CSV_FORMULA_PREFIXES.contains(sanitized.substring(0, 1))) {
            sanitized = '\'' + sanitized;
        }
        return '"' + sanitized.replace('"', '""') + '"';
    }

    private static void applyBestModelRecommendation(CfoChargebackQueueable.ContractComparison comp) {
        Decimal bestCost = comp.flexPayGoAnnualUsd;
        String bestModel = 'FLEX_CREDITS_PAYGO';

        if (comp.flexCommitAnnualUsd < bestCost) {
            bestCost = comp.flexCommitAnnualUsd;
            bestModel = 'FLEX_COMMIT_PACK';
        }
        if (comp.profilePricingAnnualUsd < bestCost) {
            bestCost = comp.profilePricingAnnualUsd;
            bestModel = 'PROFILE_PRICING_UE';
        }
        Decimal aelaFloor = CfoChargebackQueueable.AELA_ENTERPRISE_ANNUAL_FLOOR_USD;
        if (comp.flexPayGoAnnualUsd >= aelaFloor && aelaFloor < bestCost) {
            bestCost = aelaFloor;
            bestModel = 'AELA_ENTERPRISE';
        }

        comp.recommendedModel = bestModel;
        comp.estimatedAnnualSavingsUsd = Math.max(0, comp.flexPayGoAnnualUsd - bestCost).setScale(2);
    }

    private static String formatCsvRow(FinOps_Chargeback_Snapshot__c snap) {
        List<String> cols = new List<String>{
            escapeCsvCell(snap.Snapshot_Period__c + '-01'),
            escapeCsvCell('Usage'),
            escapeCsvCell(snap.Department_Cost_Center__c),
            escapeCsvCell(snap.Business_Unit__c),
            escapeCsvCell(snap.Bot_Api_Name__c),
            formatNumber(snap.Total_Flex_Credits__c, 4),
            escapeCsvCell('FlexCredits'),
            formatNumber(snap.Allocated_Cost_USD__c, 2),
            formatNumber(snap.Budget_USD__c, 2),
            formatNumber(snap.Variance_USD__c, 2),
            escapeCsvCell('USD'),
            escapeCsvCell(snap.Recommended_Contract_Model__c),
            formatNumber(snap.Flex_Model_Projected_Annual_USD__c, 2),
            formatNumber(snap.Profile_Pricing_Annual_USD__c, 2),
            formatNumber(snap.AELA_Threshold_Annual_USD__c, 2)
        };
        return String.join(cols, ',');
    }

    private static String formatNumber(Decimal val, Integer scaleSize) {
        return val == null ? '0' : String.valueOf(val.setScale(scaleSize));
    }
}

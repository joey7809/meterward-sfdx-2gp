/**
 * @description Supporting helper for CfoChargebackQueueable handling illustrative Salesforce
 *              contract model comparison using configurable ModelAssumptions (MW-18),
 *              idempotent FinOps_Chargeback_Snapshot__c upsert under USER_MODE, and
 *              OWASP-safe FOCUS 1.0 aligned Estimated Allocation CSV generation (MW-19).
 */
public with sharing class CfoChargebackModelHelper {

    public static final String EXPORT_DISCLAIMER =
        'Estimated Allocation CSV (FOCUS-Aligned — Reconcile Against Invoice Before ERP Import)';

    public static final String ILLUSTRATIVE_BASIS = 'ILLUSTRATIVE_ESTIMATE';

    private static final Set<String> CSV_FORMULA_PREFIXES = new Set<String>{
        '=', '+', '-', '@', '\t'
    };

    private static final String FOCUS_CSV_HEADER =
        'BillingPeriodStart,BillingPeriodEnd,ChargeCategory,SubAccountName,BusinessUnit,'
        + 'ResourceName,ConsumedQuantity,ConsumedUnit,BilledCost,BudgetUSD,VarianceUSD,'
        + 'BillingCurrency,ContractRecommendation,FlexAnnualUSD,ProfileAnnualUSD,AELAFloorUSD';

    /**
     * @description Evaluates illustrative annual cost across Flex Credits PayGo, Flex Commit Pack,
     *              Profile Pricing (UE+ per-seat), and AELA Enterprise thresholds using default assumptions.
     * @param projectedAnnualCredits Projected annual Flex Credits volume.
     * @param activeSeats            Estimated active seats using Agentforce.
     * @return ContractComparison tagged ILLUSTRATIVE_ESTIMATE with recommendation and savings.
     */
    public static CfoChargebackQueueable.ContractComparison evaluateContractModels(
        Decimal projectedAnnualCredits,
        Integer activeSeats
    ) {
        CfoChargebackQueueable.ModelAssumptions defaults = new CfoChargebackQueueable.ModelAssumptions();
        defaults.activeSeats = positiveDecOr(activeSeats, defaults.activeSeats).intValue();
        return evaluateContractModels(projectedAnnualCredits, defaults);
    }

    /**
     * @description Evaluates illustrative annual cost across commercial models using caller-supplied
     *              configurable ModelAssumptions (discount %, seat rate, seat count, AELA floor).
     * @param projectedAnnualCredits Projected annual Flex Credits volume.
     * @param assumptions            Configurable modeling assumptions (falls back to defaults if null).
     * @return ContractComparison tagged ILLUSTRATIVE_ESTIMATE with transparent assumption summary.
     */
    public static CfoChargebackQueueable.ContractComparison evaluateContractModels(
        Decimal projectedAnnualCredits,
        CfoChargebackQueueable.ModelAssumptions assumptions
    ) {
        CfoChargebackQueueable.ModelAssumptions cfg = normalizeAssumptions(assumptions);
        Decimal safeCredits = projectedAnnualCredits == null ? 0 : Math.max(0, projectedAnnualCredits);
        Decimal discountMultiplier = (100 - cfg.commitDiscountPct) / 100;

        CfoChargebackQueueable.ContractComparison comp = new CfoChargebackQueueable.ContractComparison();
        comp.comparisonBasis = ILLUSTRATIVE_BASIS;
        comp.assumptionsSummary = formatAssumptionsSummary(cfg);
        comp.flexPayGoAnnualUsd = (safeCredits * cfg.payGoUsdPerCredit).setScale(2);
        comp.flexCommitAnnualUsd = (safeCredits >= cfg.commitAnnualCreditThreshold)
            ? (comp.flexPayGoAnnualUsd * discountMultiplier).setScale(2)
            : comp.flexPayGoAnnualUsd;
        comp.profilePricingAnnualUsd =
            (Decimal.valueOf(cfg.activeSeats) * cfg.profileAnnualPerSeatUsd).setScale(2);
        comp.aelaThresholdAnnualUsd = cfg.aelaAnnualFloorUsd.setScale(2);

        applyBestModelRecommendation(comp, cfg.aelaAnnualFloorUsd);
        return comp;
    }

    /**
     * @description Builds FinOps_Chargeback_Snapshot__c records from aggregated cost-center rollups.
     * @param snapshotPeriod Billing period in YYYY-MM format.
     * @param assumptions    Configurable contract modeling assumptions.
     * @param rollups        Aggregated cost-center rollups.
     * @return List of FinOps_Chargeback_Snapshot__c records prepared for external-id upsert.
     */
    public static List<FinOps_Chargeback_Snapshot__c> buildSnapshots(
        String snapshotPeriod,
        CfoChargebackQueueable.ModelAssumptions assumptions,
        List<CfoChargebackRollupHelper.CostCenterRollup> rollups
    ) {
        List<FinOps_Chargeback_Snapshot__c> snapshots = new List<FinOps_Chargeback_Snapshot__c>();
        Datetime generatedNow = Datetime.now();
        CfoChargebackQueueable.ModelAssumptions cfg = normalizeAssumptions(assumptions);

        for (CfoChargebackRollupHelper.CostCenterRollup agg : rollups) {
            CfoChargebackQueueable.ContractComparison comp = evaluateContractModels(agg.totalCredits * 12, cfg);
            Decimal allocatedUsd = agg.totalCostUsd.setScale(2);
            Decimal budgetUsd = agg.monthlyBudgetUsd.setScale(2);
            snapshots.add(new FinOps_Chargeback_Snapshot__c(
                Snapshot_Period__c = snapshotPeriod,
                Department_Cost_Center__c = agg.costCenter.left(80),
                Business_Unit__c = agg.businessUnit.left(80),
                Bot_Api_Name__c = agg.botApiName.left(80),
                Total_Actions__c = agg.hasMeasuredActions ? agg.totalActions.setScale(0) : null,
                Measured_Actions_Cost_USD__c = agg.measuredActionsCostUsd.setScale(2),
                Measured_Action_Rows__c = agg.measuredActionRows,
                Unmeasured_Action_Rows__c = agg.unmeasuredActionRows,
                Allocation_Source__c = String.isBlank(agg.allocationSource)
                    ? CfoChargebackRollupHelper.SOURCE_TELEMETRY_DLO
                    : agg.allocationSource.left(40),
                Estimated_Attempt_Count__c = (agg.estimatedAttemptCount != null && agg.estimatedAttemptCount > 0)
                    ? agg.estimatedAttemptCount.setScale(0)
                    : null,
                Total_Flex_Credits__c = agg.totalCredits.setScale(4),
                Allocated_Cost_USD__c = allocatedUsd,
                Budget_USD__c = budgetUsd,
                Variance_USD__c = (allocatedUsd - budgetUsd).setScale(2),
                Flex_Model_Projected_Annual_USD__c = comp.flexPayGoAnnualUsd,
                Profile_Pricing_Annual_USD__c = comp.profilePricingAnnualUsd,
                AELA_Threshold_Annual_USD__c = comp.aelaThresholdAnnualUsd,
                Recommended_Contract_Model__c = comp.recommendedModel,
                Focus_Export_Key__c = (snapshotPeriod + '|' + agg.costCenter + '|' + agg.botApiName).left(120),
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
        Boolean canUpsert = (snapshots != null && !snapshots.isEmpty()
            && Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isCreateable()
            && Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isUpdateable());
        if (!canUpsert) {
            return;
        }
        List<FinOps_Chargeback_Snapshot__c> cleanSnapshots = new List<FinOps_Chargeback_Snapshot__c>();
        for (SObject sobj : Security.stripInaccessible(AccessType.UPSERTABLE, snapshots).getRecords()) {
            cleanSnapshots.add((FinOps_Chargeback_Snapshot__c) sobj);
        }
        Database.upsert(cleanSnapshots, FinOps_Chargeback_Snapshot__c.Focus_Export_Key__c, false, AccessLevel.USER_MODE);
    }

    /**
     * @description Generates a FOCUS 1.0 aligned Estimated Allocation CSV string with mandatory
     *              BillingPeriodEnd (exclusive UTC start of next month) and OWASP formula defense.
     * @param snapshots List of FinOps_Chargeback_Snapshot__c records.
     * @return RFC 4180 compliant, formula-safe Estimated Allocation CSV text.
     */
    public static String generateFocusCsv(List<FinOps_Chargeback_Snapshot__c> snapshots) {
        List<String> lines = new List<String>{ FOCUS_CSV_HEADER };
        if (snapshots != null) {
            for (FinOps_Chargeback_Snapshot__c snap : snapshots) {
                lines.add(formatCsvRow(snap));
            }
        }
        return String.join(lines, '\n');
    }

    /**
     * @description Formats inclusive FOCUS 1.0 UTC BillingPeriodStart for a YYYY-MM period.
     * @param period Billing period formatted YYYY-MM.
     * @return UTC timestamp YYYY-MM-01T00:00:00Z.
     */
    public static String formatBillingPeriodStartUtc(String period) {
        Date d = parsePeriodDate(period);
        return Datetime.newInstanceGmt(d.year(), d.month(), 1, 0, 0, 0).formatGmt('yyyy-MM-dd\'T\'HH:mm:ss\'Z\'');
    }

    /**
     * @description Formats exclusive FOCUS 1.0 UTC BillingPeriodEnd (first day of next month).
     * @param period Billing period formatted YYYY-MM.
     * @return Exclusive UTC timestamp YYYY-MM-01T00:00:00Z for the following month.
     */
    public static String formatBillingPeriodEndUtc(String period) {
        Date d = parsePeriodDate(period).addMonths(1);
        return Datetime.newInstanceGmt(d.year(), d.month(), 1, 0, 0, 0).formatGmt('yyyy-MM-dd\'T\'HH:mm:ss\'Z\'');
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

    private static CfoChargebackQueueable.ModelAssumptions normalizeAssumptions(
        CfoChargebackQueueable.ModelAssumptions raw
    ) {
        CfoChargebackQueueable.ModelAssumptions cfg = new CfoChargebackQueueable.ModelAssumptions();
        if (raw == null) {
            return cfg;
        }
        cfg.payGoUsdPerCredit = positiveDecOr(raw.payGoUsdPerCredit, cfg.payGoUsdPerCredit);
        cfg.commitDiscountPct = Math.max(0, Math.min(90, raw.commitDiscountPct == null ? cfg.commitDiscountPct : raw.commitDiscountPct));
        cfg.commitAnnualCreditThreshold = Math.max(0, raw.commitAnnualCreditThreshold == null ? cfg.commitAnnualCreditThreshold : raw.commitAnnualCreditThreshold);
        cfg.profileAnnualPerSeatUsd = positiveDecOr(raw.profileAnnualPerSeatUsd, cfg.profileAnnualPerSeatUsd);
        cfg.activeSeats = positiveDecOr(raw.activeSeats, cfg.activeSeats).intValue();
        cfg.aelaAnnualFloorUsd = positiveDecOr(raw.aelaAnnualFloorUsd, cfg.aelaAnnualFloorUsd);
        cfg.comparisonBasis = ILLUSTRATIVE_BASIS;
        return cfg;
    }

    private static String formatAssumptionsSummary(CfoChargebackQueueable.ModelAssumptions cfg) {
        return ILLUSTRATIVE_BASIS
            + ' — PayGo USD ' + cfg.payGoUsdPerCredit.setScale(4) + '/cr, Commit -'
            + cfg.commitDiscountPct.setScale(1) + '% >= ' + cfg.commitAnnualCreditThreshold.setScale(0)
            + ' cr/yr, Profile USD ' + cfg.profileAnnualPerSeatUsd.setScale(2) + '/seat x '
            + cfg.activeSeats + ' seats, AELA floor USD ' + cfg.aelaAnnualFloorUsd.setScale(2)
            + '/yr. Illustrative estimate only; validate against executed Order Form pricing.';
    }

    private static void applyBestModelRecommendation(
        CfoChargebackQueueable.ContractComparison comp,
        Decimal aelaFloor
    ) {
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
        if (comp.flexPayGoAnnualUsd >= aelaFloor && aelaFloor < bestCost) {
            bestCost = aelaFloor;
            bestModel = 'AELA_ENTERPRISE';
        }
        comp.recommendedModel = bestModel;
        comp.estimatedAnnualSavingsUsd = Math.max(0, comp.flexPayGoAnnualUsd - bestCost).setScale(2);
    }

    private static String formatCsvRow(FinOps_Chargeback_Snapshot__c snap) {
        List<String> cols = new List<String>{
            escapeCsvCell(formatBillingPeriodStartUtc(snap.Snapshot_Period__c)),
            escapeCsvCell(formatBillingPeriodEndUtc(snap.Snapshot_Period__c)),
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

    private static Date parsePeriodDate(String rawPeriod) {
        if (String.isNotBlank(rawPeriod) && Pattern.matches('^\\d{4}-\\d{2}$', rawPeriod.trim())) {
            List<String> parts = rawPeriod.trim().split('-');
            return Date.newInstance(Integer.valueOf(parts[0]), Integer.valueOf(parts[1]), 1);
        }
        Datetime nowUtc = Datetime.now();
        return Date.newInstance(nowUtc.yearGmt(), nowUtc.monthGmt(), 1);
    }

    private static Decimal positiveDecOr(Decimal val, Decimal fallback) {
        return (val != null && val > 0) ? val : fallback;
    }

    private static String formatNumber(Decimal val, Integer scaleSize) {
        return val == null ? '0' : String.valueOf(val.setScale(scaleSize));
    }
}

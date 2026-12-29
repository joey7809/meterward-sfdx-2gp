/**
 * @description Monthly CFO Chargeback & Contract Optimizer Queueable.
 *              Allocates Agentforce and Data 360 Flex Credit spend in USD by Department Cost Center
 *              and Business Unit, compares 3 Salesforce commercial contract models
 *              (Flex Credits PayGo/Commit vs Profile Pricing UE+ vs AELA Enterprise),
 *              upserts idempotent FinOps_Chargeback_Snapshot__c records under USER_MODE,
 *              and exports FOCUS 1.0 / NetSuite / SAP GL CSV with formula-injection protection.
 */
public with sharing class CfoChargebackQueueable implements Queueable, System.Finalizer {

    // Calibrated to official 2026 Salesforce Flex Credit rate card (500 USD per 100k credits)
    public static final Decimal PAYGO_USD_PER_CREDIT = 0.005;
    public static final Decimal COMMIT_PACK_DISCOUNT_RATE = 0.90;
    public static final Decimal COMMIT_PACK_ANNUAL_CREDIT_THRESHOLD = 10000000;
    public static final Decimal PROFILE_PRICING_ANNUAL_PER_SEAT_USD = 1500.00;
    public static final Decimal AELA_ENTERPRISE_ANNUAL_FLOOR_USD = 250000.00;
    public static final Integer DEFAULT_ESTIMATED_SEATS = 25;

    private final String snapshotPeriod;
    private final Integer licensedAgentSeats;
    private final DigitalWalletTelemetryService telemetryService;

    /**
     * @description Contract comparison output comparing Flex Credits vs Profile Pricing vs AELA.
     */
    public class ContractComparison {
        @AuraEnabled public Decimal flexPayGoAnnualUsd { get; set; }
        @AuraEnabled public Decimal flexCommitAnnualUsd { get; set; }
        @AuraEnabled public Decimal profilePricingAnnualUsd { get; set; }
        @AuraEnabled public Decimal aelaThresholdAnnualUsd { get; set; }
        @AuraEnabled public String recommendedModel { get; set; }
        @AuraEnabled public Decimal estimatedAnnualSavingsUsd { get; set; }
    }

    private class CostCenterRollup {
        public String costCenter;
        public String businessUnit;
        public String botApiName;
        public Decimal totalActions = 0;
        public Decimal totalCredits = 0;
        public Decimal totalCostUsd = 0;
        public Decimal monthlyBudgetUsd = 0;
    }

    /**
     * @description Production constructor targeting YYYY-MM billing period.
     * @param period Billing period in YYYY-MM format (defaults to current UTC month).
     */
    public CfoChargebackQueueable(String period) {
        this(period, DEFAULT_ESTIMATED_SEATS, new DigitalWalletTelemetryService());
    }

    /**
     * @description Dependency-injection constructor for custom seat count and mock telemetry testing.
     * @param period    Billing period in YYYY-MM format.
     * @param seatCount Active licensed seats for Profile Pricing UE+ comparison.
     * @param service   DigitalWalletTelemetryService instance.
     */
    public CfoChargebackQueueable(
        String period,
        Integer seatCount,
        DigitalWalletTelemetryService service
    ) {
        this.snapshotPeriod = normalizePeriod(period);
        this.licensedAgentSeats = (seatCount == null || seatCount <= 0) ? DEFAULT_ESTIMATED_SEATS : seatCount;
        this.telemetryService = (service == null) ? new DigitalWalletTelemetryService() : service;
    }

    /**
     * @description Transaction Finalizer safeguarding monthly chargeback jobs against unhandled async failures.
     * @param fCtx Salesforce FinalizerContext.
     */
    public void execute(System.FinalizerContext fCtx) {
        if (fCtx != null && fCtx.getResult() == ParentJobResult.UNHANDLED_EXCEPTION
            && Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
            String errMsg = fCtx.getException() != null ? fCtx.getException().getMessage() : 'Unhandled chargeback failure';
            FinOps_Audit_Log__c errLog = new FinOps_Audit_Log__c(
                Bot_Api_Name__c = 'CFO_CHARGEBACK_FINALIZER',
                Event_Type__c = 'DIGITAL_WALLET_SYNC',
                Severity__c = 'WARNING',
                Action_Taken__c = 'Chargeback Queueable Finalizer recorded unhandled async exception.',
                Reason_Detail__c = String.isBlank(errMsg) ? 'Unknown exception' : errMsg.left(1000),
                Execution_Layer__c = 'LAYER_3_FORENSIC_AUDIT',
                Environment_Type__c = FinOpsGuardrailService.isSandboxOrg() ? 'SANDBOX' : 'PRODUCTION',
                Pulse_Count__c = 1,
                Latency_Ms__c = 0,
                Actor_User_Id__c = UserInfo.getUserId(),
                Occurred_At__c = Datetime.now()
            );
            SObjectAccessDecision dec = Security.stripInaccessible(
                AccessType.CREATABLE,
                new List<FinOps_Audit_Log__c>{ errLog }
            );
            Database.insert(dec.getRecords(), false, AccessLevel.USER_MODE);
        }
    }

    /**
     * @description Computes monthly chargeback allocations and upserts FinOps_Chargeback_Snapshot__c in bulk.
     * @param context Salesforce QueueableContext.
     */
    public void execute(QueueableContext context) {
        System.attachFinalizer(this);
        Date periodStart = parsePeriodStart(this.snapshotPeriod);
        Date periodEnd = periodStart.addMonths(1).addDays(-1);

        Map<String, FinOps_Budget_Policy__mdt> policiesByBot = loadPoliciesByBot();
        Map<String, CostCenterRollup> rollups = new Map<String, CostCenterRollup>();
        Set<String> budgetedBots = new Set<String>();

        // 1. Primary forensic source: TenantEnrichedUsageEvent__dll via 0-credit SQL gateway
        List<DigitalWalletTelemetryService.TelemetryUsageRow> dloRows =
            this.telemetryService.getUsageTelemetryFromDlo(periodStart, periodEnd, null);

        if (dloRows != null && !dloRows.isEmpty()) {
            for (DigitalWalletTelemetryService.TelemetryUsageRow row : dloRows) {
                String botName = String.isBlank(row.resourceApiName) ? 'GENERAL_PLATFORM' : row.resourceApiName.trim();
                FinOps_Budget_Policy__mdt policy = policiesByBot.get(botName.toLowerCase());
                String costCenter = String.isNotBlank(row.departmentCostCenter)
                    ? row.departmentCostCenter.trim()
                    : (policy != null && String.isNotBlank(policy.Department_Cost_Center__c)
                        ? policy.Department_Cost_Center__c
                        : 'CC-0000-UNASSIGNED');

                String key = costCenter + '|' + botName;
                CostCenterRollup agg = getOrInitRollup(rollups, budgetedBots, key, costCenter, botName, policy);
                agg.totalActions += (row.actionCount == null ? 0 : row.actionCount);
                Decimal credits = (row.creditsConsumed == null ? 0 : row.creditsConsumed);
                Decimal unitPrice = (row.billedUnitPriceUsd == null || row.billedUnitPriceUsd <= 0)
                    ? PAYGO_USD_PER_CREDIT
                    : row.billedUnitPriceUsd;
                agg.totalCredits += credits;
                agg.totalCostUsd += (credits * unitPrice);
            }
        } else if (Schema.sObjectType.FinOps_Audit_Log__c.isAccessible()) {
            // 2. Day-1 Fallback when Data 360 DLO is not yet mapped: AggregateResult over executed events ONLY
            Datetime startDt = Datetime.newInstanceGmt(periodStart.year(), periodStart.month(), periodStart.day(), 0, 0, 0);
            Date nextMonthStart = periodStart.addMonths(1);
            Datetime nextMonthStartDt = Datetime.newInstanceGmt(nextMonthStart.year(), nextMonthStart.month(), nextMonthStart.day(), 0, 0, 0);

            for (AggregateResult ar : [
                SELECT Bot_Api_Name__c botName,
                       Department_Cost_Center__c costCenter,
                       SUM(Pulse_Count__c) totalPulses,
                       COUNT(Id) rowCount,
                       SUM(Credits_Observed__c) totalCr,
                       SUM(Estimated_Cost_USD__c) totalUsd
                FROM FinOps_Audit_Log__c
                WHERE Occurred_At__c >= :startDt
                  AND Occurred_At__c < :nextMonthStartDt
                  AND Event_Type__c IN ('GUARDRAIL_ALLOW', 'GUARDRAIL_ALLOWLIST_BYPASS')
                WITH USER_MODE
                GROUP BY Bot_Api_Name__c, Department_Cost_Center__c
            ]) {
                String rawBot = (String) ar.get('botName');
                String rawCc = (String) ar.get('costCenter');
                String botName = String.isBlank(rawBot) ? 'GENERAL_PLATFORM' : rawBot.trim();
                FinOps_Budget_Policy__mdt policy = policiesByBot.get(botName.toLowerCase());
                String costCenter = String.isNotBlank(rawCc)
                    ? rawCc.trim()
                    : (policy != null && String.isNotBlank(policy.Department_Cost_Center__c)
                        ? policy.Department_Cost_Center__c
                        : 'CC-0000-UNASSIGNED');

                String key = costCenter + '|' + botName;
                CostCenterRollup agg = getOrInitRollup(rollups, budgetedBots, key, costCenter, botName, policy);
                Decimal pulses = ar.get('totalPulses') == null ? 0 : (Decimal) ar.get('totalPulses');
                Decimal rowCnt = ar.get('rowCount') == null ? 0 : Decimal.valueOf((Integer) ar.get('rowCount'));
                Decimal credits = ar.get('totalCr') == null ? 0 : (Decimal) ar.get('totalCr');
                Decimal costUsd = ar.get('totalUsd') == null ? (credits * PAYGO_USD_PER_CREDIT) : (Decimal) ar.get('totalUsd');
                agg.totalActions += (pulses > 0 ? pulses : rowCnt);
                agg.totalCredits += credits;
                agg.totalCostUsd += costUsd;
            }
        }

        if (rollups.isEmpty()) {
            return;
        }

        List<FinOps_Chargeback_Snapshot__c> snapshotsToUpsert = new List<FinOps_Chargeback_Snapshot__c>();
        Datetime generatedNow = Datetime.now();

        for (CostCenterRollup agg : rollups.values()) {
            ContractComparison comparison = evaluateContractModels(agg.totalCredits * 12, this.licensedAgentSeats);
            Decimal allocatedUsd = agg.totalCostUsd.setScale(2);
            Decimal budgetUsd = agg.monthlyBudgetUsd.setScale(2);
            Decimal varianceUsd = (allocatedUsd - budgetUsd).setScale(2);
            String exportKey = (this.snapshotPeriod + '|' + agg.costCenter + '|' + agg.botApiName).left(120);

            snapshotsToUpsert.add(new FinOps_Chargeback_Snapshot__c(
                Snapshot_Period__c = this.snapshotPeriod,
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

        // Upsert with strict CRUD/FLS stripping and concrete SObject list cast for external-id upsert
        if (!snapshotsToUpsert.isEmpty()
            && Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isCreateable()
            && Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isUpdateable()) {
            SObjectAccessDecision upsertDecision = Security.stripInaccessible(
                AccessType.UPSERTABLE,
                snapshotsToUpsert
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
    }

    /**
     * @description Evaluates annual cost across Flex Credits PayGo, Flex Commit Pack,
     *              Profile Pricing (UE+ per-seat), and AELA Enterprise thresholds.
     * @param projectedAnnualCredits Projected annual Flex Credits volume.
     * @param activeSeats            Estimated active seats using Agentforce.
     * @return ContractComparison with lowest-cost contractual recommendation and savings.
     */
    public static ContractComparison evaluateContractModels(
        Decimal projectedAnnualCredits,
        Integer activeSeats
    ) {
        Decimal safeCredits = (projectedAnnualCredits == null || projectedAnnualCredits < 0) ? 0 : projectedAnnualCredits;
        Integer safeSeats = (activeSeats == null || activeSeats <= 0) ? DEFAULT_ESTIMATED_SEATS : activeSeats;

        ContractComparison comp = new ContractComparison();
        comp.flexPayGoAnnualUsd = (safeCredits * PAYGO_USD_PER_CREDIT).setScale(2);
        comp.flexCommitAnnualUsd = (safeCredits >= COMMIT_PACK_ANNUAL_CREDIT_THRESHOLD)
            ? (comp.flexPayGoAnnualUsd * COMMIT_PACK_DISCOUNT_RATE).setScale(2)
            : comp.flexPayGoAnnualUsd;
        comp.profilePricingAnnualUsd = (Decimal.valueOf(safeSeats) * PROFILE_PRICING_ANNUAL_PER_SEAT_USD).setScale(2);
        comp.aelaThresholdAnnualUsd = AELA_ENTERPRISE_ANNUAL_FLOOR_USD;

        Decimal bestCost = comp.flexPayGoAnnualUsd;
        String bestModel = 'FLEX_CREDITS_PAYGO';

        if (safeCredits >= COMMIT_PACK_ANNUAL_CREDIT_THRESHOLD && comp.flexCommitAnnualUsd < bestCost) {
            bestCost = comp.flexCommitAnnualUsd;
            bestModel = 'FLEX_COMMIT_PACK';
        }
        if (comp.profilePricingAnnualUsd < bestCost) {
            bestCost = comp.profilePricingAnnualUsd;
            bestModel = 'PROFILE_PRICING_UE';
        }
        if (comp.flexPayGoAnnualUsd >= AELA_ENTERPRISE_ANNUAL_FLOOR_USD && AELA_ENTERPRISE_ANNUAL_FLOOR_USD < bestCost) {
            bestCost = AELA_ENTERPRISE_ANNUAL_FLOOR_USD;
            bestModel = 'AELA_ENTERPRISE';
        }

        comp.recommendedModel = bestModel;
        comp.estimatedAnnualSavingsUsd = Math.max(0, comp.flexPayGoAnnualUsd - bestCost).setScale(2);
        return comp;
    }

    /**
     * @description Generates a FinOps FOCUS 1.0 / NetSuite / SAP GL compatible CSV string
     *              with OWASP CSV Formula Injection neutralization.
     * @param snapshots List of FinOps_Chargeback_Snapshot__c records.
     * @return RFC 4180 compliant, formula-safe CSV text.
     */
    public static String generateFocusCsv(List<FinOps_Chargeback_Snapshot__c> snapshots) {
        List<String> lines = new List<String>{
            'BillingPeriodStart,ChargeCategory,SubAccountName,BusinessUnit,ResourceName,ConsumedQuantity,ConsumedUnit,BilledCost,BudgetUSD,VarianceUSD,BillingCurrency,ContractRecommendation,FlexAnnualUSD,ProfileAnnualUSD,AELAFloorUSD'
        };

        if (snapshots == null || snapshots.isEmpty()) {
            return String.join(lines, '\n');
        }

        for (FinOps_Chargeback_Snapshot__c snap : snapshots) {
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
            lines.add(String.join(cols, ','));
        }

        return String.join(lines, '\n');
    }

    /**
     * @description Neutralizes CSV formula injection (=, +, -, @, tab, CR) and applies RFC 4180 quoting.
     * @param rawCell Untrusted cell value.
     * @return Safe CSV cell token.
     */
    @TestVisible
    private static String escapeCsvCell(String rawCell) {
        if (String.isBlank(rawCell)) {
            return '""';
        }
        String sanitized = rawCell.replace('\r', ' ').replace('\n', ' ');
        String firstChar = sanitized.substring(0, 1);
        if (firstChar == '=' || firstChar == '+' || firstChar == '-' || firstChar == '@' || firstChar == '\t') {
            sanitized = '\'' + sanitized;
        }
        return '"' + sanitized.replace('"', '""') + '"';
    }

    private static String formatNumber(Decimal val, Integer scaleSize) {
        return val == null ? '0' : String.valueOf(val.setScale(scaleSize));
    }

    private static CostCenterRollup getOrInitRollup(
        Map<String, CostCenterRollup> rollups,
        Set<String> budgetedBots,
        String key,
        String costCenter,
        String botName,
        FinOps_Budget_Policy__mdt policy
    ) {
        CostCenterRollup existing = rollups.get(key);
        if (existing != null) {
            return existing;
        }
        CostCenterRollup created = new CostCenterRollup();
        created.costCenter = costCenter;
        created.businessUnit = deriveBusinessUnit(costCenter);
        created.botApiName = botName;
        String botKey = botName.toLowerCase();
        // Assign a policy's monthly budget once per bot to avoid double-counting budgets across split cost centers
        if (policy != null && policy.Monthly_Budget_USD__c != null && !budgetedBots.contains(botKey)) {
            created.monthlyBudgetUsd = policy.Monthly_Budget_USD__c;
            budgetedBots.add(botKey);
        } else {
            created.monthlyBudgetUsd = 0.00;
        }
        rollups.put(key, created);
        return created;
    }

    private static String deriveBusinessUnit(String costCenter) {
        if (String.isBlank(costCenter)) {
            return 'Shared Services';
        }
        String upper = costCenter.toUpperCase();
        if (upper.contains('SALES')) {
            return 'Revenue & Sales';
        }
        if (upper.contains('SERVICE') || upper.contains('SUPPORT')) {
            return 'Customer Operations';
        }
        if (upper.contains('REVOPS') || upper.contains('DATA')) {
            return 'Revenue Operations & Data 360';
        }
        if (upper.contains('MARKETING')) {
            return 'Growth & Marketing';
        }
        return 'Enterprise Platform';
    }

    private static Map<String, FinOps_Budget_Policy__mdt> loadPoliciesByBot() {
        Map<String, FinOps_Budget_Policy__mdt> result = new Map<String, FinOps_Budget_Policy__mdt>();
        for (FinOps_Budget_Policy__mdt policy : FinOps_Budget_Policy__mdt.getAll().values()) {
            if (String.isNotBlank(policy.Target_Bot_Api_Name__c)) {
                result.put(policy.Target_Bot_Api_Name__c.trim().toLowerCase(), policy);
            }
        }
        return result;
    }

    private static String normalizePeriod(String rawPeriod) {
        if (String.isNotBlank(rawPeriod) && Pattern.matches('^\\d{4}-\\d{2}$', rawPeriod.trim())) {
            return rawPeriod.trim();
        }
        return Datetime.now().formatGmt('yyyy-MM');
    }

    private static Date parsePeriodStart(String period) {
        List<String> parts = period.split('-');
        return Date.newInstance(Integer.valueOf(parts[0]), Integer.valueOf(parts[1]), 1);
    }
}

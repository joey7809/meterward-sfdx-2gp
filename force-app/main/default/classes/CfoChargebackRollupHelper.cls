/**
 * @description Supporting helper for CfoChargebackQueueable that aggregates monthly
 *              Flex Credit consumption by Department Cost Center and Bot API Name from
 *              Data 360 DLO telemetry or Day-1 FinOps_Audit_Log__c fallback under USER_MODE.
 *              Separates Layer 1 guardrail execution logs from Watchdog anomaly alerts so
 *              Watchdog GUARDRAIL_ALLOWLIST_BYPASS rows are never double-counted (MW-18),
 *              and explicitly aggregates missing-department rows under UNATTRIBUTED.
 */
public with sharing class CfoChargebackRollupHelper {

    public static final String UNATTRIBUTED_COST_CENTER = 'UNATTRIBUTED';
    public static final String UNATTRIBUTED_BUSINESS_UNIT = 'Unattributed (Pending Allocation)';
    public static final String SOURCE_TELEMETRY_DLO = 'TELEMETRY_DLO';
    public static final String SOURCE_ESTIMATED_DECISION_ATTEMPT = 'ESTIMATED_DECISION_ATTEMPT';
    public static final String SOURCE_UNVERIFIED_LEGACY = 'UNVERIFIED_LEGACY';

    private static final Set<String> UNATTRIBUTED_LABELS = new Set<String>{
        'UNATTRIBUTED', 'UNASSIGNED', 'CC-0000-UNASSIGNED'
    };

    private static final Map<String, String> BUSINESS_UNIT_KEYWORDS = new Map<String, String>{
        'SALES' => 'Revenue & Sales',
        'SERVICE' => 'Customer Operations',
        'SUPPORT' => 'Customer Operations',
        'REVOPS' => 'Revenue Operations & Data 360',
        'DATA' => 'Revenue Operations & Data 360',
        'MARKETING' => 'Growth & Marketing'
    };

    /**
     * @description Aggregated spend bucket for a single Cost Center and Bot API Name pair.
     */
    public class CostCenterRollup {
        public String costCenter;
        public String businessUnit;
        public String botApiName;
        public String allocationSource = SOURCE_TELEMETRY_DLO;
        public Decimal estimatedAttemptCount = 0;
        public Decimal totalActions = 0;
        public Boolean hasMeasuredActions = false;
        public Decimal measuredActionsCostUsd = 0;
        public Integer measuredActionRows = 0;
        public Integer unmeasuredActionRows = 0;
        public Decimal totalCredits = 0;
        public Decimal totalCostUsd = 0;
        public Decimal monthlyBudgetUsd = 0;
        public Boolean isUnattributed = false;
    }

    /**
     * @description Shared aggregation state tracking rollups, unattributed totals, policies, and budgets.
     */
    public class RollupContext {
        public Map<String, CostCenterRollup> rollups = new Map<String, CostCenterRollup>();
        public Set<String> budgetedBots = new Set<String>();
        public Map<String, FinOps_Budget_Policy__mdt> policiesByBot = new Map<String, FinOps_Budget_Policy__mdt>();
        public Decimal totalUnattributedCredits = 0;
        public Decimal totalUnattributedUsd = 0;
    }

    /**
     * @description Collects cost-center rollups from DLO rows or falls back to FinOps_Audit_Log__c.
     * @param periodStart First UTC day of the target billing month.
     * @param dloRows     Telemetry rows fetched from TenantEnrichedUsageEvent__dll.
     * @return RollupContext populated with aggregated CostCenterRollup entries and unattributed totals.
     */
    public static RollupContext collectRollups(
        Date periodStart,
        List<DigitalWalletTelemetryService.TelemetryUsageRow> dloRows
    ) {
        RollupContext ctx = new RollupContext();
        for (FinOps_Budget_Policy__mdt policy : FinOpsGuardrailService.getAllPolicies()) {
            if (String.isNotBlank(policy.Target_Bot_Api_Name__c)) {
                ctx.policiesByBot.put(policy.Target_Bot_Api_Name__c.trim().toLowerCase(), policy);
            }
        }
        if (dloRows != null && !dloRows.isEmpty()) {
            aggregateDloRows(ctx, dloRows);
        } else if (Schema.sObjectType.FinOps_Audit_Log__c.isAccessible()) {
            aggregateAuditLogs(ctx, periodStart);
        }
        return ctx;
    }

    /**
     * @description Checks whether a cost-center string represents unattributed usage.
     * @param costCenter Department cost-center code to inspect.
     * @return True when the cost center is blank or matches an unattributed token.
     */
    public static Boolean isUnattributedCostCenter(String costCenter) {
        return String.isBlank(costCenter) || UNATTRIBUTED_LABELS.contains(costCenter.trim().toUpperCase());
    }

    private static void aggregateDloRows(
        RollupContext ctx,
        List<DigitalWalletTelemetryService.TelemetryUsageRow> dloRows
    ) {
        for (DigitalWalletTelemetryService.TelemetryUsageRow row : dloRows) {
            if (row == null) {
                continue;
            }
            String botName = normalizeBotName(row.resourceApiName);
            FinOps_Budget_Policy__mdt policy = ctx.policiesByBot.get(botName.toLowerCase());
            String costCenter = resolveCostCenter(row.departmentCostCenter, policy);
            CostCenterRollup agg = getOrInitRollup(ctx, costCenter, botName);
            Decimal credits = safeDecimal(row.creditsConsumed);
            Decimal unitPrice = (row.billedUnitPriceUsd == null || row.billedUnitPriceUsd <= 0)
                ? CfoChargebackQueueable.PAYGO_USD_PER_CREDIT
                : row.billedUnitPriceUsd;
            Decimal rowCostUsd = credits * unitPrice;
            if (row.actionCount != null) {
                agg.totalActions += row.actionCount;
                agg.hasMeasuredActions = true;
            }
            if (row.actionCount != null && row.actionCount > 0) {
                agg.measuredActionsCostUsd += rowCostUsd;
                agg.measuredActionRows += 1;
            } else {
                agg.unmeasuredActionRows += 1;
            }
            agg.totalCredits += credits;
            agg.totalCostUsd += rowCostUsd;
            if (agg.isUnattributed) {
                ctx.totalUnattributedCredits += credits;
                ctx.totalUnattributedUsd += rowCostUsd;
            }
        }
    }

    private static void aggregateAuditLogs(RollupContext ctx, Date periodStart) {
        Datetime startDt = Datetime.newInstanceGmt(periodStart.year(), periodStart.month(), periodStart.day(), 0, 0, 0);
        Date nextMonthStart = periodStart.addMonths(1);
        Datetime nextMonthStartDt = Datetime.newInstanceGmt(
            nextMonthStart.year(),
            nextMonthStart.month(),
            nextMonthStart.day(),
            0,
            0,
            0
        );

        // MW-18: Exclude Watchdog anomaly logs (WATCHDOG_15M / LAYER_3_FORENSIC_AUDIT) so
        // Watchdog GUARDRAIL_ALLOWLIST_BYPASS observations are never double-counted.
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
              AND Execution_Layer__c != 'WATCHDOG_15M'
              AND Execution_Layer__c != 'LAYER_3_FORENSIC_AUDIT'
            WITH USER_MODE
            GROUP BY Bot_Api_Name__c, Department_Cost_Center__c
        ]) {
            accumulateAuditAggregate(ctx, ar);
        }
    }

    private static void accumulateAuditAggregate(RollupContext ctx, AggregateResult ar) {
        String botName = normalizeBotName((String) ar.get('botName'));
        FinOps_Budget_Policy__mdt policy = ctx.policiesByBot.get(botName.toLowerCase());
        String costCenter = resolveCostCenter((String) ar.get('costCenter'), policy);
        CostCenterRollup agg = getOrInitRollup(ctx, costCenter, botName);
        Decimal pulses = safeDecimal(ar.get('totalPulses'));
        Decimal rowCnt = ar.get('rowCount') == null ? 0 : Decimal.valueOf((Integer) ar.get('rowCount'));
        Decimal credits = safeDecimal(ar.get('totalCr'));
        Decimal costUsd = ar.get('totalUsd') == null
            ? (credits * CfoChargebackQueueable.PAYGO_USD_PER_CREDIT)
            : (Decimal) ar.get('totalUsd');
        Decimal attemptCount = (pulses > 0 ? pulses : rowCnt);
        // MW-18 REV-0014: Audit log pulses are pre-execution DECISION_ATTEMPT estimates, NEVER confirmed
        // measured executions. Preserve estimated credits/USD and attempt count with explicit provenance,
        // keeping hasMeasuredActions = false, measuredActionsCostUsd = 0, and measuredActionRows = 0.
        agg.allocationSource = SOURCE_ESTIMATED_DECISION_ATTEMPT;
        agg.estimatedAttemptCount += attemptCount;
        agg.unmeasuredActionRows += (rowCnt > 0 ? rowCnt.intValue() : 1);
        agg.totalCredits += credits;
        agg.totalCostUsd += costUsd;
        if (agg.isUnattributed) {
            ctx.totalUnattributedCredits += credits;
            ctx.totalUnattributedUsd += costUsd;
        }
    }

    private static CostCenterRollup getOrInitRollup(
        RollupContext ctx,
        String costCenter,
        String botName
    ) {
        String key = costCenter + '|' + botName;
        CostCenterRollup existing = ctx.rollups.get(key);
        if (existing != null) {
            return existing;
        }
        CostCenterRollup created = new CostCenterRollup();
        created.costCenter = costCenter;
        created.isUnattributed = isUnattributedCostCenter(costCenter);
        created.businessUnit = deriveBusinessUnit(costCenter);
        created.botApiName = botName;
        String botKey = botName.toLowerCase();
        FinOps_Budget_Policy__mdt policy = ctx.policiesByBot.get(botKey);
        if (policy != null && policy.Monthly_Budget_USD__c != null && !ctx.budgetedBots.contains(botKey)) {
            created.monthlyBudgetUsd = policy.Monthly_Budget_USD__c;
            ctx.budgetedBots.add(botKey);
        } else {
            created.monthlyBudgetUsd = 0.00;
        }
        ctx.rollups.put(key, created);
        return created;
    }

    private static String normalizeBotName(String rawBot) {
        return String.isBlank(rawBot) ? 'GENERAL_PLATFORM' : rawBot.trim();
    }

    private static String resolveCostCenter(String rawCostCenter, FinOps_Budget_Policy__mdt policy) {
        if (!isUnattributedCostCenter(rawCostCenter)) {
            return rawCostCenter.trim();
        }
        if (policy != null && !isUnattributedCostCenter(policy.Department_Cost_Center__c)) {
            return policy.Department_Cost_Center__c.trim();
        }
        return UNATTRIBUTED_COST_CENTER;
    }

    private static String deriveBusinessUnit(String costCenter) {
        if (isUnattributedCostCenter(costCenter)) {
            return UNATTRIBUTED_BUSINESS_UNIT;
        }
        String upper = costCenter.toUpperCase();
        for (String keyword : BUSINESS_UNIT_KEYWORDS.keySet()) {
            if (upper.contains(keyword)) {
                return BUSINESS_UNIT_KEYWORDS.get(keyword);
            }
        }
        return 'Enterprise Platform';
    }

    private static Decimal safeDecimal(Object value) {
        return value == null ? 0 : (Decimal) value;
    }
}

/**
 * @description Supporting helper for CfoChargebackQueueable that aggregates monthly
 *              Flex Credit consumption by Department Cost Center and Bot API Name from
 *              Data 360 DLO telemetry or Day-1 FinOps_Audit_Log__c fallback under USER_MODE.
 */
public with sharing class CfoChargebackRollupHelper {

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
        public Decimal totalActions = 0;
        public Decimal totalCredits = 0;
        public Decimal totalCostUsd = 0;
        public Decimal monthlyBudgetUsd = 0;
    }

    /**
     * @description Shared aggregation state tracking rollups, policies, and once-per-bot budgets.
     */
    public class RollupContext {
        public Map<String, CostCenterRollup> rollups = new Map<String, CostCenterRollup>();
        public Set<String> budgetedBots = new Set<String>();
        public Map<String, FinOps_Budget_Policy__mdt> policiesByBot = new Map<String, FinOps_Budget_Policy__mdt>();
    }

    /**
     * @description Collects cost-center rollups from DLO rows or falls back to FinOps_Audit_Log__c.
     * @param periodStart First UTC day of the target billing month.
     * @param dloRows     Telemetry rows fetched from TenantEnrichedUsageEvent__dll.
     * @return RollupContext populated with aggregated CostCenterRollup entries.
     */
    public static RollupContext collectRollups(
        Date periodStart,
        List<DigitalWalletTelemetryService.TelemetryUsageRow> dloRows
    ) {
        RollupContext ctx = new RollupContext();
        for (FinOps_Budget_Policy__mdt policy : FinOps_Budget_Policy__mdt.getAll().values()) {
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

    private static void aggregateDloRows(
        RollupContext ctx,
        List<DigitalWalletTelemetryService.TelemetryUsageRow> dloRows
    ) {
        for (DigitalWalletTelemetryService.TelemetryUsageRow row : dloRows) {
            String botName = normalizeBotName(row.resourceApiName);
            FinOps_Budget_Policy__mdt policy = ctx.policiesByBot.get(botName.toLowerCase());
            String costCenter = resolveCostCenter(row.departmentCostCenter, policy);
            CostCenterRollup agg = getOrInitRollup(ctx, costCenter, botName);
            Decimal credits = safeDecimal(row.creditsConsumed);
            Decimal unitPrice = (row.billedUnitPriceUsd == null || row.billedUnitPriceUsd <= 0)
                ? CfoChargebackQueueable.PAYGO_USD_PER_CREDIT
                : row.billedUnitPriceUsd;
            agg.totalActions += safeDecimal(row.actionCount);
            agg.totalCredits += credits;
            agg.totalCostUsd += (credits * unitPrice);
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
            agg.totalActions += (pulses > 0 ? pulses : rowCnt);
            agg.totalCredits += credits;
            agg.totalCostUsd += costUsd;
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
        if (String.isNotBlank(rawCostCenter)) {
            return rawCostCenter.trim();
        }
        if (policy != null && String.isNotBlank(policy.Department_Cost_Center__c)) {
            return policy.Department_Cost_Center__c;
        }
        return 'CC-0000-UNASSIGNED';
    }

    private static String deriveBusinessUnit(String costCenter) {
        if (String.isBlank(costCenter)) {
            return 'Shared Services';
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

/**
 * @description Row-level billing reconciliation helper for InvoiceDisputeAuditService.
 *              Surfaces possible unit-price regressions, Sandbox-vs-Production variances,
 *              Flow/Trigger fan-out variances, invoice-level Order Form variances, and delegates
 *              CXI / Agentforce overlap screening to InvoiceDisputeEvidenceHelper under with sharing.
 *              All outputs are explicitly labeled as possible variances pending human review (MW-20).
 */
public with sharing class InvoiceDisputeAuditHelper {

    private static final Pattern FLEX_UNIT_PATTERN = Pattern.compile('FLEX|CREDIT');
    private static final Pattern NON_FLEX_UNIT_PATTERN = Pattern.compile('DATA|STORAGE|MINUTE|CXI|QUERY|ROW|MB|GB');
    private static final Pattern NON_CREDIT_UNIT_PATTERN = Pattern.compile('MINUTE|SECOND|HOUR|STORAGE|MB|GB|TB|BYTE|ROW|QUERY|SEAT|USER|LICENSE');
    private static final Pattern SANDBOX_ACTION_PATTERN = Pattern.compile('SANDBOX|STANDARD_ACTION|VOICE|AGENTFORCE|PROMPT');
    private static final Pattern GENERIC_UNIT_ONLY_PATTERN = Pattern.compile('^(FLEX_CREDITS?|FLEX CREDITS?|CREDITS?)$');
    private static final Decimal DEFAULT_SIMPLE_BASE_CREDITS = 2.0;
    private static final Decimal DEFAULT_SIMPLE_CASCADE_MULTIPLIER = 10.0;

    @TestVisible
    private static Map<String, Flex_Credit_Rate_Card__mdt> testRateCardsOverride;

    /**
     * @description Normalized contractual rate baseline extracted from OrderFormContract.
     */
    public class ContractRates {
        public String orderFormReference;
        public Decimal usdPerCredit;
        public Decimal sandboxStd;
        public Decimal sandboxVoice;
        public Boolean cxiBundled;
    }

    /**
     * @description Shared evaluation state across row-level and correlation-window audit rules.
     */
    public class RowEvaluationContext {
        public String auditPeriod;
        public ContractRates rates;
        public Datetime detectedAt;
        public Map<String, Flex_Credit_Rate_Card__mdt> rateCardsByType;
        public Map<String, List<DigitalWalletTelemetryService.TelemetryUsageRow>> byCorrelationKey =
            new Map<String, List<DigitalWalletTelemetryService.TelemetryUsageRow>>();
        public List<FinOps_Invoice_Discrepancy__c> discrepancies = new List<FinOps_Invoice_Discrepancy__c>();
    }

    private class RowMetrics {
        public DigitalWalletTelemetryService.TelemetryUsageRow row;
        public Boolean hasVerifiedActionCount = false;
        public Decimal actions;
        public Decimal billedCredits;
        public Decimal billedRate;
        public Decimal claimedVarianceCredits = 0;
    }

    /**
     * @description Reconciles telemetry usage rows against contractual Order Form rates.
     * @param auditPeriod Billing period formatted YYYY-MM.
     * @param rows        Telemetry usage rows from TenantEnrichedUsageEvent__dll.
     * @param contract    Contractual Order Form parameters.
     * @return List of detected FinOps_Invoice_Discrepancy__c findings pending human review.
     */
    public static List<FinOps_Invoice_Discrepancy__c> evaluateTelemetryRows(
        String auditPeriod,
        List<DigitalWalletTelemetryService.TelemetryUsageRow> rows,
        InvoiceDisputeAuditService.OrderFormContract contract
    ) {
        if (rows == null || rows.isEmpty()) {
            return new List<FinOps_Invoice_Discrepancy__c>();
        }
        RowEvaluationContext ctx = new RowEvaluationContext();
        ctx.auditPeriod = auditPeriod;
        ctx.rates = resolveContractRates(contract);
        ctx.detectedAt = Datetime.now();
        ctx.rateCardsByType = FinOpsGuardrailPolicyHelper.loadRateCardsByType(testRateCardsOverride);

        for (DigitalWalletTelemetryService.TelemetryUsageRow row : rows) {
            if (row != null) {
                evaluateSingleRow(row, ctx);
            }
        }
        if (ctx.rates.cxiBundled == true) {
            InvoiceDisputeEvidenceHelper.evaluateCxiPotentialOverlap(ctx);
        }
        return ctx.discrepancies;
    }

    /**
     * @description Evaluates an invoice-level Order Form credit comparison when contracted and
     *              billed period totals are supplied by a FinOps Admin (MW-20).
     * @param auditPeriod Billing period formatted YYYY-MM.
     * @param contract    OrderFormContract containing optional contractedPeriodCredits and billedPeriodCredits.
     * @return FinOps_Invoice_Discrepancy__c finding if billed exceeds contracted credits, else null.
     */
    public static FinOps_Invoice_Discrepancy__c evaluateInvoiceTotalsVariance(
        String auditPeriod,
        InvoiceDisputeAuditService.OrderFormContract contract
    ) {
        return evaluateInvoiceTotalsVariance(auditPeriod, contract, null);
    }

    /**
     * @description Evaluates an invoice-level Order Form credit comparison while netting out
     *              already-attributed row-level credit variances so period control totals NEVER
     *              double-count row-level discrepancies in the same period (MW-20 REV-0012).
     * @param auditPeriod      Billing period formatted YYYY-MM.
     * @param contract         OrderFormContract containing optional contractedPeriodCredits and billedPeriodCredits.
     * @param rowDiscrepancies Row-level discrepancies already attributed from DLO telemetry for this period.
     * @return FinOps_Invoice_Discrepancy__c finding strictly for net unexplained residual credits, else null.
     */
    public static FinOps_Invoice_Discrepancy__c evaluateInvoiceTotalsVariance(
        String auditPeriod,
        InvoiceDisputeAuditService.OrderFormContract contract,
        List<FinOps_Invoice_Discrepancy__c> rowDiscrepancies
    ) {
        if (contract == null || contract.contractedPeriodCredits == null || contract.billedPeriodCredits == null) {
            return null;
        }
        Decimal totalExcessCredits = (contract.billedPeriodCredits - contract.contractedPeriodCredits).setScale(4);
        if (contract.contractedPeriodCredits < 0 || totalExcessCredits <= 0) {
            return null;
        }
        Decimal attributedRowCredits = sumAttributedRowCredits(rowDiscrepancies);
        Decimal residualCredits = Math.max(0, totalExcessCredits - attributedRowCredits).setScale(4);
        if (residualCredits <= 0) {
            return null;
        }
        Decimal rate = positiveOrDefault(
            contract.contractedUsdPerCredit,
            InvoiceDisputeAuditService.DEFAULT_CONTRACT_USD_PER_CREDIT
        );
        Decimal varianceUsd = (residualCredits * rate).setScale(2);

        InvoiceDisputeEvidenceHelper.DiscrepancyInput input = new InvoiceDisputeEvidenceHelper.DiscrepancyInput();
        input.auditPeriod = auditPeriod;
        input.discrepancyType = 'RATE_CARD_MISMATCH';
        input.severity = varianceUsd >= 1000 ? 'HIGH' : 'MEDIUM';
        input.resourceName = 'PERIOD_INVOICE_RECONCILIATION';
        input.costCenter = 'UNATTRIBUTED';
        // MW-20 REV-0013: Strictly preserve raw contractual Order Form baseline (never overwrite with adjusted reconciliation base!)
        input.contractedCredits = contract.contractedPeriodCredits.setScale(4);
        input.billedCredits = contract.billedPeriodCredits.setScale(4);
        input.varianceCredits = residualCredits;
        input.disputedUsd = varianceUsd;
        input.orderFormRef = contract.orderFormReference;
        input.sourceRecordIds = new List<String>{ 'INVOICE_TOTAL|' + auditPeriod + '|' + contract.orderFormReference };
        input.summary = buildPeriodTotalsSummary(
            contract,
            totalExcessCredits,
            attributedRowCredits,
            residualCredits,
            rate
        );
        input.detectedAt = Datetime.now();
        return InvoiceDisputeEvidenceHelper.buildDiscrepancyRecord(input);
    }

    private static Decimal sumAttributedRowCredits(List<FinOps_Invoice_Discrepancy__c> rowDiscrepancies) {
        Decimal total = 0;
        if (rowDiscrepancies == null) {
            return total;
        }
        for (FinOps_Invoice_Discrepancy__c rec : rowDiscrepancies) {
            if (rec != null
                && !'PERIOD_INVOICE_RECONCILIATION'.equals(rec.Resource_Api_Name__c)
                && rec.Variance_Credits__c != null
                && rec.Variance_Credits__c > 0) {
                total += rec.Variance_Credits__c;
            }
        }
        return total.setScale(4);
    }

    private static String buildPeriodTotalsSummary(
        InvoiceDisputeAuditService.OrderFormContract contract,
        Decimal totalExcessCredits,
        Decimal attributedRowCredits,
        Decimal residualCredits,
        Decimal rate
    ) {
        if (attributedRowCredits > 0) {
            Decimal adjustedBase = (contract.contractedPeriodCredits + attributedRowCredits).setScale(0);
            return 'Possible variance pending human review — net unexplained residual after row-level reconciliation: '
                + 'period billed credits (' + contract.billedPeriodCredits.setScale(0) + ') exceeded Order Form baseline ('
                + contract.contractedPeriodCredits.setScale(0) + ') by ' + totalExcessCredits.setScale(0)
                + ' total excess credits; ' + attributedRowCredits.setScale(0)
                + ' credits are already attributed to row-level findings (adjusted reconciliation base '
                + adjustedBase + '), leaving ' + residualCredits.setScale(0)
                + ' net unexplained residual credits at USD ' + rate.setScale(6)
                + '/credit. Verify invoice credits and adjustments.';
        }
        return 'Possible variance pending human review — period control total: period billed credits ('
            + contract.billedPeriodCredits.setScale(0) + ') exceeded Order Form baseline ('
            + contract.contractedPeriodCredits.setScale(0) + ') by ' + residualCredits.setScale(0)
            + ' credits at USD ' + rate.setScale(6) + '/credit. Verify invoice credits and adjustments.';
    }

    private static ContractRates resolveContractRates(InvoiceDisputeAuditService.OrderFormContract contract) {
        InvoiceDisputeAuditService.OrderFormContract safe =
            contract == null ? new InvoiceDisputeAuditService.OrderFormContract() : contract;
        ContractRates rates = new ContractRates();
        rates.orderFormReference = safe.orderFormReference;
        rates.usdPerCredit = positiveOrDefault(safe.contractedUsdPerCredit, InvoiceDisputeAuditService.DEFAULT_CONTRACT_USD_PER_CREDIT);
        rates.sandboxStd = positiveOrDefault(safe.sandboxCreditsPerAction, InvoiceDisputeAuditService.SANDBOX_CONTRACT_CREDITS);
        rates.sandboxVoice = positiveOrDefault(safe.sandboxVoiceCreditsPerAction, InvoiceDisputeAuditService.SANDBOX_VOICE_CONTRACT_CREDITS);
        rates.cxiBundled = safe.cxiBundledWithAgentforce;
        return rates;
    }

    private static void evaluateSingleRow(
        DigitalWalletTelemetryService.TelemetryUsageRow row,
        RowEvaluationContext ctx
    ) {
        if (String.isNotBlank(row.correlationKey)) {
            String cKey = row.correlationKey.trim();
            if (!ctx.byCorrelationKey.containsKey(cKey)) {
                ctx.byCorrelationKey.put(cKey, new List<DigitalWalletTelemetryService.TelemetryUsageRow>());
            }
            ctx.byCorrelationKey.get(cKey).add(row);
        }

        RowMetrics metrics = new RowMetrics();
        metrics.row = row;
        metrics.hasVerifiedActionCount = (row.actionCount != null && row.actionCount > 0);
        metrics.actions = metrics.hasVerifiedActionCount ? row.actionCount : null;
        metrics.billedCredits = row.creditsConsumed == null ? 0 : row.creditsConsumed;
        metrics.billedRate = (row.billedUnitPriceUsd != null && row.billedUnitPriceUsd > 0)
            ? row.billedUnitPriceUsd
            : null;

        checkRateRegression(metrics, ctx);
        checkSandboxRate(metrics, ctx);
        checkTriggerCascade(metrics, ctx);
    }

    private static void checkRateRegression(RowMetrics m, RowEvaluationContext ctx) {
        if (m.billedRate == null || m.billedRate <= (ctx.rates.usdPerCredit * 1.01)) {
            return;
        }
        // MW-20 REV-0011: Require a comparable credit unit before applying per-credit Order Form tariff!
        if (isExplicitNonCreditUnit(m.row)) {
            return;
        }
        if (!hasDemonstrableCreditUnit(m.row)) {
            if (m.billedCredits > 0) {
                addUnquantifiedReviewItem(
                    m,
                    ctx,
                    'DATA360_REGRESSION',
                    'Unquantified pending evidence: unit rate USD ' + m.billedRate.setScale(6)
                        + ' exceeds per-credit Order Form baseline USD ' + ctx.rates.usdPerCredit.setScale(6)
                        + '/credit, but row lacks demonstrable credit unitType. Variance NOT quantified until meter unit is verified.'
                );
            }
            return;
        }
        Decimal overchargeUsd = (m.billedCredits * (m.billedRate - ctx.rates.usdPerCredit)).setScale(2);
        Decimal equivalentCreditsAtContractRate = (overchargeUsd / ctx.rates.usdPerCredit).setScale(4);
        InvoiceDisputeEvidenceHelper.DiscrepancyInput input = initRowInput(m, ctx, 'DATA360_REGRESSION');
        input.severity = overchargeUsd >= 1000 ? 'CRITICAL' : 'HIGH';
        // MW-20 REV-0012: Preserve exact measured billed credits; record monetary unit-price overcharge separately (0 credit quantity variance).
        input.contractedCredits = m.billedCredits.setScale(4);
        input.billedCredits = m.billedCredits.setScale(4);
        input.varianceCredits = 0;
        input.disputedUsd = overchargeUsd;
        input.summary = 'Possible variance pending human review — monetary unit-rate deviation (0 credit quantity variance): '
            + 'telemetry rate USD ' + m.billedRate.setScale(6) + '/credit vs Order Form baseline USD '
            + ctx.rates.usdPerCredit.setScale(6) + '/credit on ' + m.row.eventDate + ' across '
            + m.billedCredits.setScale(0) + ' measured billed credits (monetary overcharge USD '
            + overchargeUsd.setScale(2) + '; reference credit-equivalent at contract rate: '
            + equivalentCreditsAtContractRate.setScale(0) + ' credits).';
        ctx.discrepancies.add(InvoiceDisputeEvidenceHelper.buildDiscrepancyRecord(input));
    }

    private static void checkSandboxRate(RowMetrics m, RowEvaluationContext ctx) {
        if (!String.valueOf(m.row.environmentType).toUpperCase().contains('SANDBOX')) {
            return;
        }
        // Skip rows explicitly classified as non-Flex-Credit (Data 360, CXI, Minutes, Storage) or non-standard/voice actions.
        if (isExplicitNonFlexUnit(m.row) || isExplicitNonSandboxActionType(m.row)) {
            return;
        }
        Boolean unitDemonstrable = hasDemonstrableFlexUnit(m.row);
        Boolean actionOk = isCompatibleSandboxActionType(m.row);
        if (!m.hasVerifiedActionCount || !unitDemonstrable || !actionOk) {
            if (m.billedCredits > 0) {
                addUnquantifiedReviewItem(
                    m,
                    ctx,
                    'SANDBOX_BILLED_AS_PROD',
                    'Unquantified pending evidence: Sandbox row (' + m.billedCredits.setScale(0)
                        + ' billed credits) lacks verified action count, demonstrable Flex Credit unitType, or explicit '
                        + 'Flex Credit action classification in DLO SELECT. Variance NOT quantified until verified.'
                );
            }
            return;
        }
        Decimal expectedPerAction = String.valueOf(m.row.actionType).toUpperCase().contains('VOICE')
            ? ctx.rates.sandboxVoice
            : ctx.rates.sandboxStd;
        Decimal expectedCredits = (m.actions * expectedPerAction).setScale(4);
        Decimal varianceCredits = Math.max(0, m.billedCredits - expectedCredits - m.claimedVarianceCredits).setScale(4);
        if ((m.billedCredits / m.actions) <= (expectedPerAction + 0.5) || varianceCredits <= 0) {
            return;
        }
        m.claimedVarianceCredits += varianceCredits;
        Decimal disputedUsd = (varianceCredits * ctx.rates.usdPerCredit).setScale(2);
        InvoiceDisputeEvidenceHelper.DiscrepancyInput input = initRowInput(m, ctx, 'SANDBOX_BILLED_AS_PROD');
        input.severity = disputedUsd >= 500 ? 'HIGH' : 'MEDIUM';
        input.contractedCredits = expectedCredits;
        input.billedCredits = m.billedCredits;
        input.varianceCredits = varianceCredits;
        input.disputedUsd = disputedUsd;
        input.summary = 'Possible variance pending human review — sandbox rate: metered at '
            + (m.billedCredits / m.actions).setScale(2) + ' credits/action vs reference '
            + expectedPerAction + ' credits/action across ' + m.actions.setScale(0) + ' sandbox executions.';
        ctx.discrepancies.add(InvoiceDisputeEvidenceHelper.buildDiscrepancyRecord(input));
    }

    private static void checkTriggerCascade(RowMetrics m, RowEvaluationContext ctx) {
        String actionUpper = String.isBlank(m.row.actionType) ? '' : m.row.actionType.trim().toUpperCase();
        if (!actionUpper.contains('SIMPLE') || isExplicitNonFlexUnit(m.row)) {
            return;
        }
        if (!m.hasVerifiedActionCount || !hasDemonstrableFlexUnit(m.row) || m.row.triggeredDownstreamFlow == null) {
            if (m.billedCredits > 0) {
                addUnquantifiedReviewItem(
                    m,
                    ctx,
                    'TRIGGER_10X_OVERCHARGE',
                    'Unquantified pending evidence: SIMPLE_TOPIC_FLOW row (' + m.billedCredits.setScale(0)
                        + ' billed credits) lacks verified action count, demonstrable Flex Credit unitType, or explicit '
                        + 'downstream cascade state (TriggeredFlow true/false). Variance NOT quantified.'
                );
            }
            return;
        }
        // MW-20: Apply the EXACT same contractual Flex_Credit_Rate_Card__mdt cascade rule as FinOpsGuardrailPolicyHelper!
        Decimal expectedCredits = resolveSimpleFlowExpectedCredits(m, ctx);
        Decimal expectedPerAction = (expectedCredits / m.actions).setScale(4);
        Decimal varianceCredits = Math.max(0, m.billedCredits - expectedCredits - m.claimedVarianceCredits).setScale(4);
        if ((m.billedCredits / m.actions) <= (expectedPerAction + 0.5) || varianceCredits <= 0) {
            return;
        }
        m.claimedVarianceCredits += varianceCredits;
        Decimal disputedUsd = (varianceCredits * ctx.rates.usdPerCredit).setScale(2);
        InvoiceDisputeEvidenceHelper.DiscrepancyInput input = initRowInput(m, ctx, 'TRIGGER_10X_OVERCHARGE');
        input.severity = disputedUsd >= 1000 ? 'CRITICAL' : 'HIGH';
        input.contractedCredits = expectedCredits;
        input.billedCredits = m.billedCredits;
        input.varianceCredits = varianceCredits;
        input.disputedUsd = disputedUsd;
        input.summary = 'Possible variance pending human review — SIMPLE_TOPIC_FLOW metered at '
            + (m.billedCredits / m.actions).setScale(1) + ' credits/action vs contractual '
            + expectedPerAction.setScale(1) + ' credits/action (triggeredDownstreamFlow='
            + String.valueOf(m.row.triggeredDownstreamFlow == true) + '). Confirm rate card tier before disputing.';
        ctx.discrepancies.add(InvoiceDisputeEvidenceHelper.buildDiscrepancyRecord(input));
    }

    private static Decimal resolveSimpleFlowExpectedCredits(RowMetrics m, RowEvaluationContext ctx) {
        Boolean cascaded = (m.row.triggeredDownstreamFlow == true);
        Map<String, Flex_Credit_Rate_Card__mdt> cards = ctx.rateCardsByType;
        if (cards != null && cards.containsKey('simple_topic_flow')) {
            FinOpsGuardrailPolicyHelper.CreditEstimateInput estInput =
                new FinOpsGuardrailPolicyHelper.CreditEstimateInput();
            estInput.actionType = 'SIMPLE_TOPIC_FLOW';
            estInput.units = m.actions;
            estInput.hasTriggerCascade = cascaded;
            estInput.ratesByType = cards;
            return FinOpsGuardrailPolicyHelper.calculateCreditEstimate(estInput).credits;
        }
        Decimal multiplier = cascaded ? DEFAULT_SIMPLE_CASCADE_MULTIPLIER : 1.0;
        return (DEFAULT_SIMPLE_BASE_CREDITS * multiplier * m.actions).setScale(4);
    }

    private static Boolean isExplicitNonCreditUnit(DigitalWalletTelemetryService.TelemetryUsageRow row) {
        if (String.isBlank(row.unitType)) {
            return false;
        }
        String u = row.unitType.trim().toUpperCase();
        return NON_CREDIT_UNIT_PATTERN.matcher(u).find();
    }

    private static Boolean hasDemonstrableCreditUnit(DigitalWalletTelemetryService.TelemetryUsageRow row) {
        if (isExplicitNonCreditUnit(row) || String.isBlank(row.unitType)) {
            return false;
        }
        String u = row.unitType.trim().toUpperCase();
        return FLEX_UNIT_PATTERN.matcher(u).find() && !NON_CREDIT_UNIT_PATTERN.matcher(u).find();
    }

    private static Boolean isExplicitNonFlexUnit(DigitalWalletTelemetryService.TelemetryUsageRow row) {
        String cat = String.isBlank(row.usageCategory) ? '' : row.usageCategory.trim().toUpperCase();
        if (String.isNotBlank(cat) && (cat.contains('DATA360') || cat.contains('CXI'))) {
            return true;
        }
        if (String.isBlank(row.unitType)) {
            return false;
        }
        String u = row.unitType.trim().toUpperCase();
        return NON_FLEX_UNIT_PATTERN.matcher(u).find();
    }

    private static Boolean hasDemonstrableFlexUnit(DigitalWalletTelemetryService.TelemetryUsageRow row) {
        if (isExplicitNonFlexUnit(row) || String.isBlank(row.unitType)) {
            return false;
        }
        String u = row.unitType.trim().toUpperCase();
        return FLEX_UNIT_PATTERN.matcher(u).find() && !NON_FLEX_UNIT_PATTERN.matcher(u).find();
    }

    private static Boolean isExplicitNonSandboxActionType(DigitalWalletTelemetryService.TelemetryUsageRow row) {
        if (String.isBlank(row.actionType)) {
            return false;
        }
        String a = row.actionType.trim().toUpperCase();
        return a.contains('SIMPLE')
            || a.contains('DATA360')
            || a.contains('CXI')
            || a.contains('DATA_STREAM')
            || a.contains('STORAGE');
    }

    private static Boolean isCompatibleSandboxActionType(DigitalWalletTelemetryService.TelemetryUsageRow row) {
        if (String.isBlank(row.actionType)) {
            return false;
        }
        String a = row.actionType.trim().toUpperCase();
        if (GENERIC_UNIT_ONLY_PATTERN.matcher(a).matches() || isExplicitNonSandboxActionType(row)) {
            return false;
        }
        return SANDBOX_ACTION_PATTERN.matcher(a).find();
    }

    private static void addUnquantifiedReviewItem(
        RowMetrics m,
        RowEvaluationContext ctx,
        String discrepancyType,
        String summary
    ) {
        InvoiceDisputeEvidenceHelper.DiscrepancyInput input = initRowInput(m, ctx, discrepancyType);
        input.severity = 'LOW';
        input.contractedCredits = null;
        input.billedCredits = m.billedCredits;
        input.varianceCredits = null;
        input.disputedUsd = null;
        input.summary = summary;
        ctx.discrepancies.add(InvoiceDisputeEvidenceHelper.buildDiscrepancyRecord(input));
    }

    private static InvoiceDisputeEvidenceHelper.DiscrepancyInput initRowInput(
        RowMetrics m,
        RowEvaluationContext ctx,
        String discrepancyType
    ) {
        InvoiceDisputeEvidenceHelper.DiscrepancyInput input = new InvoiceDisputeEvidenceHelper.DiscrepancyInput();
        input.auditPeriod = ctx.auditPeriod;
        input.discrepancyType = discrepancyType;
        input.resourceName = m.row.resourceApiName;
        input.costCenter = m.row.departmentCostCenter;
        input.orderFormRef = ctx.rates.orderFormReference;
        input.detectedAt = ctx.detectedAt;
        input.sourceRecordIds = new List<String>{
            String.valueOf(m.row.eventDate) + '|' + String.valueOf(m.row.resourceApiName) + '|' + String.valueOf(m.row.correlationKey)
        };
        return input;
    }

    private static Decimal positiveOrDefault(Decimal value, Decimal fallback) {
        return (value == null || value <= 0) ? fallback : value;
    }
}

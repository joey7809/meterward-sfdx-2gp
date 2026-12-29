/**
 * @description Row-level forensic billing reconciliation helper for InvoiceDisputeAuditService.
 *              Evaluates unit-price regressions, Sandbox-billed-as-Production overcharges,
 *              and 10x Flow/Trigger cascades, then delegates CXI double-billing correlation
 *              to InvoiceDisputeEvidenceHelper under strict with sharing.
 */
public with sharing class InvoiceDisputeAuditHelper {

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
        public Map<String, List<DigitalWalletTelemetryService.TelemetryUsageRow>> byCorrelationKey =
            new Map<String, List<DigitalWalletTelemetryService.TelemetryUsageRow>>();
        public List<FinOps_Invoice_Discrepancy__c> discrepancies = new List<FinOps_Invoice_Discrepancy__c>();
    }

    private class RowMetrics {
        public DigitalWalletTelemetryService.TelemetryUsageRow row;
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
     * @return List of detected FinOps_Invoice_Discrepancy__c findings.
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

        for (DigitalWalletTelemetryService.TelemetryUsageRow row : rows) {
            evaluateSingleRow(row, ctx);
        }
        if (ctx.rates.cxiBundled == true) {
            InvoiceDisputeEvidenceHelper.evaluateCxiDoubleBilling(ctx);
        }
        return ctx.discrepancies;
    }

    private static ContractRates resolveContractRates(InvoiceDisputeAuditService.OrderFormContract contract) {
        InvoiceDisputeAuditService.OrderFormContract safe =
            (contract == null) ? new InvoiceDisputeAuditService.OrderFormContract() : contract;
        ContractRates rates = new ContractRates();
        rates.orderFormReference = safe.orderFormReference;
        rates.usdPerCredit = positiveOrDefault(
            safe.contractedUsdPerCredit,
            InvoiceDisputeAuditService.DEFAULT_CONTRACT_USD_PER_CREDIT
        );
        rates.sandboxStd = positiveOrDefault(
            safe.sandboxCreditsPerAction,
            InvoiceDisputeAuditService.SANDBOX_CONTRACT_CREDITS
        );
        rates.sandboxVoice = positiveOrDefault(
            safe.sandboxVoiceCreditsPerAction,
            InvoiceDisputeAuditService.SANDBOX_VOICE_CONTRACT_CREDITS
        );
        rates.cxiBundled = safe.cxiBundledWithAgentforce;
        return rates;
    }

    private static void evaluateSingleRow(
        DigitalWalletTelemetryService.TelemetryUsageRow row,
        RowEvaluationContext ctx
    ) {
        if (row == null) {
            return;
        }
        indexCorrelationRow(row, ctx.byCorrelationKey);

        RowMetrics metrics = new RowMetrics();
        metrics.row = row;
        metrics.actions = positiveOrDefault(row.actionCount, 1);
        metrics.billedCredits = row.creditsConsumed == null ? 0 : row.creditsConsumed;
        metrics.billedRate = positiveOrDefault(row.billedUnitPriceUsd, ctx.rates.usdPerCredit);

        checkRateRegression(metrics, ctx);
        checkSandboxRate(metrics, ctx);
        checkTriggerCascade(metrics, ctx);
    }

    private static void indexCorrelationRow(
        DigitalWalletTelemetryService.TelemetryUsageRow row,
        Map<String, List<DigitalWalletTelemetryService.TelemetryUsageRow>> byCorrelationKey
    ) {
        if (String.isBlank(row.correlationKey)) {
            return;
        }
        String cKey = row.correlationKey.trim();
        if (!byCorrelationKey.containsKey(cKey)) {
            byCorrelationKey.put(cKey, new List<DigitalWalletTelemetryService.TelemetryUsageRow>());
        }
        byCorrelationKey.get(cKey).add(row);
    }

    private static void checkRateRegression(RowMetrics m, RowEvaluationContext ctx) {
        if (m.billedRate <= (ctx.rates.usdPerCredit * 1.01)) {
            return;
        }
        Decimal overchargeUsd = (m.billedCredits * (m.billedRate - ctx.rates.usdPerCredit)).setScale(2);
        Decimal equivalentExcessCredits = (overchargeUsd / ctx.rates.usdPerCredit).setScale(4);

        InvoiceDisputeEvidenceHelper.DiscrepancyInput input = new InvoiceDisputeEvidenceHelper.DiscrepancyInput();
        input.auditPeriod = ctx.auditPeriod;
        input.discrepancyType = 'DATA360_REGRESSION';
        input.severity = overchargeUsd >= 1000 ? 'CRITICAL' : 'HIGH';
        input.resourceName = m.row.resourceApiName;
        input.costCenter = m.row.departmentCostCenter;
        input.contractedCredits = m.billedCredits;
        input.billedCredits = m.billedCredits + equivalentExcessCredits;
        input.varianceCredits = equivalentExcessCredits;
        input.disputedUsd = overchargeUsd;
        input.orderFormRef = ctx.rates.orderFormReference;
        input.summary = 'Unit rate regression detected: billed at USD ' + m.billedRate.setScale(6)
            + '/credit vs Order Form USD ' + ctx.rates.usdPerCredit.setScale(6)
            + '/credit on ' + m.row.eventDate + ' (' + m.billedCredits.setScale(0) + ' credits).';
        input.detectedAt = ctx.detectedAt;
        ctx.discrepancies.add(InvoiceDisputeEvidenceHelper.buildDiscrepancyRecord(input));
    }

    private static void checkSandboxRate(RowMetrics m, RowEvaluationContext ctx) {
        if (String.isBlank(m.row.environmentType)
            || !m.row.environmentType.toUpperCase().contains('SANDBOX')) {
            return;
        }
        Boolean isVoiceRow = String.isNotBlank(m.row.actionType)
            && m.row.actionType.toUpperCase().contains('VOICE');
        Decimal expectedPerAction = isVoiceRow ? ctx.rates.sandboxVoice : ctx.rates.sandboxStd;
        if ((m.billedCredits / m.actions) <= (expectedPerAction + 0.5)) {
            return;
        }
        Decimal expectedCredits = (m.actions * expectedPerAction).setScale(4);
        Decimal varianceCredits = Math.max(0, m.billedCredits - expectedCredits - m.claimedVarianceCredits).setScale(4);
        if (varianceCredits <= 0) {
            return;
        }
        m.claimedVarianceCredits += varianceCredits;
        Decimal disputedUsd = (varianceCredits * ctx.rates.usdPerCredit).setScale(2);

        InvoiceDisputeEvidenceHelper.DiscrepancyInput input = new InvoiceDisputeEvidenceHelper.DiscrepancyInput();
        input.auditPeriod = ctx.auditPeriod;
        input.discrepancyType = 'SANDBOX_BILLED_AS_PROD';
        input.severity = disputedUsd >= 500 ? 'HIGH' : 'MEDIUM';
        input.resourceName = m.row.resourceApiName;
        input.costCenter = m.row.departmentCostCenter;
        input.contractedCredits = expectedCredits;
        input.billedCredits = m.billedCredits;
        input.varianceCredits = varianceCredits;
        input.disputedUsd = disputedUsd;
        input.orderFormRef = ctx.rates.orderFormReference;
        input.summary = 'Sandbox environment metered at ' + (m.billedCredits / m.actions).setScale(2)
            + ' credits/action vs contractual ' + expectedPerAction
            + ' credits/action across ' + m.actions.setScale(0) + ' sandbox executions.';
        input.detectedAt = ctx.detectedAt;
        ctx.discrepancies.add(InvoiceDisputeEvidenceHelper.buildDiscrepancyRecord(input));
    }

    private static void checkTriggerCascade(RowMetrics m, RowEvaluationContext ctx) {
        if (m.row.triggeredDownstreamFlow != true || String.isBlank(m.row.actionType)) {
            return;
        }
        if (!m.row.actionType.toUpperCase().contains('SIMPLE') || (m.billedCredits / m.actions) < 18.0) {
            return;
        }
        Decimal expectedCredits = (m.actions * 2.0).setScale(4);
        Decimal varianceCredits = Math.max(0, m.billedCredits - expectedCredits - m.claimedVarianceCredits).setScale(4);
        if (varianceCredits <= 0) {
            return;
        }
        m.claimedVarianceCredits += varianceCredits;
        Decimal disputedUsd = (varianceCredits * ctx.rates.usdPerCredit).setScale(2);

        InvoiceDisputeEvidenceHelper.DiscrepancyInput input = new InvoiceDisputeEvidenceHelper.DiscrepancyInput();
        input.auditPeriod = ctx.auditPeriod;
        input.discrepancyType = 'TRIGGER_10X_OVERCHARGE';
        input.severity = disputedUsd >= 1000 ? 'CRITICAL' : 'HIGH';
        input.resourceName = m.row.resourceApiName;
        input.costCenter = m.row.departmentCostCenter;
        input.contractedCredits = expectedCredits;
        input.billedCredits = m.billedCredits;
        input.varianceCredits = varianceCredits;
        input.disputedUsd = disputedUsd;
        input.orderFormRef = ctx.rates.orderFormReference;
        input.summary = 'Simple topic action escalated 10x (' + (m.billedCredits / m.actions).setScale(1)
            + ' credits/action) due to unguarded downstream Flow/Apex trigger.';
        input.detectedAt = ctx.detectedAt;
        ctx.discrepancies.add(InvoiceDisputeEvidenceHelper.buildDiscrepancyRecord(input));
    }

    private static Decimal positiveOrDefault(Decimal value, Decimal fallback) {
        return (value == null || value <= 0) ? fallback : value;
    }
}

/**
 * @description Top-level period invoice reconciliation outcome DTO returned by
 *              FinOpsCommandController.runInvoiceReconciliation (MW-20, MW-22).
 *              Propagates explicit DLO telemetry status and completeness alongside
 *              independent contract-totals verification so LWC never conflates
 *              page-2 errors, truncated reads, or NO_DATA with a clean complete reconciliation.
 */
public with sharing class FinOpsReconciliationResultDto {
    /** @description Reconciled billing period formatted as YYYY-MM. */
    @AuraEnabled public String auditPeriod { get; set; }
    /** @description Customer Order Form reference evaluated during reconciliation. */
    @AuraEnabled public String orderFormRef { get; set; }
    /** @description Explicit DLO telemetry status: OK, NO_DATA, PARTIAL_TRUNCATED, STALE_DATA, INSUFFICIENT_PERMISSION, or ERROR. */
    @AuraEnabled public String telemetryStatus { get; set; }
    /** @description Diagnostic detail explaining telemetry completion, truncation, permission, or error state. */
    @AuraEnabled public String telemetryDetail { get; set; }
    /** @description True ONLY when DLO telemetry completed cleanly without truncation, staleness, or error. */
    @AuraEnabled public Boolean telemetryComplete { get; set; }
    /** @description True when DLO usage-based variance rules ran over a complete telemetry window. */
    @AuraEnabled public Boolean usageReconciliationExecuted { get; set; }
    /** @description True when independent contracted-vs-billed invoice totals were evaluated. */
    @AuraEnabled public Boolean contractTotalsEvaluated { get; set; }
    /** @description Count of persisted variance findings flagged for human review. */
    @AuraEnabled public Integer findingCount { get; set; }
    /** @description Persisted FinOpsInvoiceDiscrepancyDto items flagged for human review. */
    @AuraEnabled public List<FinOpsInvoiceDiscrepancyDto> findings { get; set; }

    /**
     * @description Initializes safe incomplete defaults until explicitly confirmed by reconciliation.
     */
    public FinOpsReconciliationResultDto() {
        this.telemetryStatus = 'NO_DATA';
        this.telemetryComplete = false;
        this.usageReconciliationExecuted = false;
        this.contractTotalsEvaluated = false;
        this.findingCount = 0;
        this.findings = new List<FinOpsInvoiceDiscrepancyDto>();
    }
}

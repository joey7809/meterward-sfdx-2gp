/**
 * @description Namespace-safe invoice variance review row DTO for invoiceDisputeAuditor LWC.
 *              Top-level DTO promoted out of FinOpsCommandController (MW-20, MW-22).
 */
public with sharing class FinOpsInvoiceDiscrepancyDto {
    /** @description Record Id of the FinOps_Invoice_Discrepancy__c record. */
    @AuraEnabled public String id { get; set; }
    /** @description Auto-number name of the invoice discrepancy record. */
    @AuraEnabled public String name { get; set; }
    /** @description Audited billing period formatted as YYYY-MM. */
    @AuraEnabled public String auditPeriod { get; set; }
    /** @description Variance classification (e.g., POTENTIAL_OVERLAP_NEEDS_REVIEW, DATA360_REGRESSION). */
    @AuraEnabled public String discrepancyType { get; set; }
    /** @description Review posture tag noting human verification is required before vendor dispute. */
    @AuraEnabled public String reviewClassification { get; set; }
    /** @description Discrepancy severity (CRITICAL, HIGH, MEDIUM, LOW). */
    @AuraEnabled public String severity { get; set; }
    /** @description Workflow status (DETECTED, UNDER_REVIEW, DISPUTE_PACK_READY, RESOLVED_CREDITED). */
    @AuraEnabled public String status { get; set; }
    /** @description API name of the affected agent or Data 360 resource. */
    @AuraEnabled public String resourceApiName { get; set; }
    /** @description Department cost-center code impacted by the variance. */
    @AuraEnabled public String departmentCostCenter { get; set; }
    /** @description Expected Flex Credits calculated under Order Form contract terms (raw contractual baseline). */
    @AuraEnabled public Decimal contractedCredits { get; set; }
    /** @description Credit variance already attributed to row-level findings in the same period (for period net residuals, MW-20). */
    @AuraEnabled public Decimal attributedRowVarianceCredits { get; set; }
    /** @description Adjusted reconciliation base (contractedCredits + attributedRowVarianceCredits) distinct from contractual baseline (MW-20). */
    @AuraEnabled public Decimal adjustedReconciliationBaseCredits { get; set; }
    /** @description Actual Flex Credits observed in billing telemetry or invoice input. */
    @AuraEnabled public Decimal billedCredits { get; set; }
    /** @description Positive credit variance pending review (billed minus contracted). */
    @AuraEnabled public Decimal varianceCredits { get; set; }
    /** @description Estimated USD variance pending human verification. */
    @AuraEnabled public Decimal disputedAmountUsd { get; set; }
    /** @description Governing customer Order Form reference identifier. */
    @AuraEnabled public String orderFormReference { get; set; }
    /** @description SHA-256 payload integrity digest covering canonical packet attributes. */
    @AuraEnabled public String evidenceHash { get; set; }
    /** @description Narrative summarizing telemetry variance for human review. */
    @AuraEnabled public String evidenceSummary { get; set; }
    /** @description UTC timestamp when the variance record was created. */
    @AuraEnabled public Datetime detectedAt { get; set; }
}

/**
 * @description Aggregate monthly CFO Chargeback Matrix and illustrative contract optimizer DTO.
 *              Top-level DTO promoted out of FinOpsCommandController (MW-18, MW-19, MW-22).
 */
public with sharing class FinOpsChargebackMatrixDto {
    /** @description Normalized YYYY-MM billing period. */
    @AuraEnabled public String billingPeriod { get; set; }
    /** @description Inclusive FOCUS 1.0 UTC start timestamp (YYYY-MM-01T00:00:00Z). */
    @AuraEnabled public String billingPeriodStart { get; set; }
    /** @description Exclusive FOCUS 1.0 UTC end timestamp (first day of next month). */
    @AuraEnabled public String billingPeriodEnd { get; set; }
    /** @description Total agent actions across all chargeback rows (null when no rows have measured actions). */
    @AuraEnabled public Decimal totalActions { get; set; }
    /** @description Allocated USD cost strictly across rows with positive measured action counts (MW-18). */
    @AuraEnabled public Decimal measuredActionsCostUsd { get; set; }
    /** @description Count of chargeback rows with positive measured action counts (MW-18). */
    @AuraEnabled public Integer measuredActionRowCount { get; set; }
    /** @description Count of chargeback rows missing measured action counts or zero denominator (MW-18). */
    @AuraEnabled public Integer unmeasuredActionRowCount { get; set; }
    /** @description Aggregate provenance source across rows: TELEMETRY_DLO, ESTIMATED_DECISION_ATTEMPT, MIXED_DLO_AND_ESTIMATED, or NONE (MW-18). */
    @AuraEnabled public String allocationSource { get; set; }
    /** @description Total pre-execution guardrail decision attempts from non-DLO fallback rows (never counted as measured actions). */
    @AuraEnabled public Decimal totalEstimatedAttempts { get; set; }
    /** @description Estimated USD spend originating strictly from non-DLO DECISION_ATTEMPT fallback rows (MW-18). */
    @AuraEnabled public Decimal estimatedFallbackCostUsd { get; set; }
    /** @description Total Flex Credits across all chargeback rows. */
    @AuraEnabled public Decimal totalFlexCredits { get; set; }
    /** @description Total allocated USD spend across all chargeback rows. */
    @AuraEnabled public Decimal totalAllocatedCostUsd { get; set; }
    /** @description Total Flex Credits lacking department attribution (aggregated under UNATTRIBUTED). */
    @AuraEnabled public Decimal totalUnattributedCredits { get; set; }
    /** @description Total USD spend lacking department attribution (aggregated under UNATTRIBUTED). */
    @AuraEnabled public Decimal totalUnattributedUsd { get; set; }
    /** @description Total monthly budget in USD across all chargeback rows. */
    @AuraEnabled public Decimal totalBudgetUsd { get; set; }
    /** @description Total budget variance in USD (allocated minus budget). */
    @AuraEnabled public Decimal totalVarianceUsd { get; set; }
    /** @description Basis tag distinguishing illustrative estimates from contractual pricing. */
    @AuraEnabled public String comparisonBasis { get; set; }
    /** @description Transparent summary of configurable modeling assumptions applied. */
    @AuraEnabled public String modelAssumptionsSummary { get; set; }
    /** @description Illustrative annualized cost under Flex Credits Pay-As-You-Go. */
    @AuraEnabled public Decimal flexPayGoAnnualUsd { get; set; }
    /** @description Illustrative annualized cost under Flex Credits Commit Pack. */
    @AuraEnabled public Decimal flexCommitAnnualUsd { get; set; }
    /** @description Illustrative annualized cost under Profile Pricing / UE add-on. */
    @AuraEnabled public Decimal profilePricingAnnualUsd { get; set; }
    /** @description Illustrative annualized floor threshold for an AELA Enterprise agreement. */
    @AuraEnabled public Decimal aelaThresholdAnnualUsd { get; set; }
    /** @description Illustrative lowest-cost contract model code under configured assumptions. */
    @AuraEnabled public String recommendedContractModel { get; set; }
    /** @description Illustrative annual savings in USD versus Pay-As-You-Go assumptions. */
    @AuraEnabled public Decimal estimatedAnnualSavingsUsd { get; set; }
    /** @description Export label noting invoice reconciliation requirement before ERP import. */
    @AuraEnabled public String exportDisclaimer { get; set; }
    /** @description Formula-safe Estimated Allocation CSV (FOCUS-aligned) payload. */
    @AuraEnabled public String focusCsvContent { get; set; }
    /** @description Individual per-department chargeback allocation rows. */
    @AuraEnabled public List<FinOpsChargebackRowDto> rows { get; set; }
}

/**
 * @description Per-cost-center monthly chargeback allocation row DTO for cfoChargebackMatrix LWC.
 *              Top-level DTO promoted out of FinOpsCommandController (MW-22).
 */
public with sharing class FinOpsChargebackRowDto {
    /** @description Record Id of the FinOps_Chargeback_Snapshot__c snapshot. */
    @AuraEnabled public String id { get; set; }
    /** @description Billing period formatted as YYYY-MM. */
    @AuraEnabled public String snapshotPeriod { get; set; }
    /** @description Department cost-center code (or UNATTRIBUTED when missing). */
    @AuraEnabled public String departmentCostCenter { get; set; }
    /** @description Business unit name mapped to the cost center. */
    @AuraEnabled public String businessUnit { get; set; }
    /** @description Target BotDefinition or Agentforce API name. */
    @AuraEnabled public String botApiName { get; set; }
    /** @description Total agent actions allocated to this row. */
    @AuraEnabled public Decimal totalActions { get; set; }
    /** @description Allocated USD spend strictly from underlying rows with positive measured actions (MW-18). */
    @AuraEnabled public Decimal measuredActionsCostUsd { get; set; }
    /** @description Underlying row count carrying positive measured action counts (MW-18). */
    @AuraEnabled public Integer measuredActionRows { get; set; }
    /** @description Underlying row count missing measured action counts or zero denominator (MW-18). */
    @AuraEnabled public Integer unmeasuredActionRows { get; set; }
    /** @description Provenance tag separating TELEMETRY_DLO from pre-execution ESTIMATED_DECISION_ATTEMPT (MW-18). */
    @AuraEnabled public String allocationSource { get; set; }
    /** @description Pre-execution Layer 1 guardrail attempt count when using non-DLO audit fallback (MW-18). */
    @AuraEnabled public Decimal estimatedAttemptCount { get; set; }
    /** @description Total Flex Credits allocated to this row. */
    @AuraEnabled public Decimal totalFlexCredits { get; set; }
    /** @description Allocated USD spend for the billing period. */
    @AuraEnabled public Decimal allocatedCostUsd { get; set; }
    /** @description Monthly department budget in USD. */
    @AuraEnabled public Decimal budgetUsd { get; set; }
    /** @description Budget variance in USD (allocated minus budget). */
    @AuraEnabled public Decimal varianceUsd { get; set; }
    /** @description Illustrative annual Flex model projection for this row. */
    @AuraEnabled public Decimal flexAnnualUsd { get; set; }
    /** @description Illustrative annual Profile Pricing projection for this row. */
    @AuraEnabled public Decimal profileAnnualUsd { get; set; }
    /** @description Illustrative annual AELA floor benchmark for this row. */
    @AuraEnabled public Decimal aelaFloorUsd { get; set; }
    /** @description Illustrative lowest-cost contract model token for this workload. */
    @AuraEnabled public String recommendedContractModel { get; set; }
    /** @description Deterministic FOCUS-aligned export key. */
    @AuraEnabled public String focusExportKey { get; set; }
    /** @description True when usage lacked department attribution and was aggregated as UNATTRIBUTED. */
    @AuraEnabled public Boolean isUnattributed { get; set; }
}

/**
 * @description Namespace-safe audit log row DTO rendered in Command Center activity tables.
 *              Top-level LWC-compatible DTO promoted out of FinOpsCommandController (MW-22).
 */
public with sharing class FinOpsAuditLogDto {
    /** @description Record Id of the FinOps_Audit_Log__c row. */
    @AuraEnabled public String id { get; set; }
    /** @description Auto-number name of the audit log record. */
    @AuraEnabled public String name { get; set; }
    /** @description Target BotDefinition or Agentforce API name. */
    @AuraEnabled public String botApiName { get; set; }
    /** @description Event classification (e.g., GUARDRAIL_ALLOW, GUARDRAIL_BLOCK). */
    @AuraEnabled public String eventType { get; set; }
    /** @description Severity classification (INFO, WARNING, CRITICAL). */
    @AuraEnabled public String severity { get; set; }
    /** @description Enforcement or telemetry action taken by MeterWard. */
    @AuraEnabled public String actionTaken { get; set; }
    /** @description Execution layer identifier (Layer 1, Layer 2, Layer 3, UI). */
    @AuraEnabled public String executionLayer { get; set; }
    /** @description Flex Credits observed for the event. */
    @AuraEnabled public Decimal creditsObserved { get; set; }
    /** @description Estimated USD cost associated with observed credits. */
    @AuraEnabled public Decimal estimatedCostUsd { get; set; }
    /** @description Measured guardrail execution latency in milliseconds. */
    @AuraEnabled public Long latencyMs { get; set; }
    /** @description UTC timestamp when the audit event occurred. */
    @AuraEnabled public Datetime occurredAt { get; set; }
}

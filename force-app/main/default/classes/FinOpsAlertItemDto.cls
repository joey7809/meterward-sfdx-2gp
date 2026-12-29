/**
 * @description Active alert item DTO displayed in the FinOps Command Center executive feed.
 *              Top-level LWC-compatible DTO promoted out of FinOpsCommandController (MW-22).
 */
public with sharing class FinOpsAlertItemDto {
    /** @description Record Id of the underlying FinOps_Audit_Log__c event. */
    @AuraEnabled public String id { get; set; }
    /** @description Alert severity level (CRITICAL or WARNING). */
    @AuraEnabled public String severity { get; set; }
    /** @description Target BotDefinition or Agentforce API name. */
    @AuraEnabled public String botApiName { get; set; }
    /** @description Human-readable action or incident summary. */
    @AuraEnabled public String message { get; set; }
    /** @description UTC timestamp when the alert event occurred. */
    @AuraEnabled public Datetime occurredAt { get; set; }
}

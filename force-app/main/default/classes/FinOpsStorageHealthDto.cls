/**
 * @description Salesforce Data Storage health and retention metrics DTO for MeterWard custom objects.
 *              Top-level LWC-compatible DTO promoted out of FinOpsCommandController (MW-22).
 */
public with sharing class FinOpsStorageHealthDto {
    /** @description Bounded count of FinOps_Audit_Log__c rows visible to the user. */
    @AuraEnabled public Integer auditLogCount { get; set; }
    /** @description Bounded count of FinOps_Chargeback_Snapshot__c rows. */
    @AuraEnabled public Integer chargebackRowCount { get; set; }
    /** @description Bounded count of FinOps_Invoice_Discrepancy__c rows. */
    @AuraEnabled public Integer discrepancyCount { get; set; }
    /** @description Combined count of tracked MeterWard custom object records. */
    @AuraEnabled public Integer totalRecordsCount { get; set; }
    /** @description Estimated Salesforce Data Storage usage in kilobytes (2 KB/record). */
    @AuraEnabled public Integer estimatedStorageKb { get; set; }
    /** @description Active INFO telemetry retention window in days (enforced >= 35-day floor). */
    @AuraEnabled public Integer retentionDays { get; set; }
    /** @description True when auditLogCount reached the bounded query cap of 10,000 rows. */
    @AuraEnabled public Boolean countCapped { get; set; }
    /** @description True when the running user has delete permission to run storage purge. */
    @AuraEnabled public Boolean canRunStoragePurge { get; set; }
    /** @description Storage health badge (OPTIMAL or PRUNE_RECOMMENDED). */
    @AuraEnabled public String healthStatus { get; set; }
}

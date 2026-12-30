/**
 * @description Structured Invoice Review & Evidence Packet DTO for export in invoiceDisputeAuditor LWC.
 *              Top-level DTO promoted out of FinOpsCommandController (MW-20, MW-22).
 */
public with sharing class FinOpsDisputePacketDto {
    /** @description Unique identifier derived from the canonical SHA-256 payload digest. */
    @AuraEnabled public String packetId { get; set; }
    /** @description Customer Order Form reference included in the evidence packet. */
    @AuraEnabled public String orderFormRef { get; set; }
    /** @description UTC timestamp when the evidence packet was assembled. */
    @AuraEnabled public Datetime generatedAt { get; set; }
    /** @description Number of variance records bundled in the packet. */
    @AuraEnabled public Integer discrepancyCount { get; set; }
    /** @description Number of bundled records carrying quantified USD variance amounts (MW-22). */
    @AuraEnabled public Integer quantifiedCount { get; set; }
    /** @description Number of bundled records remaining unquantified pending evidence (MW-22). */
    @AuraEnabled public Integer unquantifiedCount { get; set; }
    /** @description Total USD variance across quantified bundled items (null when all items are unquantified). */
    @AuraEnabled public Decimal totalDisputedUsd { get; set; }
    /** @description SHA-256 hex digest computed over the full canonical packet payload. */
    @AuraEnabled public String combinedEvidenceHash { get; set; }
    /** @description Honest provenance label explaining SHA-256 scope (export consistency only). */
    @AuraEnabled public String hashIntegrityLabel { get; set; }
    /** @description MeterWard reconciliation rule version embedded in the canonical digest. */
    @AuraEnabled public String ruleVersion { get; set; }
    /** @description Formatted Markdown review brief for internal finance sign-off. */
    @AuraEnabled public String markdownReport { get; set; }
    /** @description Pretty-printed canonical JSON payload for archival. */
    @AuraEnabled public String jsonPayload { get; set; }
}

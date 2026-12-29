/**
 * @description Digital Wallet consumption card summary DTO surfaced in FinOps Command Center.
 *              Top-level LWC-compatible DTO avoiding inner-class Apex serialization (MW-22).
 */
public with sharing class FinOpsWalletCardDto {
    /** @description True when Digital Wallet telemetry returned verified card data. */
    @AuraEnabled public Boolean available { get; set; }
    /** @description Target consumption card identifier (e.g., FLEX_CREDITS). */
    @AuraEnabled public String cardType { get; set; }
    /** @description Honest verification status (VERIFIED, UNVERIFIED, or UNAVAILABLE). */
    @AuraEnabled public String status { get; set; }
    /** @description Total contracted Flex Credit entitlement reported by Digital Wallet. */
    @AuraEnabled public Decimal entitledCredits { get; set; }
    /** @description Total consumed Flex Credits reported by Digital Wallet. */
    @AuraEnabled public Decimal consumedCredits { get; set; }
    /** @description Remaining Flex Credits reported by Digital Wallet. */
    @AuraEnabled public Decimal remainingCredits { get; set; }
    /** @description Percentage of entitled Flex Credits consumed. */
    @AuraEnabled public Decimal burnPercentage { get; set; }
    /** @description Diagnostic note explaining wallet verification state or fallback behavior. */
    @AuraEnabled public String statusNote { get; set; }
    /** @description UTC timestamp when the Digital Wallet card snapshot was retrieved. */
    @AuraEnabled public Datetime retrievedAt { get; set; }
}

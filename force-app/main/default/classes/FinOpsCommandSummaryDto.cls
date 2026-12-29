/**
 * @description Executive Command Center KPI, posture, and telemetry summary DTO feeding
 *              finOpsCommandCenter LWC. Top-level DTO promoted out of FinOpsCommandController (MW-22).
 */
public with sharing class FinOpsCommandSummaryDto {
    /** @description Normalized lookback timeframe token (24H, 7D, 30D, QTD). */
    @AuraEnabled public String timeframe { get; set; }
    /** @description Average Flex Credit burn rate per hour over the effective window. */
    @AuraEnabled public Decimal burnRateCreditsPerHour { get; set; }
    /** @description Average USD burn rate per hour over the effective window. */
    @AuraEnabled public Decimal burnRateUsdPerHour { get; set; }
    /** @description Flex Credits consumed during the current UTC day. */
    @AuraEnabled public Decimal dailyCreditsConsumed { get; set; }
    /** @description Flex Credits consumed across the selected lookback window. */
    @AuraEnabled public Decimal windowCreditsConsumed { get; set; }
    /** @description Flex Credits attributed to Sandbox environments in the window. */
    @AuraEnabled public Decimal sandboxCreditsConsumed { get; set; }
    /** @description True when executing inside a Salesforce Sandbox org. */
    @AuraEnabled public Boolean sandboxOrgDetected { get; set; }
    /** @description Aggregate daily Flex Credit cap across active budget policies. */
    @AuraEnabled public Decimal dailyCreditCap { get; set; }
    /** @description Percentage utilization of the aggregate daily Flex Credit cap. */
    @AuraEnabled public Decimal dailyUtilizationPct { get; set; }
    /** @description Extrapolated 30-day monthly spend in USD at current burn rate. */
    @AuraEnabled public Decimal projectedMonthlyUsd { get; set; }
    /** @description Total count of active FinOps_Budget_Policy__mdt policies. */
    @AuraEnabled public Integer activePoliciesCount { get; set; }
    /** @description Count of active policies configured in MONITOR_ONLY mode. */
    @AuraEnabled public Integer observeOnlyPoliciesCount { get; set; }
    /** @description Count of active non-allowlisted policies enforcing HARD_STOP or HARD_STOP_AND_KILL. */
    @AuraEnabled public Integer enforcedHardStopCount { get; set; }
    /** @description Count of active policies marked as allowlisted critical workflows. */
    @AuraEnabled public Integer allowlistedPoliciesCount { get; set; }
    /** @description Count of agents whose Layer 1 circuit breaker is currently tripped. */
    @AuraEnabled public Integer trippedCircuitsCount { get; set; }
    /** @description Count of open forensic invoice discrepancies awaiting review. */
    @AuraEnabled public Integer openDiscrepanciesCount { get; set; }
    /** @description Total USD value of open invoice variances pending review. */
    @AuraEnabled public Decimal disputedAmountUsd { get; set; }
    /** @description Status badge for Layer 1 inline guardrails. */
    @AuraEnabled public String layer1Status { get; set; }
    /** @description Status badge for Layer 2 asynchronous BotVersion kill switch. */
    @AuraEnabled public String layer2Status { get; set; }
    /** @description Status badge for Layer 3 Digital Wallet and DLO telemetry. */
    @AuraEnabled public String layer3Status { get; set; }
    /** @description True when retention days are shorter than the requested lookback window (e.g., QTD). */
    @AuraEnabled public Boolean isPartialWindow { get; set; }
    /** @description UTC start timestamp of the requested lookback window. */
    @AuraEnabled public Datetime windowStartUtc { get; set; }
    /** @description Human-readable explanation of window start and retention coverage. */
    @AuraEnabled public String windowCoverageNote { get; set; }
    /** @description Digital Wallet consumption card summary DTO. */
    @AuraEnabled public FinOpsWalletCardDto wallet { get; set; }
    /** @description Salesforce Data Storage health summary DTO for MeterWard tables. */
    @AuraEnabled public FinOpsStorageHealthDto storageHealth { get; set; }
    /** @description Server-verified readiness checklist items derived from live org checks. */
    @AuraEnabled public List<FinOpsReadinessItemDto> readinessItems { get; set; }
    /** @description Up to 10 most recent CRITICAL/WARNING alerts. */
    @AuraEnabled public List<FinOpsAlertItemDto> activeAlerts { get; set; }
    /** @description Up to 25 most recent FinOps audit log entries. */
    @AuraEnabled public List<FinOpsAuditLogDto> recentAuditLogs { get; set; }
}

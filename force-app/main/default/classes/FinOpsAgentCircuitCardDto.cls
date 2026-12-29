/**
 * @description Per-agent circuit breaker card DTO feeding agentCircuitBreakerCard LWC.
 *              Top-level DTO promoted out of FinOpsCommandController (MW-22).
 */
public with sharing class FinOpsAgentCircuitCardDto {
    /** @description DeveloperName of the governing FinOps_Budget_Policy__mdt record. */
    @AuraEnabled public String policyDeveloperName { get; set; }
    /** @description Target BotDefinition or Agentforce API name. */
    @AuraEnabled public String botApiName { get; set; }
    /** @description Resolved active 18-character BotVersion Id, if available. */
    @AuraEnabled public String botVersionId { get; set; }
    /** @description Department or cost-center code assigned to the agent. */
    @AuraEnabled public String departmentCostCenter { get; set; }
    /** @description Policy enforcement mode (MONITOR_ONLY, SOFT_THROTTLE, HARD_STOP, HARD_STOP_AND_KILL). */
    @AuraEnabled public String actionMode { get; set; }
    /** @description True when Layer 2 BotVersion auto-deactivation is enabled on policy breach. */
    @AuraEnabled public Boolean autoKillEnabled { get; set; }
    /** @description True when this workflow is allowlisted from hard circuit stops. */
    @AuraEnabled public Boolean isAllowlisted { get; set; }
    /** @description Configured INFO telemetry retention window in days (enforced >= 35-day floor). */
    @AuraEnabled public Integer retentionDays { get; set; }
    /** @description True when the Layer 1 circuit breaker is currently tripped. */
    @AuraEnabled public Boolean isTripped { get; set; }
    /** @description Reason recorded when the circuit breaker tripped. */
    @AuraEnabled public String trippedReason { get; set; }
    /** @description UTC timestamp when the circuit breaker tripped. */
    @AuraEnabled public Datetime trippedAt { get; set; }
    /** @description Actions observed for this agent in the current UTC hour bucket. */
    @AuraEnabled public Integer hourlyActionsUsed { get; set; }
    /** @description Configured maximum hourly actions allowed under policy. */
    @AuraEnabled public Integer hourlyActionCap { get; set; }
    /** @description Percentage utilization of the hourly action cap. */
    @AuraEnabled public Decimal hourlyUtilizationPct { get; set; }
    /** @description Flex Credits consumed by this agent in the current UTC day bucket. */
    @AuraEnabled public Decimal dailyCreditsUsed { get; set; }
    /** @description Configured maximum daily Flex Credits allowed under policy. */
    @AuraEnabled public Decimal dailyCreditCap { get; set; }
    /** @description Percentage utilization of the daily Flex Credit cap. */
    @AuraEnabled public Decimal dailyUtilizationPct { get; set; }
    /** @description Display badge describing Layer 1 inline guardrail path. */
    @AuraEnabled public String inlineLatencyBadge { get; set; }
    /** @description Display badge describing Layer 2 asynchronous BotVersion deactivation queue. */
    @AuraEnabled public String deactivationLatencyBadge { get; set; }
    /** @description Active counter storage source (PLATFORM_CACHE or CUSTOM_SETTING_FALLBACK). */
    @AuraEnabled public String cacheSource { get; set; }
    /** @description True when the running user holds Emergency Kill Switch permission. */
    @AuraEnabled public Boolean canManageKillSwitch { get; set; }
}

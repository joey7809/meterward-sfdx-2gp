/**
 * @description Response DTO returned after manual circuit trip or reset actions from LWC.
 *              Top-level DTO promoted out of FinOpsCommandController (MW-22, MW-23).
 */
public with sharing class FinOpsCircuitActionDto {
    /** @description True when the circuit request or local reset was accepted. */
    @AuraEnabled public Boolean success { get; set; }
    /** @description Target BotDefinition or Agentforce API name. */
    @AuraEnabled public String botApiName { get; set; }
    /** @description Target BotVersion Id, if provided. */
    @AuraEnabled public String botVersionId { get; set; }
    /** @description Honest lifecycle status token (REQUESTED or LOCAL_RESET_COMPLETED). */
    @AuraEnabled public String status { get; set; }
    /** @description Async confirmation state (PENDING_BOTVERSION_CONFIRMATION or BOT_REACTIVATION_SEPARATE). */
    @AuraEnabled public String confirmationState { get; set; }
    /** @description Operator-facing confirmation message detailing next verification steps. */
    @AuraEnabled public String message { get; set; }
    /** @description Trace correlation identifier written to cache, events, and audit logs. */
    @AuraEnabled public String correlationId { get; set; }
    /** @description Elapsed synchronous controller execution time in milliseconds. */
    @AuraEnabled public Long latencyMs { get; set; }
}

/**
 * @description Structured outcome wrapper returned by IBotActivationGateway implementations
 *              when deactivating an Agentforce/Einstein BotVersion in Layer 2 (~1-3s).
 */
public with sharing class BotActivationResult {
    @AuraEnabled public Boolean success { get; set; }
    @AuraEnabled public String botVersionId { get; set; }
    @AuraEnabled public String botApiName { get; set; }
    @AuraEnabled public String previousStatus { get; set; }
    @AuraEnabled public String newStatus { get; set; }
    @AuraEnabled public String errorMessage { get; set; }
    @AuraEnabled public Long latencyMs { get; set; }

    public BotActivationResult() {
        this.success = false;
        this.latencyMs = 0;
    }
}

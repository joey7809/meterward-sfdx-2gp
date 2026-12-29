/**
 * @description Structured outcome wrapper returned by IBotActivationGateway implementations
 *              when deactivating an Agentforce/Einstein BotVersion in Layer 2 (~1-3s).
 */
public with sharing class BotActivationResult {
    /** @description True when the BotVersion deactivation succeeded. */
    @AuraEnabled public Boolean success { get; set; }
    /** @description Salesforce 18-character Id of the targeted BotVersion record. */
    @AuraEnabled public String botVersionId { get; set; }
    /** @description DeveloperName of the targeted BotDefinition / Agentforce agent. */
    @AuraEnabled public String botApiName { get; set; }
    /** @description Activation status observed prior to deactivation. */
    @AuraEnabled public String previousStatus { get; set; }
    /** @description Activation status resulting after deactivation attempt. */
    @AuraEnabled public String newStatus { get; set; }
    /** @description Sanitized error detail when deactivation did not succeed. */
    @AuraEnabled public String errorMessage { get; set; }
    /** @description Elapsed Layer 2 execution latency in milliseconds. */
    @AuraEnabled public Long latencyMs { get; set; }

    /**
     * @description Initializes a default failed activation result with zero latency.
     */
    public BotActivationResult() {
        this.success = false;
        this.latencyMs = 0;
    }
}

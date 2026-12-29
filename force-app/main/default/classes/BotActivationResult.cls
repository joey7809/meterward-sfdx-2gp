/**
 * @description Structured outcome wrapper returned by IBotActivationGateway implementations
 *              when deactivating an Agentforce or Einstein BotVersion in Layer 2.
 */
public with sharing class BotActivationResult {
    /** @description True when the BotVersion deactivation succeeded or was already inactive. */
    public Boolean success;
    /** @description Salesforce 18-character Id of the targeted BotVersion record. */
    public String botVersionId;
    /** @description DeveloperName of the targeted BotDefinition / Agentforce agent. */
    public String botApiName;
    /** @description Actual BotVersion.Status observed prior to deactivation attempt. */
    public String previousStatus;
    /** @description Actual BotVersion.Status observed after deactivation attempt. */
    public String newStatus;
    /** @description Normalized outcome token (DEACTIVATED, ALREADY_INACTIVE, STILL_ACTIVE, UNVERIFIED, PERMISSION_DENIED, or FAILED). */
    public String transitionState;
    /** @description Sanitized error detail when deactivation did not succeed. */
    public String errorMessage;
    /** @description Elapsed Layer 2 execution duration in milliseconds. */
    public Long latencyMs;

    /**
     * @description Initializes a default failed activation result with zero latency.
     */
    public BotActivationResult() {
        this.success = false;
        this.transitionState = 'FAILED';
        this.latencyMs = 0;
    }
}

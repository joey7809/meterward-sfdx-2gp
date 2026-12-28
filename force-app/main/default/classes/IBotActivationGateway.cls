/**
 * @description Injectable gateway interface abstracting ConnectApi.BotVersionActivation
 *              so Layer 2 Kill-Switch logic can be unit-tested deterministically without
 *              SeeAllData=true or live ConnectApi calls.
 *              100% On-Platform Zero-Egress (No external HTTP callouts).
 */
public interface IBotActivationGateway {
    /**
     * @description Deactivates a specific Einstein/Agentforce BotVersion via native ConnectApi.
     * @param botVersionId 18-character Salesforce Id of the BotVersion to set InActive.
     * @param botApiName   DeveloperName of the target BotDefinition for audit correlation.
     * @return BotActivationResult structured outcome including latency and status transition.
     */
    BotActivationResult deactivateBotVersion(Id botVersionId, String botApiName);

    /**
     * @description Verifies whether the given user possesses Salesforce native Manage Bots permission.
     * @param userId Salesforce User Id to inspect.
     * @return True if user holds Manage Bots via Profile or assigned Permission Set.
     */
    Boolean hasManageBotsPermission(Id userId);
}

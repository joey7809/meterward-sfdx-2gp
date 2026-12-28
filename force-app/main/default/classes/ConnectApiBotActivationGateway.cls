/**
 * @description Production On-Platform implementation of IBotActivationGateway.
 *              Executes ConnectApi.BotVersionActivation.updateVersionStatus with InActive status
 *              and verifies Salesforce native Manage Bots permission under strict with sharing / USER_MODE.
 *              Zero external egress, zero Remote Site Settings, zero Named Credentials.
 */
public with sharing class ConnectApiBotActivationGateway implements IBotActivationGateway {

    /**
     * @description Deactivates the specified BotVersion using native ConnectApi.BotVersionActivation.
     * @param botVersionId Salesforce Id of the target BotVersion.
     * @param botApiName   DeveloperName of the BotDefinition.
     * @return BotActivationResult detailing activation transition and execution latency.
     */
    public BotActivationResult deactivateBotVersion(Id botVersionId, String botApiName) {
        Long startedAt = System.currentTimeMillis();
        BotActivationResult outcome = new BotActivationResult();
        outcome.botVersionId = botVersionId == null ? null : String.valueOf(botVersionId);
        outcome.botApiName = botApiName;

        if (botVersionId == null) {
            outcome.success = false;
            outcome.errorMessage = 'BotVersion Id is required for Layer 2 deactivation.';
            outcome.latencyMs = System.currentTimeMillis() - startedAt;
            return outcome;
        }

        try {
            ConnectApi.BotVersionActivation.updateVersionStatus(
                String.valueOf(botVersionId),
                ConnectApi.BotVersionActivationStatus.InActive,
                null
            );
            outcome.success = true;
            outcome.previousStatus = 'Active';
            outcome.newStatus = 'InActive';
        } catch (Exception ex) {
            outcome.success = false;
            outcome.errorMessage = sanitizeErrorMessage(ex.getMessage());
        }

        outcome.latencyMs = System.currentTimeMillis() - startedAt;
        return outcome;
    }

    /**
     * @description Verifies if the specified user has native Salesforce Manage Bots permission
     *              via assigned PermissionSet (including Profile-owned PermissionSet) using USER_MODE.
     * @param userId Salesforce User Id.
     * @return True when Manage Bots permission is confirmed; false otherwise (fail-closed).
     */
    public Boolean hasManageBotsPermission(Id userId) {
        if (userId == null) {
            return false;
        }

        try {
            // Dynamically verify the PermissionSet field exists in orgs where Bots may not be enabled.
            Map<String, Schema.SObjectField> psFields = Schema.SObjectType.PermissionSet.fields.getMap();
            if (!psFields.containsKey('permissionsmanagebots')) {
                return false;
            }

            Map<String, Object> binds = new Map<String, Object>{ 'targetUserId' => userId };
            List<PermissionSetAssignment> assignments = Database.queryWithBinds(
                'SELECT Id FROM PermissionSetAssignment ' +
                'WHERE AssigneeId = :targetUserId ' +
                'AND PermissionSet.PermissionsManageBots = true ' +
                'LIMIT 1',
                binds,
                AccessLevel.USER_MODE
            );
            return !assignments.isEmpty();
        } catch (Exception ex) {
            // Fail closed if permission metadata is inaccessible to the running user.
            return false;
        }
    }

    private static String sanitizeErrorMessage(String rawMessage) {
        if (String.isBlank(rawMessage)) {
            return 'Unexpected ConnectApi BotVersionActivation error.';
        }
        return rawMessage.length() > 240 ? rawMessage.substring(0, 240) : rawMessage;
    }
}

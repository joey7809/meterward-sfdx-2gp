/**
 * @description Production On-Platform implementation of IBotActivationGateway.
 *              Queries actual BotVersion.Status before and after calling
 *              ConnectApi.BotVersionActivation.updateVersionStatus, never hardcodes status
 *              transitions, handles already-inactive and permission errors cleanly, and verifies
 *              native Salesforce Manage Bots permission under strict with sharing and USER_MODE.
 *              Zero external egress, zero Remote Site Settings, zero Named Credentials.
 */
public with sharing class ConnectApiBotActivationGateway implements IBotActivationGateway {

    @TestVisible
    private static List<String> testObservedStatuses;
    @TestVisible
    private static Boolean testSkipConnectApiInvoke = false;

    /**
     * @description Deactivates the specified BotVersion using native ConnectApi.BotVersionActivation
     *              and verifies the actual BotVersion.Status before and after the call.
     * @param botVersionId Salesforce Id of the target BotVersion.
     * @param botApiName   DeveloperName of the BotDefinition.
     * @return BotActivationResult detailing observed status transitions and execution duration.
     */
    public BotActivationResult deactivateBotVersion(Id botVersionId, String botApiName) {
        Long startedAt = System.currentTimeMillis();
        BotActivationResult outcome = new BotActivationResult();
        outcome.botVersionId = botVersionId == null ? null : String.valueOf(botVersionId);
        outcome.botApiName = botApiName;

        if (botVersionId == null) {
            outcome.success = false;
            outcome.transitionState = 'FAILED';
            outcome.errorMessage = 'BotVersion Id is required for Layer 2 deactivation.';
            outcome.latencyMs = System.currentTimeMillis() - startedAt;
            return outcome;
        }

        String beforeStatus = queryBotVersionStatus(botVersionId);
        outcome.previousStatus = beforeStatus;
        if (isInactiveStatus(beforeStatus)) {
            outcome.success = true;
            outcome.newStatus = beforeStatus;
            outcome.transitionState = 'ALREADY_INACTIVE';
            outcome.latencyMs = System.currentTimeMillis() - startedAt;
            return outcome;
        }

        executeDeactivationCall(botVersionId, outcome);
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
            Map<String, Schema.SObjectField> psFields = Schema.SObjectType.PermissionSet.fields.getMap();
            if (!psFields.containsKey('permissionsmanagebots')) {
                return false;
            }
            Map<String, Object> binds = new Map<String, Object>{ 'targetUserId' => userId };
            List<PermissionSetAssignment> assignments = Database.queryWithBinds(
                'SELECT Id FROM PermissionSetAssignment '
                + 'WHERE AssigneeId = :targetUserId '
                + 'AND PermissionSet.PermissionsManageBots = true '
                + 'LIMIT 1',
                binds,
                AccessLevel.USER_MODE
            );
            return !assignments.isEmpty();
        } catch (Exception ex) {
            return false;
        }
    }

    private static void executeDeactivationCall(Id botVersionId, BotActivationResult outcome) {
        try {
            if (!(Test.isRunningTest() && testSkipConnectApiInvoke == true)) {
                ConnectApi.BotVersionActivation.updateVersionStatus(
                    String.valueOf(botVersionId),
                    ConnectApi.BotVersionActivationStatus.InActive,
                    null
                );
            }
            String afterStatus = queryBotVersionStatus(botVersionId);
            outcome.newStatus = afterStatus;
            classifyPostUpdateStatus(afterStatus, outcome);
        } catch (Exception ex) {
            outcome.success = false;
            outcome.newStatus = queryBotVersionStatus(botVersionId);
            outcome.transitionState = isPermissionException(ex) ? 'PERMISSION_DENIED' : 'FAILED';
            outcome.errorMessage = sanitizeErrorMessage(ex.getMessage());
        }
    }

    private static void classifyPostUpdateStatus(String afterStatus, BotActivationResult outcome) {
        if (isInactiveStatus(afterStatus)) {
            outcome.success = true;
            outcome.transitionState = 'DEACTIVATED';
        } else if (String.isBlank(afterStatus) || 'UNKNOWN'.equalsIgnoreCase(afterStatus)) {
            outcome.success = false;
            outcome.transitionState = 'UNVERIFIED';
            outcome.errorMessage = 'ConnectApi returned without error, but post-update BotVersion.Status could not be verified.';
        } else {
            outcome.success = false;
            outcome.transitionState = 'STILL_ACTIVE';
            outcome.errorMessage = 'BotVersion.Status remained ' + afterStatus + ' after deactivation request.';
        }
    }

    private static String queryBotVersionStatus(Id botVersionId) {
        if (Test.isRunningTest() && testObservedStatuses != null && !testObservedStatuses.isEmpty()) {
            return testObservedStatuses.remove(0);
        }
        Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
        if (gd == null || !gd.containsKey('botversion')) {
            return 'UNKNOWN';
        }
        try {
            Map<String, Object> binds = new Map<String, Object>{ 'targetId' => botVersionId };
            List<SObject> rows = Database.queryWithBinds(
                'SELECT Status FROM BotVersion WHERE Id = :targetId LIMIT 1',
                binds,
                AccessLevel.USER_MODE
            );
            if (rows.isEmpty() || rows[0].get('Status') == null) {
                return 'UNKNOWN';
            }
            return String.valueOf(rows[0].get('Status'));
        } catch (Exception ex) {
            return 'UNKNOWN';
        }
    }

    private static Boolean isInactiveStatus(String status) {
        return String.isNotBlank(status) && 'inactive'.equalsIgnoreCase(status.trim());
    }

    private static Boolean isPermissionException(Exception ex) {
        if (ex instanceof System.NoAccessException) {
            return true;
        }
        String msg = (ex == null || ex.getMessage() == null) ? '' : ex.getMessage().toLowerCase();
        return msg.contains('insufficient')
            || msg.contains('permission')
            || msg.contains('unauthorized')
            || msg.contains('manage bots');
    }

    private static String sanitizeErrorMessage(String rawMessage) {
        if (String.isBlank(rawMessage)) {
            return 'Unexpected ConnectApi BotVersionActivation error.';
        }
        return rawMessage.length() > 240 ? rawMessage.substring(0, 240) : rawMessage;
    }
}

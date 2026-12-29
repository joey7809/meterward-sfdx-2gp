/**
 * @description Bulk data loader for AgentKillSwitchVerifier and BotVersion resolution helper.
 *              Loads active policies, durable counters, authorized emergency-kill actors, and
 *              active BotVersion Ids under strict with sharing and WITH USER_MODE.
 */
public with sharing class AgentKillSwitchVerificationLoader {

    @TestVisible
    private static Set<Id> testAuthorizedManualUserIds;
    @TestVisible
    private static Map<String, Id> testActiveBotVersionsOverride;

    /**
     * @description Bulk-loads verification state for one AgentKillSwitchQueueable batch.
     * @param requests Kill-switch request batch.
     * @return Populated AgentKillSwitchVerifier.VerificationContext.
     */
    public static AgentKillSwitchVerifier.VerificationContext buildContext(
        List<AgentKillSwitchQueueable.KillSwitchRequest> requests
    ) {
        AgentKillSwitchVerifier.VerificationContext ctx = new AgentKillSwitchVerifier.VerificationContext();
        ctx.nowUtc = Datetime.now();
        ctx.orgId = UserInfo.getOrganizationId();
        ctx.envType = FinOpsGuardrailService.isSandboxOrg() ? 'SANDBOX' : 'PRODUCTION';
        ctx.policiesByBot = FinOpsGuardrailPolicyHelper.loadPoliciesByBot(FinOpsGuardrailService.testPoliciesByBot);

        Set<String> botNames = new Set<String>();
        Set<Id> manualActors = new Set<Id>();
        collectTargets(requests, botNames, manualActors);

        ctx.countersByBot = loadCountersByBot(botNames, ctx.orgId, ctx.envType);
        ctx.authorizedManualUsers = loadAuthorizedManualUsers(manualActors);
        ctx.activeBotVersionsByBot = resolveActiveBotVersions(botNames);
        return ctx;
    }

    /**
     * @description Bulk-resolves active BotVersion Ids keyed by lowercase BotDefinition DeveloperName.
     * @param botApiNames Set of target Bot API names.
     * @return Map of lowercase bot API name to active BotVersion Id.
     */
    public static Map<String, Id> resolveActiveBotVersions(Set<String> botApiNames) {
        Map<String, Id> resolved = new Map<String, Id>();
        if (botApiNames == null || botApiNames.isEmpty()) {
            return resolved;
        }
        if (Test.isRunningTest() && testActiveBotVersionsOverride != null) {
            for (String name : botApiNames) {
                Id found = testActiveBotVersionsOverride.get(String.valueOf(name).trim().toLowerCase());
                if (found != null) {
                    resolved.put(String.valueOf(name).trim().toLowerCase(), found);
                }
            }
            return resolved;
        }
        return queryOrgActiveBotVersions(botApiNames);
    }

    private static Map<String, Id> queryOrgActiveBotVersions(Set<String> botApiNames) {
        Map<String, Id> resolved = new Map<String, Id>();
        if (!Schema.getGlobalDescribe().containsKey('botversion')) {
            return resolved;
        }
        try {
            Map<String, Object> binds = new Map<String, Object>{ 'targetNames' => botApiNames };
            for (SObject row : Database.queryWithBinds(
                'SELECT Id, BotDefinition.DeveloperName FROM BotVersion '
                + 'WHERE Status = \'Active\' AND BotDefinition.DeveloperName IN :targetNames LIMIT 200',
                binds,
                AccessLevel.USER_MODE
            )) {
                SObject def = row.getSObject('BotDefinition');
                if (def != null && def.get('DeveloperName') != null) {
                    resolved.put(String.valueOf(def.get('DeveloperName')).trim().toLowerCase(), (Id) row.get('Id'));
                }
            }
        } catch (Exception ex) {
            return resolved;
        }
        return resolved;
    }

    private static void collectTargets(
        List<AgentKillSwitchQueueable.KillSwitchRequest> requests,
        Set<String> botNames,
        Set<Id> manualActors
    ) {
        for (AgentKillSwitchQueueable.KillSwitchRequest req : requests) {
            if (req == null) {
                continue;
            }
            if (String.isNotBlank(req.botApiName)) {
                botNames.add(req.botApiName.trim());
            }
            if ('MANUAL_OVERRIDE'.equalsIgnoreCase(req.policyDeveloperName) && req.triggeredByUserId != null) {
                manualActors.add(req.triggeredByUserId);
            }
        }
    }

    private static Map<String, FinOps_Budget_Counter__c> loadCountersByBot(
        Set<String> botNames,
        String orgId,
        String envType
    ) {
        Map<String, FinOps_Budget_Counter__c> byBot = new Map<String, FinOps_Budget_Counter__c>();
        Map<String, String> botLowerByKey = new Map<String, String>();
        for (String botName : botNames) {
            botLowerByKey.put(
                FinOpsBudgetCounterHelper.buildCounterKey(orgId, envType, botName).toLowerCase(),
                botName.toLowerCase()
            );
        }
        Map<String, FinOps_Budget_Counter__c> loaded =
            FinOpsBudgetCounterHelper.queryCountersByKeys(botLowerByKey.keySet());
        for (String key : loaded.keySet()) {
            byBot.put(botLowerByKey.get(key), loaded.get(key));
        }
        return byBot;
    }

    private static Set<Id> loadAuthorizedManualUsers(Set<Id> candidateUsers) {
        Set<Id> authorized = new Set<Id>();
        if (candidateUsers.isEmpty()) {
            return authorized;
        }
        if (Test.isRunningTest() && testAuthorizedManualUserIds != null) {
            authorized.addAll(testAuthorizedManualUserIds);
            authorized.retainAll(candidateUsers);
            return authorized;
        }
        if (!Schema.sObjectType.PermissionSetAssignment.isAccessible()) {
            return authorized;
        }
        try {
            Set<Id> killPermSetIds = findEmergencyKillPermSetIds();
            for (PermissionSetAssignment psa : [
                SELECT AssigneeId
                FROM PermissionSetAssignment
                WHERE AssigneeId IN :candidateUsers
                  AND Assignee.IsActive = true
                  AND (PermissionSet.Name = 'FinOps_Guard_Admin' OR PermissionSetId IN :killPermSetIds)
                WITH USER_MODE
                LIMIT 200
            ]) {
                authorized.add(psa.AssigneeId);
            }
        } catch (Exception ex) {
            return authorized;
        }
        return authorized;
    }

    private static Set<Id> findEmergencyKillPermSetIds() {
        Set<Id> permSetIds = new Set<Id>();
        if (!Schema.sObjectType.CustomPermission.isAccessible() || !Schema.sObjectType.SetupEntityAccess.isAccessible()) {
            return permSetIds;
        }
        for (SetupEntityAccess sea : [
            SELECT ParentId
            FROM SetupEntityAccess
            WHERE SetupEntityId IN (
                SELECT Id FROM CustomPermission WHERE DeveloperName = 'FinOps_Guard_Emergency_Kill'
            )
            WITH USER_MODE
            LIMIT 200
        ]) {
            permSetIds.add(sea.ParentId);
        }
        return permSetIds;
    }
}

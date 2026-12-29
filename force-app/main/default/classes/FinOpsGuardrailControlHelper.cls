/**
 * @description Internal circuit control helper for FinOpsGuardrailService owning manual trip/reset,
 *              bot-scoped fallback Custom Setting updates, BotVersion lookups, and org environment checks.
 *              Strictly enforces 'with sharing', AccessLevel.USER_MODE, and Security.stripInaccessible.
 */
public with sharing class FinOpsGuardrailControlHelper {

    /**
     * @description Parameter object encapsulating manual emergency kill-switch trip inputs.
     */
    public class TripInput {
        public String botApiName;
        public String botVersionId;
        public String reason;
        public FinOpsGuardrailCacheHelper.CacheRuntime cacheRuntime;
    }

    /**
     * @description Trips Layer 1 circuit immediately in cache and emits FinOps_Circuit_Trip__e.
     * @param input TripInput parameter object.
     * @return Correlation Id recorded across cache and Platform Event.
     */
    public static String tripCircuitManually(TripInput input) {
        requireEmergencyKillPermission();
        String sanitizedBot = String.isBlank(input.botApiName) ? 'GLOBAL_ORG_CIRCUIT' : input.botApiName.trim();
        String corrId = FinOpsGuardrailPolicyHelper.generateCorrelationId(sanitizedBot);
        Datetime nowUtc = Datetime.now();
        String safeReason = String.isBlank(input.reason)
            ? 'Manual Emergency Kill Switch engaged.'
            : input.reason.trim().left(255);

        FinOpsGuardrailService.CounterState state = tripCounterInCache(sanitizedBot, safeReason, input.cacheRuntime);
        FinOps_Circuit_Trip__e tripEvent = new FinOps_Circuit_Trip__e(
            Bot_Api_Name__c = sanitizedBot,
            Bot_Version_Id__c = resolveTargetVersionId(sanitizedBot, input.botVersionId),
            Policy_Developer_Name__c = 'MANUAL_OVERRIDE',
            Trip_Reason__c = safeReason,
            Action_Mode__c = 'HARD_STOP_AND_KILL',
            Auto_Kill_Requested__c = true,
            Observed_Credits__c = (state.dailyCredits == null) ? 0 : state.dailyCredits,
            Credit_Cap__c = 0,
            Correlation_Id__c = corrId,
            Triggered_By_User_Id__c = UserInfo.getUserId(),
            Tripped_At__c = nowUtc
        );
        FinOpsGuardrailService.publishEventsSafely(new List<SObject>{ tripEvent });
        return corrId;
    }

    /**
     * @description Resets Layer 1 cache and bot-scoped fallback Custom Setting circuit state.
     * @param botApiName    Target Bot API Name.
     * @param justification Operator audit justification.
     * @param runtime       Active CacheRuntime context.
     * @return Correlation Id of the audit log entry.
     */
    public static String resetCircuit(
        String botApiName,
        String justification,
        FinOpsGuardrailCacheHelper.CacheRuntime runtime
    ) {
        requireEmergencyKillPermission();
        String sanitizedBot = String.isBlank(botApiName) ? 'GLOBAL_ORG_CIRCUIT' : botApiName.trim();
        String corrId = FinOpsGuardrailPolicyHelper.generateCorrelationId(sanitizedBot);
        Datetime nowUtc = Datetime.now();

        FinOpsGuardrailService.CounterState freshState =
            new FinOpsGuardrailService.CounterState(nowUtc.formatGmt('yyyyMMdd'), nowUtc.formatGmt('yyyyMMddHH'));
        FinOpsGuardrailCacheHelper.CounterWriteInput writeInput = new FinOpsGuardrailCacheHelper.CounterWriteInput();
        writeInput.botApiName = sanitizedBot;
        writeInput.state = freshState;
        writeInput.partition = FinOpsGuardrailCacheHelper.resolveCachePartition(runtime);
        writeInput.runtime = runtime;
        FinOpsGuardrailCacheHelper.writeCounterState(writeInput);

        resetFallbackCustomSetting(sanitizedBot);
        logCircuitReset(sanitizedBot, justification, corrId);
        return corrId;
    }

    /**
     * @description Bulk-resolves active BotVersion Ids keyed by lowercase BotDefinition DeveloperName.
     * @param botApiNames Set of target Bot API names.
     * @return Map of lowercase bot API name to active BotVersion Id.
     */
    public static Map<String, Id> resolveActiveBotVersions(Set<String> botApiNames) {
        Map<String, Id> resolved = new Map<String, Id>();
        Boolean missingNames = (botApiNames == null || botApiNames.isEmpty());
        if (missingNames) {
            return resolved;
        }
        Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
        Boolean hasBotVersion = (gd != null && gd.containsKey('botversion'));
        if (!hasBotVersion) {
            return resolved;
        }
        try {
            Map<String, Object> binds = new Map<String, Object>{ 'targetNames' => botApiNames };
            List<SObject> rows = Database.queryWithBinds(
                'SELECT Id, BotDefinition.DeveloperName FROM BotVersion '
                + 'WHERE Status = \'Active\' AND BotDefinition.DeveloperName IN :targetNames LIMIT 200',
                binds,
                AccessLevel.USER_MODE
            );
            for (SObject row : rows) {
                extractBotVersion(row, resolved);
            }
        } catch (Exception ex) {
            return resolved;
        }
        return resolved;
    }

    private static FinOpsGuardrailService.CounterState tripCounterInCache(
        String sanitizedBot,
        String safeReason,
        FinOpsGuardrailCacheHelper.CacheRuntime runtime
    ) {
        Datetime nowUtc = Datetime.now();
        FinOpsGuardrailService.CacheReadResult existing =
            FinOpsGuardrailCacheHelper.inspectCounter(sanitizedBot, runtime);
        Boolean hasState = (existing != null && existing.state != null);
        FinOpsGuardrailService.CounterState state = hasState
            ? existing.state
            : new FinOpsGuardrailService.CounterState(nowUtc.formatGmt('yyyyMMdd'), nowUtc.formatGmt('yyyyMMddHH'));
        state.isTripped = true;
        state.trippedReason = safeReason;
        state.trippedAt = nowUtc;

        FinOpsGuardrailCacheHelper.CounterWriteInput writeInput = new FinOpsGuardrailCacheHelper.CounterWriteInput();
        writeInput.botApiName = sanitizedBot;
        writeInput.state = state;
        writeInput.partition = FinOpsGuardrailCacheHelper.resolveCachePartition(runtime);
        writeInput.runtime = runtime;
        FinOpsGuardrailCacheHelper.writeCounterState(writeInput);
        return state;
    }

    private static void requireEmergencyKillPermission() {
        if (!FinOpsGuardrailService.hasEmergencyKillPermission()) {
            throw new SecurityException(
                'Insufficient privileges: FinOps_Guard_Emergency_Kill custom permission required.'
            );
        }
    }

    private static String resolveTargetVersionId(String sanitizedBot, String providedVersionId) {
        Boolean skipLookup = (String.isNotBlank(providedVersionId) || sanitizedBot == 'GLOBAL_ORG_CIRCUIT');
        if (skipLookup) {
            return providedVersionId;
        }
        Map<String, Id> activeVersions = resolveActiveBotVersions(new Set<String>{ sanitizedBot });
        Id found = activeVersions.get(sanitizedBot.toLowerCase());
        return found == null ? providedVersionId : String.valueOf(found);
    }

    private static void resetFallbackCustomSetting(String sanitizedBot) {
        FinOps_Circuit_State__c orgDefault = FinOps_Circuit_State__c.getOrgDefaults();
        Boolean isNewSetting = (orgDefault == null || orgDefault.Id == null);
        if (isNewSetting) {
            insertFreshCircuitSetting(sanitizedBot);
            return;
        }
        Boolean settingBelongsToBot = (sanitizedBot == 'GLOBAL_ORG_CIRCUIT'
            || String.isBlank(orgDefault.Active_Bot_Api_Name__c)
            || orgDefault.Active_Bot_Api_Name__c.equalsIgnoreCase(sanitizedBot));
        Boolean canUpdate = (settingBelongsToBot && Schema.sObjectType.FinOps_Circuit_State__c.isUpdateable());
        if (canUpdate) {
            orgDefault.Is_Tripped__c = false;
            orgDefault.Tripped_Reason__c = null;
            orgDefault.Tripped_At__c = null;
            orgDefault.Hourly_Counter_Snapshot__c = 0;
            orgDefault.Daily_Credits_Snapshot__c = 0;
            orgDefault.Active_Bot_Api_Name__c = sanitizedBot;
            SObjectAccessDecision settingDecision = Security.stripInaccessible(
                AccessType.UPDATABLE,
                new List<FinOps_Circuit_State__c>{ orgDefault }
            );
            Database.update(settingDecision.getRecords(), false, AccessLevel.USER_MODE);
        }
    }

    private static void insertFreshCircuitSetting(String sanitizedBot) {
        if (!Schema.sObjectType.FinOps_Circuit_State__c.isCreateable()) {
            return;
        }
        FinOps_Circuit_State__c freshSetting = new FinOps_Circuit_State__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            Is_Tripped__c = false,
            Tripped_Reason__c = null,
            Tripped_At__c = null,
            Hourly_Counter_Snapshot__c = 0,
            Daily_Credits_Snapshot__c = 0,
            Active_Bot_Api_Name__c = sanitizedBot
        );
        SObjectAccessDecision settingDecision = Security.stripInaccessible(
            AccessType.CREATABLE,
            new List<FinOps_Circuit_State__c>{ freshSetting }
        );
        Database.insert(settingDecision.getRecords(), false, AccessLevel.USER_MODE);
    }

    private static void logCircuitReset(String sanitizedBot, String justification, String corrId) {
        if (!Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
            return;
        }
        FinOps_Audit_Log__c resetLog = new FinOps_Audit_Log__c(
            Bot_Api_Name__c = sanitizedBot,
            Event_Type__c = 'CIRCUIT_RESET',
            Severity__c = 'INFO',
            Action_Taken__c = 'Circuit breaker reset in Layer 1 Cache and Custom Setting fallback.',
            Reason_Detail__c = String.isBlank(justification) ? 'Operator reset.' : justification.left(32000),
            Execution_Layer__c = 'UI_COMMAND_CENTER',
            Latency_Ms__c = 0,
            Correlation_Id__c = corrId,
            Actor_User_Id__c = UserInfo.getUserId(),
            Occurred_At__c = Datetime.now()
        );
        SObjectAccessDecision logDecision = Security.stripInaccessible(
            AccessType.CREATABLE,
            new List<FinOps_Audit_Log__c>{ resetLog }
        );
        Database.insert(logDecision.getRecords(), false, AccessLevel.USER_MODE);
    }

    private static void extractBotVersion(SObject row, Map<String, Id> resolved) {
        SObject def = row.getSObject('BotDefinition');
        Boolean hasName = (def != null && def.get('DeveloperName') != null);
        if (hasName) {
            String devName = String.valueOf(def.get('DeveloperName')).trim().toLowerCase();
            resolved.put(devName, (Id) row.get('Id'));
        }
    }
}

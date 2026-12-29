/**
 * @description Internal circuit control helper for FinOpsGuardrailService owning manual trip/reset,
 *              durable FinOps_Budget_Counter__c synchronization, and bot-scoped fallback Custom Setting
 *              updates. Explicitly distinguishes Layer 1 counter resets from BotVersion reactivation.
 */
public with sharing class FinOpsGuardrailControlHelper {

    @TestVisible
    private static Map<String, Id> testActiveBotVersionsOverride {
        get { return AgentKillSwitchVerificationLoader.testActiveBotVersionsOverride; }
        set { AgentKillSwitchVerificationLoader.testActiveBotVersionsOverride = value; }
    }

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
     * @description Trips Layer 1 circuit in durable counter and cache and emits FinOps_Circuit_Trip__e.
     * @param input TripInput parameter object.
     * @return Correlation Id recorded across durable counter, cache, and Platform Event.
     */
    public static String tripCircuitManually(TripInput input) {
        requireEmergencyKillPermission();
        String sanitizedBot = String.isBlank(input.botApiName) ? 'GLOBAL_ORG_CIRCUIT' : input.botApiName.trim();
        String corrId = FinOpsGuardrailPolicyHelper.generateCorrelationId(sanitizedBot);
        String safeReason = String.isBlank(input.reason)
            ? 'Manual Emergency Kill Switch engaged.'
            : input.reason.trim().left(255);
        FinOpsGuardrailService.CounterState state = tripCounterInCache(sanitizedBot, safeReason, input.cacheRuntime);
        syncDurableState(sanitizedBot, resolveEnvType(input.cacheRuntime), state);
        publishManualTripEvent(input, state, corrId);
        return corrId;
    }

    /**
     * @description Resets Layer 1 durable counter, cache, and bot-scoped fallback Custom Setting state.
     *              Does NOT reactivate an Inactive BotVersion; logs that distinction explicitly.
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
        writeStateToCache(sanitizedBot, freshState, runtime);
        syncDurableState(sanitizedBot, resolveEnvType(runtime), freshState);
        resetFallbackCustomSetting(sanitizedBot);
        logCircuitReset(sanitizedBot, justification, corrId);
        return corrId;
    }

    /**
     * @description Delegates bulk active BotVersion resolution to AgentKillSwitchVerificationLoader.
     * @param botApiNames Set of target Bot API names.
     * @return Map of lowercase bot API name to active BotVersion Id.
     */
    public static Map<String, Id> resolveActiveBotVersions(Set<String> botApiNames) {
        return AgentKillSwitchVerificationLoader.resolveActiveBotVersions(botApiNames);
    }

    private static FinOpsGuardrailService.CounterState tripCounterInCache(
        String sanitizedBot,
        String safeReason,
        FinOpsGuardrailCacheHelper.CacheRuntime runtime
    ) {
        Datetime nowUtc = Datetime.now();
        FinOpsGuardrailService.CacheReadResult existing =
            FinOpsGuardrailCacheHelper.inspectCounter(sanitizedBot, runtime);
        FinOpsGuardrailService.CounterState state = (existing != null && existing.state != null)
            ? existing.state
            : new FinOpsGuardrailService.CounterState(nowUtc.formatGmt('yyyyMMdd'), nowUtc.formatGmt('yyyyMMddHH'));
        state.isTripped = true;
        state.trippedReason = safeReason;
        state.trippedAt = nowUtc;
        writeStateToCache(sanitizedBot, state, runtime);
        return state;
    }

    private static void writeStateToCache(
        String sanitizedBot,
        FinOpsGuardrailService.CounterState state,
        FinOpsGuardrailCacheHelper.CacheRuntime runtime
    ) {
        FinOpsGuardrailCacheHelper.CounterWriteInput writeInput = new FinOpsGuardrailCacheHelper.CounterWriteInput();
        writeInput.botApiName = sanitizedBot;
        writeInput.state = state;
        writeInput.partition = FinOpsGuardrailCacheHelper.resolveCachePartition(runtime);
        writeInput.runtime = runtime;
        FinOpsGuardrailCacheHelper.writeCounterState(writeInput);
    }

    private static void syncDurableState(
        String sanitizedBot,
        String envType,
        FinOpsGuardrailService.CounterState state
    ) {
        FinOpsBudgetCounterHelper.CounterSyncInput syncIn = new FinOpsBudgetCounterHelper.CounterSyncInput();
        syncIn.botApiName = sanitizedBot;
        syncIn.environmentType = envType;
        syncIn.dailyCredits = state.dailyCredits;
        syncIn.hourlyActions = state.hourlyActions;
        syncIn.isTripped = (state.isTripped == true);
        syncIn.trippedReason = state.trippedReason;
        syncIn.trippedAt = state.trippedAt;
        syncIn.lastOperationId = state.lastOperationId;
        FinOpsBudgetCounterHelper.syncBotCounterState(syncIn);
    }

    private static void publishManualTripEvent(
        TripInput input,
        FinOpsGuardrailService.CounterState state,
        String corrId
    ) {
        String sanitizedBot = String.isBlank(input.botApiName) ? 'GLOBAL_ORG_CIRCUIT' : input.botApiName.trim();
        FinOps_Circuit_Trip__e tripEvent = new FinOps_Circuit_Trip__e(
            Bot_Api_Name__c = sanitizedBot,
            Bot_Version_Id__c = resolveTargetVersionId(sanitizedBot, input.botVersionId),
            Policy_Developer_Name__c = 'MANUAL_OVERRIDE',
            Trip_Reason__c = state.trippedReason,
            Action_Mode__c = 'HARD_STOP_AND_KILL',
            Auto_Kill_Requested__c = true,
            Observed_Credits__c = (state.dailyCredits == null) ? 0 : state.dailyCredits,
            Credit_Cap__c = 0,
            Correlation_Id__c = corrId,
            Triggered_By_User_Id__c = UserInfo.getUserId(),
            Tripped_At__c = state.trippedAt
        );
        Integer failures = FinOpsGuardrailService.publishEventsSafely(new List<SObject>{ tripEvent });
        if (failures > 0) {
            FinOpsGuardrailRuntimeHelper.logEventPublishFailure(
                'UI_COMMAND_CENTER',
                failures,
                'Manual FinOps_Circuit_Trip__e publish failed for ' + sanitizedBot + ' [Ref: ' + corrId + ']'
            );
        }
    }

    private static String resolveEnvType(FinOpsGuardrailCacheHelper.CacheRuntime runtime) {
        return (runtime == null || String.isBlank(runtime.environmentType)) ? 'PRODUCTION' : runtime.environmentType;
    }

    private static void requireEmergencyKillPermission() {
        if (!FinOpsGuardrailService.hasEmergencyKillPermission()) {
            throw new SecurityException(
                'Insufficient privileges: FinOps_Guard_Emergency_Kill custom permission required.'
            );
        }
    }

    private static String resolveTargetVersionId(String sanitizedBot, String providedVersionId) {
        if (String.isNotBlank(providedVersionId) || sanitizedBot == 'GLOBAL_ORG_CIRCUIT') {
            return providedVersionId;
        }
        Id found = resolveActiveBotVersions(new Set<String>{ sanitizedBot }).get(sanitizedBot.toLowerCase());
        return found == null ? providedVersionId : String.valueOf(found);
    }

    private static void resetFallbackCustomSetting(String sanitizedBot) {
        FinOps_Circuit_State__c orgDefault = FinOps_Circuit_State__c.getOrgDefaults();
        Boolean isNew = (orgDefault == null || orgDefault.Id == null);
        if (isNew) {
            orgDefault = new FinOps_Circuit_State__c(SetupOwnerId = UserInfo.getOrganizationId());
        } else if (sanitizedBot != 'GLOBAL_ORG_CIRCUIT'
            && !FinOpsGuardrailCacheHelper.hasBotScopedFallback(orgDefault, sanitizedBot)) {
            return;
        }
        orgDefault.Is_Tripped__c = false;
        orgDefault.Tripped_Reason__c = null;
        orgDefault.Tripped_At__c = null;
        orgDefault.Hourly_Counter_Snapshot__c = 0;
        orgDefault.Daily_Credits_Snapshot__c = 0;
        orgDefault.Active_Bot_Api_Name__c = sanitizedBot;
        persistCircuitSetting(orgDefault, isNew ? AccessType.CREATABLE : AccessType.UPDATABLE);
    }

    private static void persistCircuitSetting(FinOps_Circuit_State__c rec, System.AccessType accessType) {
        Boolean isCreate = (accessType == AccessType.CREATABLE);
        Boolean permitted = isCreate
            ? Schema.sObjectType.FinOps_Circuit_State__c.isCreateable()
            : Schema.sObjectType.FinOps_Circuit_State__c.isUpdateable();
        if (!permitted) {
            return;
        }
        List<SObject> sanitized = Security.stripInaccessible(accessType, new List<FinOps_Circuit_State__c>{ rec }).getRecords();
        if (isCreate) {
            Database.insert(sanitized, false, AccessLevel.USER_MODE);
        } else {
            Database.update(sanitized, false, AccessLevel.USER_MODE);
        }
    }

    private static void logCircuitReset(String sanitizedBot, String justification, String corrId) {
        if (!Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
            return;
        }
        String note = String.isBlank(justification) ? 'Operator reset.' : justification.trim();
        FinOps_Audit_Log__c resetLog = new FinOps_Audit_Log__c(
            Bot_Api_Name__c = sanitizedBot,
            Event_Type__c = 'CIRCUIT_RESET',
            Severity__c = 'INFO',
            Action_Taken__c = 'Layer 1 counter and circuit state reset ONLY (BotVersion reactivation is separate).',
            Reason_Detail__c = ('Counter & Layer 1 circuit state reset ONLY (does NOT reactivate an Inactive BotVersion; '
                + 'reactivate separately in Setup / Bot Builder if deactivated). Justification: ' + note).left(32000),
            Execution_Layer__c = 'UI_COMMAND_CENTER',
            Latency_Ms__c = 0,
            Correlation_Id__c = corrId,
            Actor_User_Id__c = UserInfo.getUserId(),
            Occurred_At__c = Datetime.now()
        );
        SObjectAccessDecision dec = Security.stripInaccessible(
            AccessType.CREATABLE,
            new List<FinOps_Audit_Log__c>{ resetLog }
        );
        Database.insert(dec.getRecords(), false, AccessLevel.USER_MODE);
    }
}

/**
 * @description Durable atomic counter reservation and state mapping helper backed by
 *              FinOps_Budget_Counter__c. Acquires FOR UPDATE row locks for enforced policies,
 *              maps records to CounterState with UTC bucket rollovers, and synchronizes circuit
 *              trips/resets while delegating low-level DML and key formatting to FinOpsBudgetCounterStore.
 */
public with sharing class FinOpsBudgetCounterHelper {

    @TestVisible
    private static Boolean testForceDurableUnavailable = false;

    /**
     * @description Parameter object encapsulating durable counter state synchronization inputs.
     */
    public class CounterSyncInput {
        public String botApiName;
        public String environmentType;
        public Decimal dailyCredits;
        public Integer hourlyActions;
        public Boolean isTripped = false;
        public String trippedReason;
        public Datetime trippedAt;
        public String lastOperationId;
    }

    /**
     * @description Parameter object encapsulating inputs to applyStateToRecord.
     */
    public class RecordApplyInput {
        public FinOps_Budget_Counter__c target;
        public String botName;
        public FinOpsGuardrailService.CounterState state;
        public String envType;
    }

    /**
     * @description Builds a deterministic org-, environment-, and bot-scoped Counter_Key__c.
     * @param orgId      Salesforce Organization Id.
     * @param envType    Runtime environment label.
     * @param botApiName Target Bot API Name.
     * @return Deterministic Counter_Key__c string.
     */
    public static String buildCounterKey(String orgId, String envType, String botApiName) {
        return FinOpsBudgetCounterStore.buildCounterKey(orgId, envType, botApiName);
    }

    /**
     * @description Builds a Watchdog scan watermark key scoped to org and environment.
     * @param orgId   Salesforce Organization Id.
     * @param envType Runtime environment label.
     * @return Deterministic watermark Counter_Key__c string.
     */
    public static String buildWatchdogWatermarkKey(String orgId, String envType) {
        return FinOpsBudgetCounterStore.buildWatchdogWatermarkKey(orgId, envType);
    }

    /**
     * @description Builds a durable per-period operation deduplication key for A-B-A idempotency (MW-05).
     * @param orgId      Salesforce Organization Id.
     * @param envType    Runtime environment label.
     * @param dedupeSlug Composite slug formatted botLower|utcDayBucket|operationId.
     * @return Deterministic Counter_Key__c string scoped to org, env, bot, UTC day, and operationId.
     */
    public static String buildOperationDedupeKey(String orgId, String envType, String dedupeSlug) {
        return FinOpsBudgetCounterStore.buildOperationDedupeKey(orgId, envType, dedupeSlug);
    }

    /**
     * @description Builds a Watchdog deduplication key scoped to org, environment, and slug.
     * @param orgId      Salesforce Organization Id.
     * @param envType    Runtime environment label.
     * @param dedupeSlug Composite deduplication slug.
     * @return Deterministic deduplication Counter_Key__c string.
     */
    public static String buildWatchdogDedupeKey(String orgId, String envType, String dedupeSlug) {
        return FinOpsBudgetCounterStore.buildWatchdogDedupeKey(orgId, envType, dedupeSlug);
    }

    /**
     * @description Indicates whether the current user can perform durable atomic reservations.
     * @return True when durable counter CRUD is available.
     */
    public static Boolean isDurableEnforcementAvailable() {
        return !(Test.isRunningTest() && testForceDurableUnavailable == true)
            && FinOpsBudgetCounterStore.isDurableEnforcementAvailable();
    }

    /**
     * @description Reads a bot's durable counter for read-only inspection.
     * @param botApiName Target Bot API Name.
     * @param envType    Runtime environment label.
     * @return Matching FinOps_Budget_Counter__c record, or null if absent.
     */
    public static FinOps_Budget_Counter__c inspectDurableCounter(String botApiName, String envType) {
        return (Test.isRunningTest() && testForceDurableUnavailable == true)
            ? null
            : FinOpsBudgetCounterStore.inspectDurableCounter(botApiName, envType);
    }

    /**
     * @description Clears the transaction-scoped inspection snapshot.
     */
    public static void invalidateInspectCache() {
        FinOpsBudgetCounterStore.invalidateInspectCache();
    }

    /**
     * @description Canonical operationId normalization preserving full trimmed identity (MW-05).
     * @param rawOperationId Caller-supplied operationId.
     * @return Full trimmed operationId, or null when blank.
     */
    public static String normalizeOperationId(String rawOperationId) {
        return FinOpsBudgetCounterStore.normalizeOperationId(rawOperationId);
    }

    /**
     * @description Converts an arbitrary-length operationId into a collision-free <=120-char token
     *              for Last_Operation_Id__c storage and fallback comparison (MW-05).
     * @param rawOperationId Caller-supplied operationId.
     * @return Bounded collision-free storage token, or null when blank.
     */
    public static String toStoredOperationToken(String rawOperationId) {
        return FinOpsBudgetCounterStore.toStoredOperationToken(rawOperationId);
    }

    /**
     * @description Persists durable counters and operation-dedupe rows atomically under a Savepoint (MW-05).
     * @param toInsert New rows to insert.
     * @param toUpdate Existing rows to update.
     * @return DurableCommitResult indicating atomic success or rolled-back failure detail.
     */
    public static FinOpsBudgetCounterStore.DurableCommitResult persistDurableCountersAtomic(
        List<FinOps_Budget_Counter__c> toInsert,
        List<FinOps_Budget_Counter__c> toUpdate
    ) {
        return FinOpsBudgetCounterStore.persistDurableCountersAtomic(toInsert, toUpdate);
    }

    /**
     * @description Persists new and updated FinOps_Budget_Counter__c rows in bulk under USER_MODE.
     * @param toInsert New rows to insert.
     * @param toUpdate Existing rows to update.
     * @return Count of failed DML SaveResult items.
     */
    public static Integer persistDurableCounters(
        List<FinOps_Budget_Counter__c> toInsert,
        List<FinOps_Budget_Counter__c> toUpdate
    ) {
        return FinOpsBudgetCounterStore.persistDurableCounters(toInsert, toUpdate);
    }

    /**
     * @description Acquires FOR UPDATE row locks on durable budget counters for enforced bots.
     * @param botNames Set of bot API names governed by enforced policies.
     * @param envType  Runtime environment label ('PRODUCTION' or 'SANDBOX').
     * @return Map of lowercased bot API name to locked FinOps_Budget_Counter__c record.
     */
    public static Map<String, FinOps_Budget_Counter__c> lockEnforcedCounters(
        Set<String> botNames,
        String envType
    ) {
        Map<String, FinOps_Budget_Counter__c> lockedByBot = new Map<String, FinOps_Budget_Counter__c>();
        if (botNames == null || botNames.isEmpty() || !isDurableEnforcementAvailable()) {
            return lockedByBot;
        }
        Map<String, String> botLowerByKey = indexBotKeys(botNames, envType);
        Set<String> targetKeys = botLowerByKey.keySet();
        for (FinOps_Budget_Counter__c rec : [
            SELECT Id, Counter_Key__c, Org_Id__c, Environment_Type__c, Bot_Api_Name__c,
                   Utc_Day_Bucket__c, Utc_Hour_Bucket__c, Daily_Credits_Reserved__c,
                   Hourly_Actions_Reserved__c, Is_Tripped__c, Tripped_Reason__c,
                   Tripped_At__c, Last_Operation_Id__c
            FROM FinOps_Budget_Counter__c
            WHERE Counter_Key__c IN :targetKeys
            WITH USER_MODE
            FOR UPDATE
        ]) {
            lockedByBot.put(botLowerByKey.get(rec.Counter_Key__c.toLowerCase()), rec);
        }
        return lockedByBot;
    }

    /**
     * @description Queries existing FinOps_Budget_Counter__c rows by Counter_Key__c without locking.
     * @param counterKeys Set of Counter_Key__c identifiers to load.
     * @return Map of lowercased Counter_Key__c to FinOps_Budget_Counter__c record.
     */
    public static Map<String, FinOps_Budget_Counter__c> queryCountersByKeys(Set<String> counterKeys) {
        return FinOpsBudgetCounterStore.queryCountersByKeys(counterKeys);
    }

    /**
     * @description Hydrates an in-memory CounterState from a durable FinOps_Budget_Counter__c row.
     * @param rec        Persisted FinOps_Budget_Counter__c record.
     * @param dayBucket  Current UTC day bucket formatted yyyyMMdd.
     * @param hourBucket Current UTC hour bucket formatted yyyyMMddHH.
     * @return Rolled FinOpsGuardrailService.CounterState instance.
     */
    public static FinOpsGuardrailService.CounterState toCounterState(
        FinOps_Budget_Counter__c rec,
        String dayBucket,
        String hourBucket
    ) {
        FinOpsGuardrailService.CounterState state = new FinOpsGuardrailService.CounterState(dayBucket, hourBucket);
        if (rec == null) {
            return state;
        }
        Boolean sameUtcDay = (rec.Utc_Day_Bucket__c == dayBucket);
        if (sameUtcDay && rec.Daily_Credits_Reserved__c != null) {
            state.dailyCredits = rec.Daily_Credits_Reserved__c;
        }
        if (rec.Utc_Hour_Bucket__c == hourBucket && rec.Hourly_Actions_Reserved__c != null) {
            state.hourlyActions = rec.Hourly_Actions_Reserved__c.intValue();
        }
        state.isTripped = (rec.Is_Tripped__c == true);
        state.trippedReason = rec.Tripped_Reason__c;
        state.trippedAt = rec.Tripped_At__c;
        // MW-05: Never carry previous UTC day's lastOperationId across UTC day rollover!
        state.lastOperationId = sameUtcDay ? rec.Last_Operation_Id__c : null;
        return state;
    }

    /**
     * @description Populates a FinOps_Budget_Counter__c SObject from an updated CounterState.
     * @param input RecordApplyInput containing target record, bot name, state, and environment.
     * @return Populated FinOps_Budget_Counter__c record.
     */
    public static FinOps_Budget_Counter__c applyStateToRecord(RecordApplyInput input) {
        FinOps_Budget_Counter__c rec = (input.target == null) ? new FinOps_Budget_Counter__c() : input.target;
        String orgId = UserInfo.getOrganizationId();
        String safeEnv = String.isBlank(input.envType) ? 'PRODUCTION' : input.envType.trim().toUpperCase();
        String safeBot = String.isBlank(input.botName) ? 'UNSPECIFIED_BOT' : input.botName.trim();
        rec.Counter_Key__c = buildCounterKey(orgId, safeEnv, safeBot);
        rec.Org_Id__c = orgId;
        rec.Environment_Type__c = safeEnv.left(24);
        rec.Bot_Api_Name__c = safeBot.left(80);
        rec.Utc_Day_Bucket__c = input.state.utcDayBucket;
        rec.Utc_Hour_Bucket__c = input.state.utcHourBucket;
        rec.Daily_Credits_Reserved__c = (input.state.dailyCredits == null) ? 0 : input.state.dailyCredits.setScale(4);
        rec.Hourly_Actions_Reserved__c = (input.state.hourlyActions == null) ? 0 : input.state.hourlyActions;
        rec.Is_Tripped__c = (input.state.isTripped == true);
        rec.Tripped_Reason__c = truncateOrNull(input.state.trippedReason, 255);
        rec.Tripped_At__c = input.state.trippedAt;
        String storedOp = input.state.lastOperationId;
        rec.Last_Operation_Id__c = (String.isNotBlank(storedOp) && storedOp.length() > 120)
            ? toStoredOperationToken(storedOp)
            : truncateOrNull(storedOp, 120);
        return rec;
    }

    /**
     * @description Synchronizes a single bot's durable counter for manual trip/reset or Watchdog.
     * @param input CounterSyncInput describing the desired durable counter state.
     * @return Count of DML failures (0 when persisted cleanly).
     */
    public static Integer syncBotCounterState(CounterSyncInput input) {
        if (input == null || String.isBlank(input.botApiName) || !isDurableEnforcementAvailable()) {
            return 0;
        }
        String botName = input.botApiName.trim();
        String envType = String.isBlank(input.environmentType) ? 'PRODUCTION' : input.environmentType.trim().toUpperCase();
        Map<String, FinOps_Budget_Counter__c> locked = lockEnforcedCounters(new Set<String>{ botName }, envType);
        Datetime nowUtc = Datetime.now();
        FinOpsGuardrailService.CounterState state = new FinOpsGuardrailService.CounterState(
            nowUtc.formatGmt('yyyyMMdd'),
            nowUtc.formatGmt('yyyyMMddHH')
        );
        state.dailyCredits = input.dailyCredits;
        state.hourlyActions = input.hourlyActions;
        state.isTripped = (input.isTripped == true);
        state.trippedReason = input.trippedReason;
        state.trippedAt = input.trippedAt;
        state.lastOperationId = toStoredOperationToken(input.lastOperationId);

        RecordApplyInput applyIn = new RecordApplyInput();
        applyIn.target = locked.get(botName.toLowerCase());
        applyIn.botName = botName;
        applyIn.state = state;
        applyIn.envType = envType;
        FinOps_Budget_Counter__c record = applyStateToRecord(applyIn);
        return FinOpsBudgetCounterStore.persistSingleCounter(record);
    }

    private static Map<String, String> indexBotKeys(Set<String> botNames, String envType) {
        String orgId = UserInfo.getOrganizationId();
        Map<String, String> botLowerByKey = new Map<String, String>();
        for (String botName : botNames) {
            if (String.isNotBlank(botName)) {
                botLowerByKey.put(buildCounterKey(orgId, envType, botName).toLowerCase(), botName.trim().toLowerCase());
            }
        }
        return botLowerByKey;
    }

    private static String truncateOrNull(String raw, Integer maxLen) {
        return String.isBlank(raw) ? null : raw.left(maxLen);
    }
}

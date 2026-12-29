/**
 * @description Low-level durable storage, read queries, and deterministic key helper for
 *              FinOps_Budget_Counter__c. Enforces with sharing, WITH USER_MODE, and Security.stripInaccessible.
 */
public with sharing class FinOpsBudgetCounterStore {

    private static final String GUARDRAIL_PREFIX = 'GR|';
    private static final String OPERATION_DEDUPE_PREFIX = 'OPDEDUP|';
    private static final String WATCHDOG_WATERMARK_PREFIX = 'WDWM|';
    private static final String WATCHDOG_DEDUPE_PREFIX = 'WDDEDUP|';
    private static final Integer MAX_KEY_LENGTH = 120;

    private static Map<String, FinOps_Budget_Counter__c> inspectCacheByKey;

    @TestVisible
    private static Boolean testForceDurableUnavailable = false;

    @TestVisible
    private static Boolean testForceInsertFailure = false;

    @TestVisible
    private static Boolean testForceUpdateFailure = false;

    /**
     * @description Atomic commit result for durable budget counter and operation-dedupe writes (MW-05).
     */
    public class DurableCommitResult {
        public Boolean success = true;
        public Integer failedCount = 0;
        public String errorMessage;
    }

    /**
     * @description Canonical operationId normalization preserving full caller identity (trimmed,
     *              never truncated before SHA-256 hashing) so >120-char IDs sharing a 120-char
     *              prefix never collide (MW-05).
     * @param rawOperationId Caller-supplied idempotency token.
     * @return Trimmed full operationId, or null when blank.
     */
    public static String normalizeOperationId(String rawOperationId) {
        return String.isBlank(rawOperationId) ? null : rawOperationId.trim();
    }

    /**
     * @description Converts an arbitrary-length operationId into a collision-free token bounded to
     *              MAX_KEY_LENGTH (120) for persistence in Last_Operation_Id__c (MW-05).
     *              Values <=120 chars (not prefixed with SHA256:) are preserved verbatim; longer or
     *              prefixed values are encoded as 'SHA256:' + 64-hex SHA-256 digest (71 chars).
     * @param rawOperationId Caller-supplied operationId.
     * @return Bounded collision-free storage token, or null when blank.
     */
    public static String toStoredOperationToken(String rawOperationId) {
        String trimmed = normalizeOperationId(rawOperationId);
        if (String.isBlank(trimmed)) {
            return null;
        }
        if (trimmed.length() <= MAX_KEY_LENGTH && !trimmed.startsWith('SHA256:')) {
            return trimmed;
        }
        return 'SHA256:' + EncodingUtil.convertToHex(
            Crypto.generateDigest('SHA-256', Blob.valueOf(trimmed))
        );
    }

    /**
     * @description Builds a deterministic org-, environment-, and bot-scoped Counter_Key__c.
     * @param orgId      Salesforce Organization Id.
     * @param envType    Runtime environment label ('PRODUCTION' or 'SANDBOX').
     * @param botApiName Target Bot API Name.
     * @return Unique Counter_Key__c string bounded to 120 characters.
     */
    public static String buildCounterKey(String orgId, String envType, String botApiName) {
        String tail = String.isBlank(botApiName) ? 'unspecified_bot' : botApiName.trim().toLowerCase();
        return boundKey(GUARDRAIL_PREFIX + formatScope(orgId, envType) + '|' + tail);
    }

    /**
     * @description Builds a Watchdog scan watermark key scoped to org and environment.
     * @param orgId   Salesforce Organization Id.
     * @param envType Runtime environment label.
     * @return Deterministic watermark Counter_Key__c string.
     */
    public static String buildWatchdogWatermarkKey(String orgId, String envType) {
        return boundKey(WATCHDOG_WATERMARK_PREFIX + formatScope(orgId, envType));
    }

    /**
     * @description Builds a durable per-period operation deduplication key (MW-05 A-B-A safe).
     * @param orgId      Salesforce Organization Id.
     * @param envType    Runtime environment label.
     * @param dedupeSlug Composite slug formatted botLower|utcDayBucket|operationId.
     * @return Deterministic operation deduplication Counter_Key__c string.
     */
    public static String buildOperationDedupeKey(String orgId, String envType, String dedupeSlug) {
        String digest = EncodingUtil.convertToHex(
            Crypto.generateDigest('SHA-256', Blob.valueOf(String.valueOf(dedupeSlug)))
        ).substring(0, 32);
        return boundKey(OPERATION_DEDUPE_PREFIX + formatScope(orgId, envType) + '|' + digest);
    }

    /**
     * @description Builds a Watchdog deduplication key scoped to org, environment, and slug.
     * @param orgId      Salesforce Organization Id.
     * @param envType    Runtime environment label.
     * @param dedupeSlug Composite slug such as botLower|utcDay|anomalyCode.
     * @return Deterministic deduplication Counter_Key__c string.
     */
    public static String buildWatchdogDedupeKey(String orgId, String envType, String dedupeSlug) {
        String digest = EncodingUtil.convertToHex(
            Crypto.generateDigest('SHA-256', Blob.valueOf(String.valueOf(dedupeSlug).toLowerCase()))
        ).substring(0, 32);
        return boundKey(WATCHDOG_DEDUPE_PREFIX + formatScope(orgId, envType) + '|' + digest);
    }

    /**
     * @description Indicates whether the current user can perform durable atomic reservations.
     * @return True when FinOps_Budget_Counter__c is accessible, creatable, and updateable.
     */
    public static Boolean isDurableEnforcementAvailable() {
        Schema.DescribeSObjectResult dsr = Schema.sObjectType.FinOps_Budget_Counter__c;
        return !(Test.isRunningTest() && testForceDurableUnavailable == true)
            && dsr.isAccessible() && dsr.isCreateable() && dsr.isUpdateable();
    }

    /**
     * @description Queries existing FinOps_Budget_Counter__c rows by exact Counter_Key__c without locking.
     * @param counterKeys Set of Counter_Key__c identifiers to load.
     * @return Map of lowercased Counter_Key__c to FinOps_Budget_Counter__c record.
     */
    public static Map<String, FinOps_Budget_Counter__c> queryCountersByKeys(Set<String> counterKeys) {
        Map<String, FinOps_Budget_Counter__c> found = new Map<String, FinOps_Budget_Counter__c>();
        if (counterKeys == null || counterKeys.isEmpty() || !Schema.sObjectType.FinOps_Budget_Counter__c.isAccessible()) {
            return found;
        }
        for (FinOps_Budget_Counter__c rec : [
            SELECT Id, Counter_Key__c, Org_Id__c, Environment_Type__c, Bot_Api_Name__c,
                   Utc_Day_Bucket__c, Utc_Hour_Bucket__c, Daily_Credits_Reserved__c,
                   Hourly_Actions_Reserved__c, Is_Tripped__c, Tripped_Reason__c,
                   Tripped_At__c, Last_Operation_Id__c
            FROM FinOps_Budget_Counter__c
            WHERE Counter_Key__c IN :counterKeys
            WITH USER_MODE
            LIMIT 500
        ]) {
            found.put(rec.Counter_Key__c.toLowerCase(), rec);
        }
        return found;
    }

    /**
     * @description Reads a bot's durable counter for read-only inspection via cached single-query snapshot.
     * @param botApiName Target Bot API Name.
     * @param envType    Runtime environment label.
     * @return Matching FinOps_Budget_Counter__c record, or null if absent or inaccessible.
     */
    public static FinOps_Budget_Counter__c inspectDurableCounter(String botApiName, String envType) {
        if (String.isBlank(botApiName) || !Schema.sObjectType.FinOps_Budget_Counter__c.isAccessible()) {
            return null;
        }
        ensureInspectCacheLoaded();
        return inspectCacheByKey.get(buildCounterKey(UserInfo.getOrganizationId(), envType, botApiName).toLowerCase());
    }

    /**
     * @description Clears the transaction-scoped inspection snapshot after durable mutations.
     */
    public static void invalidateInspectCache() {
        inspectCacheByKey = null;
    }

    /**
     * @description Persists a single new or updated FinOps_Budget_Counter__c record under USER_MODE.
     * @param record FinOps_Budget_Counter__c record to insert or update.
     * @return Count of DML failures.
     */
    public static Integer persistSingleCounter(FinOps_Budget_Counter__c record) {
        if (record == null) {
            return 0;
        }
        return record.Id == null
            ? persistDurableCounters(new List<FinOps_Budget_Counter__c>{ record }, null)
            : persistDurableCounters(null, new List<FinOps_Budget_Counter__c>{ record });
    }

    /**
     * @description Persists durable budget counters and operation-dedupe records ATOMICALLY under a
     *              Database.Savepoint with allOrNone=true and USER_MODE (MW-05). Rolls back all
     *              changes on any insert/update failure so an OPDEDUP row can never commit when
     *              a counter increment fails (or vice versa).
     * @param toInsert List of new FinOps_Budget_Counter__c rows (counters and OPDEDUP markers).
     * @param toUpdate List of existing FinOps_Budget_Counter__c rows to update.
     * @return DurableCommitResult describing atomic success or rolled-back error detail.
     */
    public static DurableCommitResult persistDurableCountersAtomic(
        List<FinOps_Budget_Counter__c> toInsert,
        List<FinOps_Budget_Counter__c> toUpdate
    ) {
        DurableCommitResult outcome = new DurableCommitResult();
        Boolean hasInserts = (toInsert != null && !toInsert.isEmpty());
        Boolean hasUpdates = (toUpdate != null && !toUpdate.isEmpty());
        if (!hasInserts && !hasUpdates) {
            return outcome;
        }
        if ((hasInserts && !Schema.sObjectType.FinOps_Budget_Counter__c.isCreateable())
            || (hasUpdates && !Schema.sObjectType.FinOps_Budget_Counter__c.isUpdateable())) {
            outcome.success = false;
            outcome.failedCount = (hasInserts ? toInsert.size() : 0) + (hasUpdates ? toUpdate.size() : 0);
            outcome.errorMessage = 'Insufficient FinOps_Budget_Counter__c CRUD permissions for atomic commit.';
            return outcome;
        }

        Savepoint sp = Database.setSavepoint();
        try {
            if (hasInserts) {
                executeAtomicDml(toInsert, AccessType.CREATABLE);
            }
            if (hasUpdates) {
                executeAtomicDml(toUpdate, AccessType.UPDATABLE);
            }
            invalidateInspectCache();
            return outcome;
        } catch (Exception ex) {
            Database.rollback(sp);
            invalidateInspectCache();
            outcome.success = false;
            outcome.failedCount = (hasInserts ? toInsert.size() : 0) + (hasUpdates ? toUpdate.size() : 0);
            outcome.errorMessage = String.valueOf(ex.getMessage()).left(240);
            return outcome;
        }
    }

    /**
     * @description Persists new and updated FinOps_Budget_Counter__c rows in bulk under USER_MODE.
     * @param toInsert List of new FinOps_Budget_Counter__c rows to insert.
     * @param toUpdate List of existing FinOps_Budget_Counter__c rows to update.
     * @return Total count of failed DML SaveResult items.
     */
    public static Integer persistDurableCounters(
        List<FinOps_Budget_Counter__c> toInsert,
        List<FinOps_Budget_Counter__c> toUpdate
    ) {
        Integer failures = executeDml(toInsert, AccessType.CREATABLE) + executeDml(toUpdate, AccessType.UPDATABLE);
        invalidateInspectCache();
        return failures;
    }

    private static void executeAtomicDml(List<FinOps_Budget_Counter__c> rows, System.AccessType accessType) {
        Boolean isCreate = (accessType == AccessType.CREATABLE);
        if (Test.isRunningTest() && ((isCreate && testForceInsertFailure == true)
            || (!isCreate && testForceUpdateFailure == true))) {
            throw new DmlException(isCreate
                ? 'Simulated atomic durable insert failure.'
                : 'Simulated atomic durable update failure.');
        }
        List<SObject> sanitized = Security.stripInaccessible(accessType, rows).getRecords();
        if (isCreate) {
            Database.insert(sanitized, true, AccessLevel.USER_MODE);
        } else {
            Database.update(sanitized, true, AccessLevel.USER_MODE);
        }
    }

    private static Integer executeDml(List<FinOps_Budget_Counter__c> rows, System.AccessType accessType) {
        if (rows == null || rows.isEmpty()) {
            return 0;
        }
        Boolean isCreate = (accessType == AccessType.CREATABLE);
        if (isCreate ? !Schema.sObjectType.FinOps_Budget_Counter__c.isCreateable()
            : !Schema.sObjectType.FinOps_Budget_Counter__c.isUpdateable()) {
            return 0;
        }
        List<SObject> sanitized = Security.stripInaccessible(accessType, rows).getRecords();
        List<Database.SaveResult> results = isCreate
            ? Database.insert(sanitized, false, AccessLevel.USER_MODE)
            : Database.update(sanitized, false, AccessLevel.USER_MODE);
        Integer failures = 0;
        for (Database.SaveResult sr : results) {
            failures += sr.isSuccess() ? 0 : 1;
        }
        return failures;
    }

    private static void ensureInspectCacheLoaded() {
        if (inspectCacheByKey != null) {
            return;
        }
        inspectCacheByKey = new Map<String, FinOps_Budget_Counter__c>();
        String orgId = UserInfo.getOrganizationId();
        for (FinOps_Budget_Counter__c rec : [
            SELECT Id, Counter_Key__c, Org_Id__c, Environment_Type__c, Bot_Api_Name__c,
                   Utc_Day_Bucket__c, Utc_Hour_Bucket__c, Daily_Credits_Reserved__c,
                   Hourly_Actions_Reserved__c, Is_Tripped__c, Tripped_Reason__c,
                   Tripped_At__c, Last_Operation_Id__c
            FROM FinOps_Budget_Counter__c
            WHERE Org_Id__c = :orgId
            WITH USER_MODE
            LIMIT 200
        ]) {
            inspectCacheByKey.put(String.valueOf(rec.Counter_Key__c).toLowerCase(), rec);
        }
    }

    private static String formatScope(String orgId, String envType) {
        String safeOrg = String.isBlank(orgId) ? UserInfo.getOrganizationId() : orgId.trim();
        String safeEnv = String.isBlank(envType) ? 'PRODUCTION' : envType.trim().toUpperCase();
        return safeOrg + '|' + safeEnv;
    }

    private static String boundKey(String raw) {
        if (raw.length() <= MAX_KEY_LENGTH) {
            return raw;
        }
        String hash = EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(raw))).substring(0, 16);
        return raw.substring(0, MAX_KEY_LENGTH - 17) + '|' + hash;
    }
}

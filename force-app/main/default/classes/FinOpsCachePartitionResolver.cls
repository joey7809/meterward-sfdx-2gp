/**
 * @description Namespace-aware Platform Cache partition resolver, partition I/O, bucket rollover,
 *              and bot-scoped Custom Setting isolation helper for FinOpsGuardrailCacheHelper.
 */
public with sharing class FinOpsCachePartitionResolver {

    public static final String PARTITION_SHORT_NAME = 'FinOpsGuard';

    private static String cachedPartitionName;

    @TestVisible
    private static String testNamespaceOverride;

    /**
     * @description Resolves the namespace-qualified Platform Cache partition name dynamically.
     * @return Namespace-qualified partition name (e.g., 'fgd.FinOpsGuard' or 'local.FinOpsGuard').
     */
    public static String resolvePartitionName() {
        if (Test.isRunningTest() && testNamespaceOverride != null) {
            String cleanNs = testNamespaceOverride.trim();
            return (String.isBlank(cleanNs) ? 'local' : cleanNs) + '.' + PARTITION_SHORT_NAME;
        }
        if (cachedPartitionName == null) {
            String prefix = resolveActiveNamespacePrefix();
            cachedPartitionName = prefix + '.' + PARTITION_SHORT_NAME;
        }
        return cachedPartitionName;
    }

    /**
     * @description Resolves the namespace-safe FinOpsGuard OrgPartition cleanly.
     * @param runtime Active CacheRuntime context.
     * @return Cache.OrgPartition handle, or null when fallback mode is active or unavailable.
     */
    public static Cache.OrgPartition resolvePartition(FinOpsGuardrailCacheHelper.CacheRuntime runtime) {
        if (Test.isRunningTest() && runtime != null && runtime.forceFallback == true) {
            return null;
        }
        try {
            return Cache.Org.getPartition(resolvePartitionName());
        } catch (Exception ex) {
            return null;
        }
    }

    /**
     * @description Generates a Platform Cache compliant alphanumeric SHA-256 key for a bot name.
     * @param botApiName Target Bot API Name.
     * @return Alphanumeric cache key prefixed with 'fgd'.
     */
    public static String buildAlphanumericCacheKey(String botApiName) {
        Blob digest = Crypto.generateDigest('SHA-256', Blob.valueOf('fgd|' + String.valueOf(botApiName).toLowerCase()));
        return 'fgd' + EncodingUtil.convertToHex(digest).substring(0, 32);
    }

    /**
     * @description Checks whether a Hierarchy Custom Setting record strictly matches the target bot.
     * @param orgState   Org default FinOps_Circuit_State__c record.
     * @param botApiName Target Bot API Name.
     * @return True only when orgState explicitly identifies this bot.
     */
    public static Boolean hasBotScopedFallback(FinOps_Circuit_State__c orgState, String botApiName) {
        return orgState != null
            && String.isNotBlank(botApiName)
            && String.isNotBlank(orgState.Active_Bot_Api_Name__c)
            && orgState.Active_Bot_Api_Name__c.trim().equalsIgnoreCase(botApiName.trim());
    }

    /**
     * @description Builds a bot-scoped fallback CounterState from a matching FinOps_Circuit_State__c record.
     * @param orgState   Matched FinOps_Circuit_State__c record.
     * @param dayBucket  Current UTC day bucket.
     * @param hourBucket Current UTC hour bucket.
     * @return Hydrated CounterState reflecting the bot's fallback record.
     */
    public static FinOpsGuardrailService.CounterState buildBotScopedFallbackCounter(
        FinOps_Circuit_State__c orgState,
        String dayBucket,
        String hourBucket
    ) {
        FinOpsGuardrailService.CounterState fallback =
            new FinOpsGuardrailService.CounterState(dayBucket, hourBucket);
        fallback.isTripped = (orgState.Is_Tripped__c == true);
        fallback.trippedReason = orgState.Tripped_Reason__c;
        fallback.trippedAt = orgState.Tripped_At__c;
        fallback.hourlyActions = (orgState.Hourly_Counter_Snapshot__c == null)
            ? 0
            : orgState.Hourly_Counter_Snapshot__c.intValue();
        fallback.dailyCredits = (orgState.Daily_Credits_Snapshot__c == null)
            ? 0
            : orgState.Daily_Credits_Snapshot__c;
        return fallback;
    }

    /**
     * @description Writes a serialized CounterState to Org Platform Cache, returning explicit success status.
     * @param partition Resolved Cache.OrgPartition handle.
     * @param cacheKey  Alphanumeric SHA-256 key.
     * @param state     CounterState to serialize.
     * @return True when Cache.OrgPartition.put completed without error.
     */
    public static Boolean putCounterToPartition(
        Cache.OrgPartition partition,
        String cacheKey,
        FinOpsGuardrailService.CounterState state
    ) {
        if (partition == null) {
            return false;
        }
        try {
            partition.put(
                cacheKey,
                JSON.serialize(state),
                FinOpsGuardrailService.CACHE_TTL_SECONDS,
                Cache.Visibility.ALL,
                false
            );
            return true;
        } catch (Exception ex) {
            return false;
        }
    }

    /**
     * @description Resets expired UTC day and hour counters on a loaded CounterState.
     * @param state      Loaded CounterState to roll forward.
     * @param dayBucket  Current UTC day bucket.
     * @param hourBucket Current UTC hour bucket.
     */
    public static void rollBucketsIfExpired(
        FinOpsGuardrailService.CounterState state,
        String dayBucket,
        String hourBucket
    ) {
        if (state.utcDayBucket != dayBucket) {
            state.utcDayBucket = dayBucket;
            state.dailyCredits = 0;
        }
        if (state.utcHourBucket != hourBucket) {
            state.utcHourBucket = hourBucket;
            state.hourlyActions = 0;
        }
    }

    private static String resolveActiveNamespacePrefix() {
        String typeName = FinOpsGuardrailService.class.getName();
        Integer dotIdx = typeName.indexOf('.');
        if (dotIdx > 0) {
            return typeName.substring(0, dotIdx);
        }
        if (!Schema.sObjectType.ApexClass.isAccessible()) {
            return 'local';
        }
        try {
            List<ApexClass> classes = [
                SELECT NamespacePrefix
                FROM ApexClass
                WHERE Name = 'FinOpsGuardrailService'
                WITH USER_MODE
                LIMIT 1
            ];
            return (!classes.isEmpty() && String.isNotBlank(classes[0].NamespacePrefix))
                ? classes[0].NamespacePrefix.trim()
                : 'local';
        } catch (Exception ex) {
            return 'local';
        }
    }
}

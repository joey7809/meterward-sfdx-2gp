/**
 * @description Supporting helper for DigitalWalletTelemetryService handling DLO row normalization,
 *              staleness timestamp extraction, and untyped payload field readers.
 */
public with sharing class DigitalWalletTelemetryHelper {

    private static final Set<String> TRUTHY_STRINGS = new Set<String>{ 'true', '1', 'yes' };
    private static final Set<String> FALSY_STRINGS = new Set<String>{ 'false', '0', 'no' };

    /**
     * @description Mutable keyset cursor and multiplicity-safe deduplication state carried across
     *              pages and continuation batches (MW-07).
     */
    public class PaginationState {
        public String currentCursorTs;
        public Integer intraTsOffset = 0;
        public String prevBoundaryTs;
        public String firstPageLastTs;
        public Set<String> ambiguousTieTimestamps = new Set<String>();
        public Map<String, Integer> prevBoundaryEmittedByFp = new Map<String, Integer>();
        public Map<String, Integer> totalEmittedByFp = new Map<String, Integer>();
    }

    /**
     * @description Builds a deterministic composite row fingerprint matching DigitalWalletSqlBuilder's
     *              tie-breaker sort columns (MW-07).
     * @param row Normalized TelemetryUsageRow.
     * @return Deterministic composite key string.
     */
    public static String buildRowFingerprint(DigitalWalletTelemetryService.TelemetryUsageRow row) {
        if (row == null) {
            return '';
        }
        String credits = (row.creditsConsumed == null) ? '0' : String.valueOf(row.creditsConsumed.stripTrailingZeros());
        return String.valueOf(row.eventTime) + '|'
            + String.valueOf(row.orgId) + '|'
            + String.valueOf(row.environmentType) + '|'
            + String.valueOf(row.resourceApiName) + '|'
            + String.valueOf(row.unitType) + '|'
            + credits + '|'
            + String.valueOf(row.correlationKey);
    }

    /**
     * @description Appends mapped page rows while filtering boundary overlap duplicates without
     *              dropping genuinely identical multi-occurrence events (MW-07).
     * @param mapped   Mapped TelemetryUsageRow items returned by the current page query.
     * @param state    Active PaginationState tracking boundary and total multiplicities.
     * @param result   Target TelemetryResult accumulating deduplicated rows and counters.
     * @param pageSize Requested page size.
     */
    public static void mergePageWithKeysetCursor(
        List<DigitalWalletTelemetryService.TelemetryUsageRow> mapped,
        PaginationState state,
        DigitalWalletTelemetryService.TelemetryResult result,
        Integer pageSize
    ) {
        Map<String, Integer> skipBudget = new Map<String, Integer>(state.prevBoundaryEmittedByFp);
        for (DigitalWalletTelemetryService.TelemetryUsageRow row : mapped) {
            String fp = buildRowFingerprint(row);
            if (state.prevBoundaryTs != null && state.prevBoundaryTs.equals(row.eventTime)) {
                Integer rem = skipBudget.get(fp);
                if (rem != null && rem > 0) {
                    skipBudget.put(fp, rem - 1);
                    result.duplicatesFilteredCount += 1;
                    continue;
                }
            }
            result.rows.add(row);
            Integer prior = state.totalEmittedByFp.get(fp);
            state.totalEmittedByFp.put(fp, (prior == null ? 0 : prior) + 1);
        }
        advanceKeysetCursor(mapped, state, result, pageSize);
    }

    /**
     * @description Reconciles late-arriving earlier rows against totalEmittedByFp without duplicating
     *              any previously collected rows (MW-07).
     * @param rescanRows Rows fetched during the late-arrival reconciliation sweep.
     * @param state      PaginationState holding totalEmittedByFp from the primary scan.
     * @param result     Target TelemetryResult to augment with recovered late arrivals.
     */
    public static void reconcileLateArrivalRows(
        List<DigitalWalletTelemetryService.TelemetryUsageRow> rescanRows,
        PaginationState state,
        DigitalWalletTelemetryService.TelemetryResult result
    ) {
        if (rescanRows == null || rescanRows.isEmpty()) {
            return;
        }
        Map<String, Integer> seenInSweep = new Map<String, Integer>();
        for (DigitalWalletTelemetryService.TelemetryUsageRow row : rescanRows) {
            String fp = buildRowFingerprint(row);
            Integer sweepCount = (seenInSweep.get(fp) == null ? 0 : seenInSweep.get(fp)) + 1;
            seenInSweep.put(fp, sweepCount);
            Integer alreadyHave = state.totalEmittedByFp.get(fp);
            if (alreadyHave != null && sweepCount <= alreadyHave) {
                result.duplicatesFilteredCount += 1;
                continue;
            }
            result.rows.add(row);
            state.totalEmittedByFp.put(fp, (alreadyHave == null ? 0 : alreadyHave) + 1);
            result.lateArrivalsRecoveredCount += 1;
        }
    }

    private static void advanceKeysetCursor(
        List<DigitalWalletTelemetryService.TelemetryUsageRow> mapped,
        PaginationState state,
        DigitalWalletTelemetryService.TelemetryResult result,
        Integer pageSize
    ) {
        if (mapped.isEmpty()) {
            return;
        }
        String lastTs = mapped[mapped.size() - 1].eventTime;
        if (state.firstPageLastTs == null && String.isNotBlank(lastTs)) {
            state.firstPageLastTs = lastTs;
        }
        if (String.isBlank(lastTs)) {
            state.intraTsOffset += mapped.size();
            state.prevBoundaryTs = null;
            state.prevBoundaryEmittedByFp.clear();
            return;
        }
        Map<String, Integer> countsAtLastTs = collectEmittedCountsAtTimestamp(result.rows, lastTs);
        Integer totalAtLastTs = sumCounts(countsAtLastTs);
        if (totalAtLastTs >= pageSize) {
            state.currentCursorTs = lastTs;
            state.intraTsOffset = totalAtLastTs;
            state.prevBoundaryTs = null;
            state.prevBoundaryEmittedByFp.clear();
            state.ambiguousTieTimestamps.add(lastTs);
        } else {
            state.currentCursorTs = lastTs;
            state.intraTsOffset = 0;
            state.prevBoundaryTs = lastTs;
            state.prevBoundaryEmittedByFp = countsAtLastTs;
        }
    }

    /**
     * @description Builds a fingerprint multiset (exact count per composite row key) for a list of rows (MW-07).
     * @param rows Normalized TelemetryUsageRow items.
     * @return Map of row fingerprint to multiplicity count.
     */
    public static Map<String, Integer> buildRowMultiset(
        List<DigitalWalletTelemetryService.TelemetryUsageRow> rows
    ) {
        Map<String, Integer> counts = new Map<String, Integer>();
        if (rows == null) {
            return counts;
        }
        for (DigitalWalletTelemetryService.TelemetryUsageRow row : rows) {
            String fp = buildRowFingerprint(row);
            Integer prior = counts.get(fp);
            counts.put(fp, (prior == null ? 0 : prior) + 1);
        }
        return counts;
    }

    /**
     * @description Builds a fingerprint multiset restricted to rows matching targetTs (MW-07).
     * @param rows     Full TelemetryUsageRow list.
     * @param targetTs Exact ISO-8601 eventTime string to match.
     * @return Map of row fingerprint to multiplicity count for targetTs.
     */
    public static Map<String, Integer> buildTimestampMultiset(
        List<DigitalWalletTelemetryService.TelemetryUsageRow> rows,
        String targetTs
    ) {
        Map<String, Integer> counts = new Map<String, Integer>();
        if (rows == null || String.isBlank(targetTs)) {
            return counts;
        }
        for (DigitalWalletTelemetryService.TelemetryUsageRow row : rows) {
            if (targetTs.equals(row.eventTime)) {
                String fp = buildRowFingerprint(row);
                Integer prior = counts.get(fp);
                counts.put(fp, (prior == null ? 0 : prior) + 1);
            }
        }
        return counts;
    }

    /**
     * @description Compares two row fingerprint multisets for exact key and multiplicity equality (MW-07).
     * @param left  First multiset map.
     * @param right Second multiset map.
     * @return True when both maps contain identical keys and counts.
     */
    public static Boolean multisetsEqual(Map<String, Integer> left, Map<String, Integer> right) {
        Map<String, Integer> a = (left == null) ? new Map<String, Integer>() : left;
        Map<String, Integer> b = (right == null) ? new Map<String, Integer>() : right;
        if (a.size() != b.size()) {
            return false;
        }
        for (String key : a.keySet()) {
            if (a.get(key) != b.get(key)) {
                return false;
            }
        }
        return true;
    }

    /**
     * @description Replaces all primary-pass rows matching targetTs with verified replacementRows,
     *              purging phantom OFFSET-shift duplicates and updating totalEmittedByFp cleanly (MW-07).
     * @param targetTs        Exact ISO-8601 tie timestamp to replace.
     * @param replacementRows Verified rows for targetTs from the reconciliation pass.
     * @param state           Active PaginationState whose totalEmittedByFp will be synchronized.
     * @param result          Target TelemetryResult to update in place.
     */
    public static void replaceTimestampRows(
        String targetTs,
        List<DigitalWalletTelemetryService.TelemetryUsageRow> replacementRows,
        PaginationState state,
        DigitalWalletTelemetryService.TelemetryResult result
    ) {
        if (String.isBlank(targetTs) || result == null) {
            return;
        }
        List<DigitalWalletTelemetryService.TelemetryUsageRow> safeReplacement =
            (replacementRows == null) ? new List<DigitalWalletTelemetryService.TelemetryUsageRow>() : replacementRows;
        Map<String, Integer> oldCounts = buildTimestampMultiset(result.rows, targetTs);
        Map<String, Integer> newCounts = buildRowMultiset(safeReplacement);

        List<DigitalWalletTelemetryService.TelemetryUsageRow> rebuilt =
            new List<DigitalWalletTelemetryService.TelemetryUsageRow>();
        Boolean inserted = false;
        for (DigitalWalletTelemetryService.TelemetryUsageRow row : result.rows) {
            if (targetTs.equals(row.eventTime)) {
                if (!inserted) {
                    rebuilt.addAll(safeReplacement);
                    inserted = true;
                }
            } else {
                rebuilt.add(row);
            }
        }
        if (!inserted) {
            rebuilt.addAll(safeReplacement);
        }
        result.rows = rebuilt;
        syncMultisetDelta(oldCounts, newCounts, state, result);
    }

    private static void syncMultisetDelta(
        Map<String, Integer> oldCounts,
        Map<String, Integer> newCounts,
        PaginationState state,
        DigitalWalletTelemetryService.TelemetryResult result
    ) {
        Set<String> allKeys = new Set<String>(oldCounts.keySet());
        allKeys.addAll(newCounts.keySet());
        for (String fp : allKeys) {
            Integer oldC = oldCounts.containsKey(fp) ? oldCounts.get(fp) : 0;
            Integer newC = newCounts.containsKey(fp) ? newCounts.get(fp) : 0;
            Integer delta = newC - oldC;
            if (delta < 0) {
                result.duplicatesFilteredCount += (-delta);
            } else if (delta > 0) {
                result.lateArrivalsRecoveredCount += delta;
            }
            if (state != null) {
                Integer currentTotal = state.totalEmittedByFp.containsKey(fp) ? state.totalEmittedByFp.get(fp) : 0;
                Integer updatedTotal = Math.max(0, currentTotal + delta);
                if (updatedTotal == 0) {
                    state.totalEmittedByFp.remove(fp);
                } else {
                    state.totalEmittedByFp.put(fp, updatedTotal);
                }
            }
        }
    }

    private static Map<String, Integer> collectEmittedCountsAtTimestamp(
        List<DigitalWalletTelemetryService.TelemetryUsageRow> rows,
        String targetTs
    ) {
        Map<String, Integer> counts = new Map<String, Integer>();
        for (Integer i = rows.size() - 1; i >= 0; i--) {
            DigitalWalletTelemetryService.TelemetryUsageRow r = rows[i];
            if (!targetTs.equals(r.eventTime)) {
                break;
            }
            String fp = buildRowFingerprint(r);
            Integer c = counts.get(fp);
            counts.put(fp, (c == null ? 0 : c) + 1);
        }
        return counts;
    }

    private static Integer sumCounts(Map<String, Integer> counts) {
        Integer total = 0;
        for (Integer c : counts.values()) {
            total += c;
        }
        return total;
    }

    /**
     * @description Converts raw Data Cloud SQL output rows into strongly typed TelemetryUsageRow items.
     * @param rawRows Raw column-value maps returned by ISqlQueryGateway.executeDataCloudSql.
     * @return Normalized list of TelemetryUsageRow items.
     */
    public static List<DigitalWalletTelemetryService.TelemetryUsageRow> mapUsageRows(
        List<Map<String, Object>> rawRows
    ) {
        List<DigitalWalletTelemetryService.TelemetryUsageRow> results =
            new List<DigitalWalletTelemetryService.TelemetryUsageRow>();
        if (rawRows == null) {
            return results;
        }
        for (Map<String, Object> raw : rawRows) {
            if (raw != null && !raw.isEmpty()) {
                results.add(toUsageRow(raw));
            }
        }
        return results;
    }

    /**
     * @description Replaces all primary-pass rows at or before cutoffTs with verified sweep rows,
     *              eliminating any duplicated or shifted rows from late-arrival sweeps while
     *              preserving rows strictly after cutoffTs and syncing totalEmittedByFp (MW-07).
     * @param cutoffTs        Inclusive ISO-8601 upper-bound timestamp covered by the verified sweep.
     * @param replacementRows Verified complete rows in [startDate, cutoffTs].
     * @param state           Active PaginationState whose totalEmittedByFp will be synchronized.
     * @param result          Target TelemetryResult to update in place.
     */
    public static void replaceRowsUpToTimestamp(
        String cutoffTs,
        List<DigitalWalletTelemetryService.TelemetryUsageRow> replacementRows,
        PaginationState state,
        DigitalWalletTelemetryService.TelemetryResult result
    ) {
        if (String.isBlank(cutoffTs) || result == null) {
            return;
        }
        List<DigitalWalletTelemetryService.TelemetryUsageRow> safeReplacement =
            (replacementRows == null) ? new List<DigitalWalletTelemetryService.TelemetryUsageRow>() : replacementRows;
        Map<String, Integer> oldCounts = new Map<String, Integer>();
        List<DigitalWalletTelemetryService.TelemetryUsageRow> tailRows =
            new List<DigitalWalletTelemetryService.TelemetryUsageRow>();
        for (DigitalWalletTelemetryService.TelemetryUsageRow row : result.rows) {
            if (String.isNotBlank(row.eventTime) && row.eventTime <= cutoffTs) {
                String fp = buildRowFingerprint(row);
                Integer c = oldCounts.get(fp);
                oldCounts.put(fp, (c == null ? 0 : c) + 1);
            } else {
                tailRows.add(row);
            }
        }
        Map<String, Integer> newCounts = buildRowMultiset(safeReplacement);
        List<DigitalWalletTelemetryService.TelemetryUsageRow> rebuilt =
            new List<DigitalWalletTelemetryService.TelemetryUsageRow>();
        rebuilt.addAll(safeReplacement);
        rebuilt.addAll(tailRows);
        result.rows = rebuilt;
        syncMultisetDelta(oldCounts, newCounts, state, result);
    }

    /**
     * @description Finalizes TelemetryResult status (OK, STALE_DATA, or NO_DATA) from fetched rows.
     *              Preserves explicit ERROR and INSUFFICIENT_PERMISSION statuses verbatim (MW-07).
     * @param result TelemetryResult populated with fetched rows.
     * @param opts   TelemetryQueryOptions containing optional staleness threshold.
     */
    public static void finalizeStatus(
        DigitalWalletTelemetryService.TelemetryResult result,
        DigitalWalletTelemetryService.TelemetryQueryOptions opts
    ) {
        if (result.status == 'ERROR' || result.status == 'INSUFFICIENT_PERMISSION') {
            result.isComplete = false;
            result.hasMore = false;
            return;
        }
        if (result.hasMore == true || result.isComplete == false) {
            result.status = 'PARTIAL_TRUNCATED';
            result.isComplete = false;
            if (String.isBlank(result.statusDetail)) {
                result.statusDetail = 'Telemetry query reached page cap with additional rows remaining; window is incomplete.';
            }
            if (!result.rows.isEmpty()) {
                result.latestEventAt = extractLatestEventTime(result.rows);
            }
            return;
        }
        if (result.rows.isEmpty()) {
            result.status = 'NO_DATA';
            result.isComplete = true;
            result.statusDetail = 'No TenantEnrichedUsageEvent__dll rows matched the requested window.';
            return;
        }
        result.latestEventAt = extractLatestEventTime(result.rows);
        Integer maxHrs = (opts.maxStalenessHours == null) ? 0 : opts.maxStalenessHours;
        Boolean isStale = (maxHrs > 0 && result.latestEventAt != null
            && result.latestEventAt < Datetime.now().addHours(-maxHrs));
        result.status = isStale ? 'STALE_DATA' : 'OK';
        result.isComplete = !isStale;
        result.statusDetail = isStale
            ? ('Latest telemetry timestamp is older than ' + maxHrs + ' hours.')
            : ('Retrieved complete window of ' + result.rows.size() + ' telemetry row(s).');
    }

    /**
     * @description Reads the first non-null String value matching any candidate key from an untyped map.
     * @param source Untyped map payload.
     * @param keys   Ordered candidate keys.
     * @return Trimmed String value, or null if absent.
     */
    public static String readString(Map<String, Object> source, List<String> keys) {
        for (String key : keys) {
            Object val = source.get(key);
            if (val != null) {
                return String.valueOf(val).trim();
            }
        }
        return null;
    }

    /**
     * @description Reads the first parseable Decimal value matching any candidate key from an untyped map.
     * @param source   Untyped map payload.
     * @param keys     Ordered candidate keys.
     * @param fallback Default Decimal value when absent or non-numeric (may be null).
     * @return Parsed Decimal or fallback.
     */
    public static Decimal readDecimal(Map<String, Object> source, List<String> keys, Decimal fallback) {
        for (String key : keys) {
            Object val = source.get(key);
            if (val != null) {
                try {
                    return Decimal.valueOf(String.valueOf(val));
                } catch (Exception ex) {
                    return fallback;
                }
            }
        }
        return fallback;
    }

    private static Datetime extractLatestEventTime(List<DigitalWalletTelemetryService.TelemetryUsageRow> rows) {
        Datetime latest = null;
        for (DigitalWalletTelemetryService.TelemetryUsageRow row : rows) {
            Datetime parsed = tryParseUtcTimestamp(String.isNotBlank(row.eventTime) ? row.eventTime : row.eventDate);
            if (parsed != null && (latest == null || parsed > latest)) {
                latest = parsed;
            }
        }
        return latest;
    }

    private static DigitalWalletTelemetryService.TelemetryUsageRow toUsageRow(Map<String, Object> raw) {
        DigitalWalletTelemetryService.TelemetryUsageRow row =
            new DigitalWalletTelemetryService.TelemetryUsageRow();
        String rawTime = readString(raw, new List<String>{ 'eventtime__c', 'EventTime__c', 'EventDate__c', 'eventDate' });
        row.eventTime = rawTime;
        row.eventDate = String.isBlank(rawTime) ? null : rawTime.left(10);
        row.resourceApiName = readString(
            raw,
            new List<String>{ 'resourceidorapiname__c', 'ResourceIdOrApiName__c', 'ResourceApiName__c', 'resourceApiName' }
        );
        row.unitType = readString(raw, new List<String>{ 'unittype__c', 'UnitType__c', 'unitType' });
        String explicitActionType = readString(raw, new List<String>{ 'ActionType__c', 'actionType' });
        row.hasExplicitActionType = String.isNotBlank(explicitActionType);
        row.actionType = row.hasExplicitActionType ? explicitActionType : row.unitType;
        row.orgId = readString(raw, new List<String>{ 'orgid__c', 'OrgId__c', 'orgId' });
        row.environmentType = readString(raw, new List<String>{ 'environmenttype__c', 'EnvironmentType__c', 'environmentType' });
        row.departmentCostCenter = readString(raw, new List<String>{ 'CostCenter__c', 'departmentCostCenter' });
        row.usageCategory = readString(raw, new List<String>{ 'UsageCategory__c', 'usageCategory' });
        row.correlationKey = readString(raw, new List<String>{ 'CorrelationKey__c', 'correlationKey' });
        row.actionCount = readDecimal(raw, new List<String>{ 'TotalActions', 'actionCount', 'ActionCount__c' }, null);
        row.hasExplicitActionCount = (row.actionCount != null && row.actionCount > 0);
        row.creditsConsumed = readDecimal(
            raw,
            new List<String>{ 'unitsconsumed__c', 'UnitsConsumed__c', 'TotalCredits', 'creditsConsumed' },
            0
        );
        row.billedUnitPriceUsd = readDecimal(
            raw,
            new List<String>{ 'UnitPriceUsd', 'billedUnitPriceUsd' },
            null
        );
        row.hasExplicitUnitPrice = (row.billedUnitPriceUsd != null && row.billedUnitPriceUsd > 0);
        row.triggeredDownstreamFlow = readNullableBoolean(raw, new List<String>{ 'TriggeredFlow', 'triggeredDownstreamFlow' });
        row.hasExplicitTriggerCascade = (row.triggeredDownstreamFlow != null);
        row.meteringStage = 'BILLED_EXECUTION';
        return row;
    }

    private static Datetime tryParseUtcTimestamp(String raw) {
        if (String.isBlank(raw)) {
            return null;
        }
        try {
            String trimmed = raw.trim();
            if (trimmed.length() == 10) {
                return Datetime.valueOfGmt(trimmed + ' 23:59:59');
            }
            return Datetime.valueOfGmt(trimmed.replace('T', ' ').replace('Z', '').left(19));
        } catch (Exception ex) {
            return null;
        }
    }

    private static Boolean readNullableBoolean(Map<String, Object> source, List<String> keys) {
        for (String key : keys) {
            if (!source.containsKey(key)) {
                continue;
            }
            Object val = source.get(key);
            if (val == null) {
                return null;
            }
            if (val instanceof Boolean) {
                return (Boolean) val;
            }
            String normalized = String.valueOf(val).trim().toLowerCase();
            if (TRUTHY_STRINGS.contains(normalized)) {
                return true;
            }
            if (FALSY_STRINGS.contains(normalized)) {
                return false;
            }
            return null;
        }
        return null;
    }
}

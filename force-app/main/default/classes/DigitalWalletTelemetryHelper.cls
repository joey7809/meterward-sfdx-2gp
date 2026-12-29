/**
 * @description Supporting helper for DigitalWalletTelemetryService handling DLO row normalization,
 *              staleness timestamp extraction, and untyped payload field readers.
 */
public with sharing class DigitalWalletTelemetryHelper {

    private static final Set<String> TRUTHY_STRINGS = new Set<String>{ 'true', '1', 'yes' };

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
     * @description Finalizes TelemetryResult status (OK, STALE_DATA, or NO_DATA) from fetched rows.
     * @param result TelemetryResult populated with fetched rows.
     * @param opts   TelemetryQueryOptions containing optional staleness threshold.
     */
    public static void finalizeStatus(
        DigitalWalletTelemetryService.TelemetryResult result,
        DigitalWalletTelemetryService.TelemetryQueryOptions opts
    ) {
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
        row.actionType = readString(raw, new List<String>{ 'ActionType__c', 'actionType', 'unittype__c', 'UnitType__c' });
        row.orgId = readString(raw, new List<String>{ 'orgid__c', 'OrgId__c', 'orgId' });
        row.environmentType = readString(raw, new List<String>{ 'environmenttype__c', 'EnvironmentType__c', 'environmentType' });
        row.departmentCostCenter = readString(raw, new List<String>{ 'CostCenter__c', 'departmentCostCenter' });
        row.usageCategory = readString(raw, new List<String>{ 'UsageCategory__c', 'usageCategory' });
        row.correlationKey = readString(raw, new List<String>{ 'CorrelationKey__c', 'correlationKey' });
        row.actionCount = readDecimal(raw, new List<String>{ 'TotalActions', 'actionCount', 'ActionCount__c' }, 1);
        row.creditsConsumed = readDecimal(
            raw,
            new List<String>{ 'unitsconsumed__c', 'UnitsConsumed__c', 'TotalCredits', 'creditsConsumed' },
            0
        );
        row.billedUnitPriceUsd = readDecimal(
            raw,
            new List<String>{ 'UnitPriceUsd', 'billedUnitPriceUsd' },
            DigitalWalletTelemetryService.STANDARD_USD_PER_CREDIT
        );
        row.triggeredDownstreamFlow = readBoolean(raw, new List<String>{ 'TriggeredFlow', 'triggeredDownstreamFlow' });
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

    private static Boolean readBoolean(Map<String, Object> source, List<String> keys) {
        for (String key : keys) {
            Object val = source.get(key);
            if (val != null) {
                return (val instanceof Boolean)
                    ? (Boolean) val
                    : TRUTHY_STRINGS.contains(String.valueOf(val).trim().toLowerCase());
            }
        }
        return false;
    }
}

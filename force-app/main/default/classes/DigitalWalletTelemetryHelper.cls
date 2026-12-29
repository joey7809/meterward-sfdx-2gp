/**
 * @description Supporting helper for DigitalWalletTelemetryService handling DLO row
 *              normalization, Digital Wallet card snapshot assembly, and safe untyped
 *              payload parsing under strict with sharing.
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
     * @description Builds a DigitalWalletCardSnapshot from standard computeConsumption outputs.
     * @param safeCardType Validated consumption card identifier.
     * @param outputs      Raw output map returned by ISqlQueryGateway.invokeComputeConsumption.
     * @return Populated DigitalWalletCardSnapshot.
     */
    public static DigitalWalletTelemetryService.DigitalWalletCardSnapshot buildWalletSnapshot(
        String safeCardType,
        Map<String, Object> outputs
    ) {
        DigitalWalletTelemetryService.DigitalWalletCardSnapshot snapshot =
            new DigitalWalletTelemetryService.DigitalWalletCardSnapshot();
        snapshot.cardType = safeCardType;
        snapshot.retrievedAt = Datetime.now();

        if (outputs == null || outputs.isEmpty()) {
            snapshot.available = false;
            snapshot.statusNote = 'No output returned from standard computeConsumption action.';
            return snapshot;
        }

        snapshot.available = readBoolean(outputs, new List<String>{ 'available' });
        snapshot.entitledCredits = readDecimal(outputs, new List<String>{ 'entitledCredits', 'totalEntitlement' }, 0);
        snapshot.consumedCredits = readDecimal(outputs, new List<String>{ 'consumedCredits', 'totalConsumption' }, 0);
        snapshot.remainingCredits = Math.max(0, snapshot.entitledCredits - snapshot.consumedCredits);
        snapshot.burnPercentage = (snapshot.entitledCredits > 0)
            ? ((snapshot.consumedCredits / snapshot.entitledCredits) * 100).setScale(2)
            : 0;
        snapshot.estimatedRemainingUsd =
            (snapshot.remainingCredits * DigitalWalletTelemetryService.STANDARD_USD_PER_CREDIT).setScale(2);
        snapshot.statusNote = readString(outputs, new List<String>{ 'reason', 'statusNote' });
        if (String.isBlank(snapshot.statusNote)) {
            snapshot.statusNote = snapshot.available
                ? 'Digital Wallet telemetry synchronized (0 extra Flex Credits).'
                : 'Digital Wallet action unavailable; operating on Layer 1/Audit Log telemetry.';
        }
        return snapshot;
    }

    private static DigitalWalletTelemetryService.TelemetryUsageRow toUsageRow(Map<String, Object> raw) {
        DigitalWalletTelemetryService.TelemetryUsageRow row =
            new DigitalWalletTelemetryService.TelemetryUsageRow();
        row.eventDate = readString(raw, new List<String>{ 'EventDate__c', 'eventDate' });
        row.resourceApiName = readString(raw, new List<String>{ 'ResourceApiName__c', 'resourceApiName' });
        row.actionType = readString(raw, new List<String>{ 'ActionType__c', 'actionType' });
        row.departmentCostCenter = readString(raw, new List<String>{ 'CostCenter__c', 'departmentCostCenter' });
        row.usageCategory = readString(raw, new List<String>{ 'UsageCategory__c', 'usageCategory' });
        row.environmentType = readString(raw, new List<String>{ 'EnvironmentType__c', 'environmentType' });
        row.correlationKey = readString(raw, new List<String>{ 'CorrelationKey__c', 'correlationKey' });
        row.actionCount = readDecimal(raw, new List<String>{ 'TotalActions', 'actionCount' }, 0);
        row.creditsConsumed = readDecimal(raw, new List<String>{ 'TotalCredits', 'creditsConsumed' }, 0);
        row.billedUnitPriceUsd = readDecimal(
            raw,
            new List<String>{ 'UnitPriceUsd', 'billedUnitPriceUsd' },
            DigitalWalletTelemetryService.STANDARD_USD_PER_CREDIT
        );
        row.triggeredDownstreamFlow = readBoolean(
            raw,
            new List<String>{ 'TriggeredFlow', 'triggeredDownstreamFlow' }
        );
        return row;
    }

    private static String readString(Map<String, Object> source, List<String> keys) {
        for (String key : keys) {
            Object val = source.get(key);
            if (val != null) {
                return String.valueOf(val);
            }
        }
        return null;
    }

    private static Decimal readDecimal(Map<String, Object> source, List<String> keys, Decimal fallback) {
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

    private static Boolean readBoolean(Map<String, Object> source, List<String> keys) {
        for (String key : keys) {
            Object val = source.get(key);
            if (val != null) {
                if (val instanceof Boolean) {
                    return (Boolean) val;
                }
                return TRUTHY_STRINGS.contains(String.valueOf(val).trim().toLowerCase());
            }
        }
        return false;
    }
}

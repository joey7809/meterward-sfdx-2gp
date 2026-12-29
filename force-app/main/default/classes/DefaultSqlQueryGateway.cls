/**
 * @description Production Zero-Egress On-Platform implementation of ISqlQueryGateway.
 *              Uses Salesforce standard Invocable Actions ('sfsqlquery' and 'computeConsumption')
 *              with strict SQL injection guardrails targeting TenantEnrichedUsageEvent__dll exclusively.
 *              Zero HTTP callouts, zero Named Credentials, zero External Client Apps.
 */
public with sharing class DefaultSqlQueryGateway implements ISqlQueryGateway {

    private static final String ALLOWED_TELEMETRY_DLO = 'TenantEnrichedUsageEvent__dll';
    private static final String ACTION_SF_SQL_QUERY = 'sfsqlquery';
    private static final String ACTION_COMPUTE_CONSUMPTION = 'computeConsumption';

    private static final Pattern ALLOWED_SQL_STRUCTURE_PATTERN = Pattern.compile(
        '^ SELECT (?!.*SELECT).+ FROM TENANTENRICHEDUSAGEEVENT__DLL .*$'
    );

    private static final Pattern FORBIDDEN_SQL_PATTERN = Pattern.compile(
        '(?i)(;|--|/\\*|\\*/|\\b(UNION|JOIN|DROP|DELETE|INSERT|UPDATE|ALTER|TRUNCATE|MERGE|EXEC|EXECUTE|INTO|CALL|GRANT|REVOKE)\\b|\\bFROM\\s+TENANTENRICHEDUSAGEEVENT__DLL\\s*,)'
    );

    /**
     * @description Custom security exception raised when a SQL query violates the read-only DLO allowlist.
     */
    public class SqlSecurityException extends Exception {}

    /**
     * @description Validates read-only SELECT allowlist and executes query via standard 'sfsqlquery' action.
     * @param sqlQuery   Read-only ANSI SQL query targeting TenantEnrichedUsageEvent__dll.
     * @param bindParams Optional diagnostic/filter parameters.
     * @return Normalized list of column-value maps; empty list if Data 360 action is unavailable in the org.
     */
    public List<Map<String, Object>> executeDataCloudSql(String sqlQuery, Map<String, Object> bindParams) {
        validateReadOnlyTelemetrySql(sqlQuery);
        try {
            Invocable.Action sqlAction = Invocable.Action.createStandardAction(ACTION_SF_SQL_QUERY);
            sqlAction.setInvocationParameter('sqlQuery', sqlQuery);
            if (bindParams != null) {
                Object rawSpace = bindParams.get('dataSpace');
                if (rawSpace instanceof String && isSafeIdentifier((String) rawSpace)) {
                    sqlAction.setInvocationParameter('dataSpace', (String) rawSpace);
                }
            }
            return extractRowsFromOutput(extractSuccessOutput(sqlAction.invoke()));
        } catch (Exception ex) {
            return new List<Map<String, Object>>();
        }
    }

    /**
     * @description Invokes Salesforce standard 'computeConsumption' invocable action for Digital Wallet cards.
     * @param inputs Parameters such as consumptionCardType or startDate/endDate.
     * @return Map of output metrics, or graceful status map if Digital Wallet action is unavailable.
     */
    public Map<String, Object> invokeComputeConsumption(Map<String, Object> inputs) {
        Map<String, Object> responseMap = new Map<String, Object>();
        try {
            Invocable.Action walletAction = Invocable.Action.createStandardAction(ACTION_COMPUTE_CONSUMPTION);
            applySafeInputs(walletAction, inputs);
            Map<String, Object> outputs = extractSuccessOutput(walletAction.invoke());
            if (outputs == null) {
                responseMap.put('available', false);
                responseMap.put('reason', 'Digital Wallet computeConsumption returned unsuccessful status.');
                return responseMap;
            }
            responseMap.putAll(outputs);
            responseMap.put('available', true);
        } catch (Exception ex) {
            responseMap.put('available', false);
            responseMap.put('reason', 'Digital Wallet computeConsumption unavailable in current org edition.');
        }
        return responseMap;
    }

    /**
     * @description Performs a lightweight schema/action check for TenantEnrichedUsageEvent__dll reachability.
     * @return True when DLO metadata is present in org global describe.
     */
    public Boolean isTelemetryDloAccessible() {
        Map<String, Schema.SObjectType> globalDesc = Schema.getGlobalDescribe();
        return globalDesc != null && globalDesc.containsKey(ALLOWED_TELEMETRY_DLO.toLowerCase());
    }

    /**
     * @description Strictly validates that SQL is a single read-only SELECT targeting TenantEnrichedUsageEvent__dll.
     *              Public static for direct unit testing and transparent Checkmarx/Code Analyzer review.
     * @param sqlQuery Candidate ANSI SQL string.
     */
    public static void validateReadOnlyTelemetrySql(String sqlQuery) {
        String violation = null;
        if (String.isBlank(sqlQuery)) {
            violation = 'SQL query cannot be blank.';
        } else {
            String normalized = ' ' + sqlQuery.trim().replaceAll('\\s+', ' ').toUpperCase() + ' ';
            if (!ALLOWED_SQL_STRUCTURE_PATTERN.matcher(normalized).matches()) {
                violation = 'Only single read-only SELECT statements targeting ' + ALLOWED_TELEMETRY_DLO + ' are permitted.';
            } else if (FORBIDDEN_SQL_PATTERN.matcher(normalized).find()) {
                violation = 'Forbidden SQL token, join, or keyword detected.';
            }
        }
        if (violation != null) {
            throw new SqlSecurityException(violation);
        }
    }

    /**
     * @description Validates strict alphanumeric + underscore/hyphen identifier format (prevents injection).
     * @param candidate Identifier string to validate.
     * @return True if candidate matches ^[A-Za-z0-9_\\-]{1,80}$.
     */
    public static Boolean isSafeIdentifier(String candidate) {
        return String.isNotBlank(candidate) && Pattern.matches('^[A-Za-z0-9_\\-]{1,80}$', candidate);
    }

    @TestVisible
    private static List<Map<String, Object>> extractRowsFromOutput(Map<String, Object> outputs) {
        List<Map<String, Object>> normalizedRows = new List<Map<String, Object>>();
        if (outputs == null) {
            return normalizedRows;
        }
        Object rawPayload = outputs.containsKey('rows') ? outputs.get('rows') : outputs.get('resultJson');
        Object parsed = (rawPayload instanceof String && String.isNotBlank((String) rawPayload))
            ? JSON.deserializeUntyped((String) rawPayload)
            : rawPayload;
        if (!(parsed instanceof List<Object>)) {
            return normalizedRows;
        }
        for (Object item : (List<Object>) parsed) {
            if (item instanceof Map<String, Object>) {
                normalizedRows.add((Map<String, Object>) item);
            }
        }
        return normalizedRows;
    }

    private static void applySafeInputs(Invocable.Action action, Map<String, Object> inputs) {
        if (inputs == null) {
            return;
        }
        for (String paramKey : inputs.keySet()) {
            Object val = inputs.get(paramKey);
            if (val != null && isSafeIdentifier(paramKey)) {
                action.setInvocationParameter(paramKey, val);
            }
        }
    }

    private static Map<String, Object> extractSuccessOutput(List<Invocable.Action.Result> results) {
        if (results == null || results.isEmpty() || !results[0].isSuccess()) {
            return null;
        }
        Map<String, Object> outputs = results[0].getOutputParameters();
        return outputs == null ? new Map<String, Object>() : outputs;
    }
}

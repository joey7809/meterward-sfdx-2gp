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

    private static final List<String> FORBIDDEN_SQL_SYMBOLS = new List<String>{
        ';', '--', '/*', '*/'
    };

    private static final Pattern FORBIDDEN_SQL_KEYWORD_PATTERN = Pattern.compile(
        '(?i)\\b(UNION|JOIN|DROP|DELETE|INSERT|UPDATE|ALTER|TRUNCATE|MERGE|EXEC|EXECUTE|INTO|CALL|GRANT|REVOKE)\\b'
    );

    private static final Pattern COMMA_JOIN_PATTERN = Pattern.compile(
        '(?i)\\bFROM\\s+TENANTENRICHEDUSAGEEVENT__DLL\\s*,'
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

        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        try {
            Invocable.Action sqlAction = Invocable.Action.createStandardAction(ACTION_SF_SQL_QUERY);
            sqlAction.setInvocationParameter('sqlQuery', sqlQuery);
            if (bindParams != null && bindParams.containsKey('dataSpace')) {
                String dataSpace = String.valueOf(bindParams.get('dataSpace'));
                if (isSafeIdentifier(dataSpace)) {
                    sqlAction.setInvocationParameter('dataSpace', dataSpace);
                }
            }

            List<Invocable.Action.Result> results = sqlAction.invoke();
            if (results != null && !results.isEmpty() && results[0].isSuccess()) {
                Map<String, Object> outputs = results[0].getOutputParameters();
                rows.addAll(extractRowsFromOutput(outputs));
            }
        } catch (Exception ex) {
            // Graceful degradation in orgs where Data 360 / sfsqlquery is not yet provisioned.
            System.debug(LoggingLevel.WARN, 'DefaultSqlQueryGateway: sfsqlquery unavailable -> ' + ex.getMessage());
        }
        return rows;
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
            if (inputs != null) {
                for (String paramKey : inputs.keySet()) {
                    if (isSafeIdentifier(paramKey) && inputs.get(paramKey) != null) {
                        walletAction.setInvocationParameter(paramKey, inputs.get(paramKey));
                    }
                }
            }

            List<Invocable.Action.Result> results = walletAction.invoke();
            if (results != null && !results.isEmpty() && results[0].isSuccess()) {
                Map<String, Object> outputs = results[0].getOutputParameters();
                if (outputs != null) {
                    responseMap.putAll(outputs);
                }
                responseMap.put('available', true);
            } else {
                responseMap.put('available', false);
                responseMap.put('reason', 'Digital Wallet computeConsumption returned unsuccessful status.');
            }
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
        if (String.isBlank(sqlQuery)) {
            throw new SqlSecurityException('SQL query cannot be blank.');
        }
        String normalized = ' ' + sqlQuery.trim().replaceAll('\\s+', ' ').toUpperCase() + ' ';
        if (!normalized.startsWith(' SELECT ')) {
            throw new SqlSecurityException('Only read-only SELECT statements are permitted.');
        }
        if (normalized.indexOf('SELECT', 8) != -1) {
            throw new SqlSecurityException('Subqueries and nested SELECT statements are prohibited.');
        }
        if (!normalized.contains(' FROM ' + ALLOWED_TELEMETRY_DLO.toUpperCase() + ' ')) {
            throw new SqlSecurityException('Queries must target ' + ALLOWED_TELEMETRY_DLO + ' exclusively.');
        }
        for (String symbol : FORBIDDEN_SQL_SYMBOLS) {
            if (normalized.contains(symbol)) {
                throw new SqlSecurityException('Forbidden SQL token detected: ' + symbol);
            }
        }
        if (FORBIDDEN_SQL_KEYWORD_PATTERN.matcher(normalized).find()) {
            throw new SqlSecurityException('Forbidden SQL keyword (JOIN/UNION/DML/DDL) detected.');
        }
        if (COMMA_JOIN_PATTERN.matcher(normalized).find()) {
            throw new SqlSecurityException('Comma joins against secondary tables are prohibited.');
        }
    }

    /**
     * @description Validates strict alphanumeric + underscore/hyphen identifier format (prevents injection).
     * @param candidate Identifier string to validate.
     * @return True if candidate matches ^[A-Za-z0-9_\\-]{1,80}$.
     */
    public static Boolean isSafeIdentifier(String candidate) {
        if (String.isBlank(candidate)) {
            return false;
        }
        return Pattern.matches('^[A-Za-z0-9_\\-]{1,80}$', candidate);
    }

    @TestVisible
    private static List<Map<String, Object>> extractRowsFromOutput(Map<String, Object> outputs) {
        List<Map<String, Object>> normalizedRows = new List<Map<String, Object>>();
        if (outputs == null || outputs.isEmpty()) {
            return normalizedRows;
        }

        Object rawPayload = outputs.containsKey('rows') ? outputs.get('rows') : outputs.get('resultJson');
        if (rawPayload instanceof String && String.isNotBlank((String) rawPayload)) {
            Object parsed = JSON.deserializeUntyped((String) rawPayload);
            if (parsed instanceof List<Object>) {
                for (Object item : (List<Object>) parsed) {
                    if (item instanceof Map<String, Object>) {
                        normalizedRows.add((Map<String, Object>) item);
                    }
                }
            }
        } else if (rawPayload instanceof List<Object>) {
            for (Object item : (List<Object>) rawPayload) {
                if (item instanceof Map<String, Object>) {
                    normalizedRows.add((Map<String, Object>) item);
                }
            }
        }
        return normalizedRows;
    }
}

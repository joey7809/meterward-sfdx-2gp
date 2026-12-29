/**
 * @description Production Zero-Egress On-Platform implementation of ISqlQueryGateway.
 *              Uses Salesforce standard Invocable Actions ('sfsqlquery' and 'computeConsumption')
 *              with strict SQL injection guardrails targeting TenantEnrichedUsageEvent__dll exclusively.
 *              Tracks explicit query status (OK, NO_DATA, ERROR, INSUFFICIENT_PERMISSION) so
 *              telemetry failures are never silently masked as zero consumption.
 */
public with sharing class DefaultSqlQueryGateway implements ISqlQueryGateway {

    private static final String ALLOWED_TELEMETRY_DLO = 'TenantEnrichedUsageEvent__dll';
    private static final Pattern ALLOWED_SQL_STRUCTURE_PATTERN = Pattern.compile(
        '^ SELECT (?!.*SELECT).+ FROM TENANTENRICHEDUSAGEEVENT__DLL .*$'
    );
    private static final Pattern FORBIDDEN_SQL_PATTERN = Pattern.compile(
        '(?i)(;|--|/\\*|\\*/|\\b(UNION|JOIN|DROP|DELETE|INSERT|UPDATE|ALTER|TRUNCATE|MERGE|EXEC|EXECUTE|INTO|CALL|GRANT|REVOKE)\\b|\\bFROM\\s+TENANTENRICHEDUSAGEEVENT__DLL\\s*,)'
    );

    /** @description Explicit status from the most recent executeDataCloudSql invocation. */
    public String lastQueryStatus = 'NO_DATA';
    /** @description Sanitized error detail when lastQueryStatus is ERROR or INSUFFICIENT_PERMISSION. */
    public String lastQueryError;

    /**
     * @description Custom security exception raised when a SQL query violates the read-only DLO allowlist.
     */
    public class SqlSecurityException extends Exception {}

    /**
     * @description Validates read-only SELECT allowlist and executes query via standard 'sfsqlquery' action.
     * @param sqlQuery   Read-only ANSI SQL query targeting TenantEnrichedUsageEvent__dll.
     * @param bindParams Optional diagnostic/filter parameters (e.g., dataSpace).
     * @return Normalized list of column-value maps; empty list on error or no data (check lastQueryStatus).
     */
    public List<Map<String, Object>> executeDataCloudSql(String sqlQuery, Map<String, Object> bindParams) {
        validateReadOnlyTelemetrySql(sqlQuery);
        this.lastQueryStatus = 'NO_DATA';
        this.lastQueryError = null;
        try {
            Invocable.Action sqlAction = Invocable.Action.createStandardAction('sfsqlquery');
            sqlAction.setInvocationParameter('sqlQuery', sqlQuery);
            Object rawSpace = (bindParams == null) ? null : bindParams.get('dataSpace');
            if (rawSpace instanceof String && isSafeIdentifier((String) rawSpace)) {
                sqlAction.setInvocationParameter('dataSpace', (String) rawSpace);
            }
            return processSqlResults(sqlAction.invoke());
        } catch (Exception ex) {
            this.lastQueryStatus = (ex instanceof System.NoAccessException)
                ? 'INSUFFICIENT_PERMISSION'
                : classifyMessageStatus(ex.getMessage());
            this.lastQueryError = String.valueOf(ex.getMessage()).left(240);
            return new List<Map<String, Object>>();
        }
    }

    /**
     * @description Invokes Salesforce standard 'computeConsumption' invocable action for Digital Wallet cards.
     * @param inputs Parameters such as consumptionCardType or startDate/endDate.
     * @return Map of output metrics including explicit status on failure.
     */
    public Map<String, Object> invokeComputeConsumption(Map<String, Object> inputs) {
        Map<String, Object> responseMap = new Map<String, Object>();
        try {
            Invocable.Action walletAction = Invocable.Action.createStandardAction('computeConsumption');
            applySafeInputs(walletAction, inputs);
            List<Invocable.Action.Result> results = walletAction.invoke();
            Map<String, Object> outputs = extractSuccessOutput(results);
            if (outputs == null) {
                String errText = extractFailureReason(results);
                responseMap.put('available', false);
                responseMap.put('status', classifyMessageStatus(errText));
                responseMap.put('reason', errText.left(240));
                return responseMap;
            }
            responseMap.putAll(outputs);
            responseMap.put('available', true);
        } catch (Exception ex) {
            responseMap.put('available', false);
            responseMap.put('status', (ex instanceof System.NoAccessException)
                ? 'INSUFFICIENT_PERMISSION'
                : classifyMessageStatus(ex.getMessage()));
            responseMap.put('reason', String.valueOf(ex.getMessage()).left(240));
        }
        return responseMap;
    }

    /**
     * @description Performs a lightweight schema check for TenantEnrichedUsageEvent__dll reachability.
     * @return True when DLO metadata is present in org global describe.
     */
    public Boolean isTelemetryDloAccessible() {
        return Schema.getGlobalDescribe().containsKey(ALLOWED_TELEMETRY_DLO.toLowerCase());
    }

    /**
     * @description Strictly validates that SQL is a single read-only SELECT targeting TenantEnrichedUsageEvent__dll.
     * @param sqlQuery Candidate ANSI SQL string.
     */
    public static void validateReadOnlyTelemetrySql(String sqlQuery) {
        if (String.isBlank(sqlQuery)) {
            throw new SqlSecurityException('SQL query cannot be blank.');
        }
        String normalized = ' ' + sqlQuery.trim().replaceAll('\\s+', ' ').toUpperCase() + ' ';
        if (!ALLOWED_SQL_STRUCTURE_PATTERN.matcher(normalized).matches()) {
            throw new SqlSecurityException(
                'Only single read-only SELECT statements targeting ' + ALLOWED_TELEMETRY_DLO + ' are permitted.'
            );
        }
        if (FORBIDDEN_SQL_PATTERN.matcher(normalized).find()) {
            throw new SqlSecurityException('Forbidden SQL token, join, or keyword detected.');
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

    /**
     * @description Classifies an error string into INSUFFICIENT_PERMISSION or ERROR.
     * @param rawMessage Raw exception or action error text.
     * @return 'INSUFFICIENT_PERMISSION' or 'ERROR'.
     */
    public static String classifyMessageStatus(String rawMessage) {
        return DigitalWalletSqlBuilder.classifyMessageStatus(rawMessage);
    }

    @TestVisible
    private static List<Map<String, Object>> extractRowsFromOutput(Map<String, Object> outputs) {
        return DigitalWalletSqlBuilder.extractRowsFromOutput(outputs);
    }

    private List<Map<String, Object>> processSqlResults(List<Invocable.Action.Result> results) {
        Map<String, Object> outputs = extractSuccessOutput(results);
        if (outputs == null) {
            String errText = extractFailureReason(results);
            this.lastQueryStatus = classifyMessageStatus(errText);
            this.lastQueryError = errText.left(240);
            return new List<Map<String, Object>>();
        }
        List<Map<String, Object>> rows = extractRowsFromOutput(outputs);
        this.lastQueryStatus = rows.isEmpty() ? 'NO_DATA' : 'OK';
        return rows;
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

    private static String extractFailureReason(List<Invocable.Action.Result> results) {
        if (results == null || results.isEmpty() || results[0].getErrors().isEmpty()) {
            return 'Standard invocable action returned unsuccessful status.';
        }
        Invocable.Action.Error firstErr = results[0].getErrors()[0];
        return firstErr.getCode() + ': ' + firstErr.getMessage();
    }
}

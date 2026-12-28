/**
 * @description Injectable on-platform gateway for Data 360 / Digital Wallet forensic telemetry.
 *              Supports zero-credit ANSI SQL reads against TenantEnrichedUsageEvent__dll via
 *              standard sfsqlquery action and Digital Wallet card snapshots via computeConsumption.
 *              100% On-Platform Zero-Egress: zero external HTTP callouts or Named Credentials.
 */
public interface ISqlQueryGateway {
    /**
     * @description Executes a validated read-only ANSI SQL query against TenantEnrichedUsageEvent__dll.
     * @param sqlQuery   Read-only SELECT query vetted by strict allowlist rules.
     * @param bindParams Optional logical metadata parameters for logging/mocking.
     * @return List of row maps (column name -> value).
     */
    List<Map<String, Object>> executeDataCloudSql(String sqlQuery, Map<String, Object> bindParams);

    /**
     * @description Invokes Salesforce standard Invocable Action 'computeConsumption' for Digital Wallet cards.
     * @param inputs Standard action input parameters (e.g., consumptionCardType, dataSpaceName).
     * @return Map of output parameters returned by computeConsumption.
     */
    Map<String, Object> invokeComputeConsumption(Map<String, Object> inputs);

    /**
     * @description Checks whether the TenantEnrichedUsageEvent__dll Data Lake Object is reachable in this org.
     * @return True when Data 360 telemetry DLO is available.
     */
    Boolean isTelemetryDloAccessible();
}

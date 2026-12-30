/**
 * @description Validated read-only ANSI SQL builder and response helper targeting Salesforce's
 *              reference TenantEnrichedUsageEvent__dll schema with configurable column mappings,
 *              org/bot filters, offset/cursor pagination, and error classification.
 */
public with sharing class DigitalWalletSqlBuilder {

    private static final Pattern ISO_TIMESTAMP_PATTERN = Pattern.compile(
        '^\\d{4}-\\d{2}-\\d{2}(T\\d{2}:\\d{2}:\\d{2}(\\.\\d{1,3})?Z?)?$'
    );
    private static final Pattern PERM_ERROR_PATTERN = Pattern.compile(
        '(?i)(insufficient|permission|unauthorized|forbidden|access denied)'
    );

    /**
     * @description Builds validated read-only ANSI SQL targeting TenantEnrichedUsageEvent__dll.
     * @param options    TelemetryQueryOptions supplying dates, filters, pagination, and column map.
     * @param pageOffset Non-negative row offset for the current page.
     * @return Validated ANSI SQL string.
     */
    public static String buildTelemetrySql(
        DigitalWalletTelemetryService.TelemetryQueryOptions options,
        Integer pageOffset
    ) {
        DigitalWalletTelemetryService.DloSchemaMapping cols =
            (options.schemaMapping == null)
                ? new DigitalWalletTelemetryService.DloSchemaMapping()
                : options.schemaMapping;

        List<String> selectCols = buildSelectColumnList(cols);
        String timeCol = requireSafeColumn(cols.eventTimeColumn, 'eventtime__c');
        String orgCol = requireSafeColumn(cols.orgIdColumn, 'orgid__c');
        String envCol = requireSafeColumn(cols.environmentTypeColumn, 'environmenttype__c');
        String resCol = requireSafeColumn(cols.resourceApiNameColumn, 'resourceidorapiname__c');
        String unitCol = requireSafeColumn(cols.unitTypeColumn, 'unittype__c');
        String amtCol = requireSafeColumn(cols.unitsConsumedColumn, 'unitsconsumed__c');
        String whereClause = buildWhereClause(options, cols, timeCol);
        Integer safeLimit = clampPageSize(options.pageSize);
        Integer safeOffset = (pageOffset == null || pageOffset < 0) ? 0 : pageOffset;

        // MW-07: Deterministic composite ORDER BY with tie-breaker columns prevents skipped/duplicated
        // rows when multiple events share identical eventtime__c timestamps across page boundaries.
        String orderByClause = 'ORDER BY ' + timeCol + ' ASC, ' + orgCol + ' ASC, '
            + envCol + ' ASC, ' + resCol + ' ASC, ' + unitCol + ' ASC, ' + amtCol + ' ASC ';

        String ansiSql = 'SELECT ' + String.join(selectCols, ', ')
            + ' FROM TenantEnrichedUsageEvent__dll '
            + whereClause + ' '
            + orderByClause
            + 'LIMIT ' + safeLimit + ' OFFSET ' + safeOffset;

        DefaultSqlQueryGateway.validateReadOnlyTelemetrySql(ansiSql);
        return ansiSql;
    }

    /**
     * @description Normalizes a page size into the valid Data Cloud SQL range (1..2000).
     * @param rawSize Requested page size.
     * @return Clamped integer page size.
     */
    public static Integer clampPageSize(Integer rawSize) {
        return (rawSize == null || rawSize <= 0) ? 2000 : Math.min(2000, rawSize);
    }

    /**
     * @description Normalizes start/end dates and returns a non-null TelemetryQueryOptions instance.
     * @param input Caller-supplied options (may be null).
     * @return Normalized TelemetryQueryOptions.
     */
    public static DigitalWalletTelemetryService.TelemetryQueryOptions normalizeOptions(
        DigitalWalletTelemetryService.TelemetryQueryOptions input
    ) {
        DigitalWalletTelemetryService.TelemetryQueryOptions opts =
            (input == null) ? new DigitalWalletTelemetryService.TelemetryQueryOptions() : input;
        Date todayUtc = DigitalWalletTelemetryService.resolveNowUtc().dateGmt();
        Date s = (opts.startDate == null) ? todayUtc.addDays(-30) : opts.startDate;
        Date e = (opts.endDate == null) ? todayUtc : opts.endDate;
        opts.startDate = (e < s) ? e : s;
        opts.endDate = (e < s) ? s : e;
        return opts;
    }

    /**
     * @description Classifies an error string into INSUFFICIENT_PERMISSION or ERROR.
     * @param rawMessage Raw exception or action error text.
     * @return 'INSUFFICIENT_PERMISSION' or 'ERROR'.
     */
    public static String classifyMessageStatus(String rawMessage) {
        return (String.isNotBlank(rawMessage) && PERM_ERROR_PATTERN.matcher(rawMessage).find())
            ? 'INSUFFICIENT_PERMISSION'
            : 'ERROR';
    }

    /**
     * @description Extracts normalized row maps from a standard sfsqlquery output map.
     * @param outputs Output parameters returned by Invocable.Action.Result.
     * @return Normalized list of column-value maps.
     */
    public static List<Map<String, Object>> extractRowsFromOutput(Map<String, Object> outputs) {
        List<Map<String, Object>> normalizedRows = new List<Map<String, Object>>();
        if (outputs == null) {
            return normalizedRows;
        }
        Object rawPayload = outputs.containsKey('rows') ? outputs.get('rows') : outputs.get('resultJson');
        Object parsed = (rawPayload instanceof String && String.isNotBlank((String) rawPayload))
            ? JSON.deserializeUntyped((String) rawPayload)
            : rawPayload;
        if (parsed instanceof List<Object>) {
            for (Object item : (List<Object>) parsed) {
                if (item instanceof Map<String, Object>) {
                    normalizedRows.add((Map<String, Object>) item);
                }
            }
        }
        return normalizedRows;
    }

    private static String buildWhereClause(
        DigitalWalletTelemetryService.TelemetryQueryOptions options,
        DigitalWalletTelemetryService.DloSchemaMapping cols,
        String timeCol
    ) {
        String startTs = String.valueOf(options.startDate) + 'T00:00:00Z';
        String endTs = String.valueOf(options.endDate) + 'T23:59:59Z';
        return 'WHERE ' + timeCol + ' >= \'' + startTs + '\' AND ' + timeCol + ' <= \'' + endTs + '\''
            + buildFilterClause(cols.orgIdColumn, options.orgIdFilter, 'orgid__c')
            + buildFilterClause(cols.resourceApiNameColumn, options.botApiNameFilter, 'resourceidorapiname__c')
            + buildCursorClause(timeCol, options.cursorToken)
            + buildSnapshotCutoffClause(timeCol, options.snapshotCutoffUtc);
    }

    private static List<String> buildSelectColumnList(DigitalWalletTelemetryService.DloSchemaMapping cols) {
        List<String> selected = new List<String>{
            requireSafeColumn(cols.eventTimeColumn, 'eventtime__c'),
            requireSafeColumn(cols.resourceApiNameColumn, 'resourceidorapiname__c'),
            requireSafeColumn(cols.unitsConsumedColumn, 'unitsconsumed__c'),
            requireSafeColumn(cols.unitTypeColumn, 'unittype__c'),
            requireSafeColumn(cols.orgIdColumn, 'orgid__c'),
            requireSafeColumn(cols.environmentTypeColumn, 'environmenttype__c')
        };
        for (String optCol : new List<String>{
            cols.costCenterColumn, cols.usageCategoryColumn, cols.correlationKeyColumn,
            cols.billedUnitPriceColumn, cols.triggeredFlowColumn
        }) {
            if (String.isNotBlank(optCol)) {
                selected.add(requireSafeColumn(optCol, optCol));
            }
        }
        return selected;
    }

    private static String requireSafeColumn(String configured, String fallback) {
        String candidate = String.isBlank(configured) ? fallback : configured.trim();
        if (!DefaultSqlQueryGateway.isSafeIdentifier(candidate)) {
            throw new DefaultSqlQueryGateway.SqlSecurityException('Invalid DLO column identifier: ' + candidate);
        }
        return candidate;
    }

    private static String buildFilterClause(String colName, String filterValue, String defaultCol) {
        if (String.isBlank(filterValue)) {
            return '';
        }
        String trimmed = filterValue.trim();
        if (!DefaultSqlQueryGateway.isSafeIdentifier(trimmed)) {
            throw new DefaultSqlQueryGateway.SqlSecurityException('Invalid filter format.');
        }
        return ' AND ' + requireSafeColumn(colName, defaultCol) + ' = \'' + trimmed + '\'';
    }

    private static String buildCursorClause(String timeCol, String cursorToken) {
        if (String.isBlank(cursorToken)) {
            return '';
        }
        String trimmed = cursorToken.trim();
        if (!ISO_TIMESTAMP_PATTERN.matcher(trimmed).matches()) {
            throw new DefaultSqlQueryGateway.SqlSecurityException('Invalid ISO-8601 cursorToken format.');
        }
        return ' AND ' + timeCol + ' >= \'' + trimmed + '\'';
    }

    private static String buildSnapshotCutoffClause(String timeCol, String snapshotCutoffUtc) {
        if (String.isBlank(snapshotCutoffUtc)) {
            return '';
        }
        String trimmed = snapshotCutoffUtc.trim();
        if (!ISO_TIMESTAMP_PATTERN.matcher(trimmed).matches()) {
            throw new DefaultSqlQueryGateway.SqlSecurityException('Invalid ISO-8601 snapshotCutoffUtc format.');
        }
        return ' AND ' + timeCol + ' <= \'' + trimmed + '\'';
    }
}

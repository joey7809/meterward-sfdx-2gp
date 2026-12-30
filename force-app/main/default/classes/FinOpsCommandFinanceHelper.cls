/**
 * @description Internal helper for FinOpsCommandController owning CFO Chargeback Matrix queries,
 *              FOCUS-aligned Estimated Allocation CSV export (MW-18, MW-19), production invoice
 *              reconciliation execution (MW-20), invoice variance queries (with literal SOQL null
 *              guards), canonical Evidence Packet generation, and top-level DTO mapping (MW-22).
 */
public with sharing class FinOpsCommandFinanceHelper {

    /**
     * @description Parameter object capturing user-supplied inputs for period invoice reconciliation.
     */
    public class ReconciliationInput {
        public String invoicePeriod;
        public String orderFormRef;
        public Decimal contractedCredits;
        public Decimal billedCredits;
        public Decimal unitPriceUsd;
    }

    /**
     * @description Builds the monthly CFO Chargeback Matrix and illustrative contract optimizer DTO.
     * @param billingPeriod Target YYYY-MM billing period (defaults to current UTC month).
     * @return FinOpsChargebackMatrixDto with department rows, unattributed totals, and FOCUS CSV.
     */
    public static FinOpsChargebackMatrixDto buildChargebackMatrix(String billingPeriod) {
        String safePeriod = normalizePeriod(billingPeriod);
        FinOpsChargebackMatrixDto summary = new FinOpsChargebackMatrixDto();
        summary.billingPeriod = safePeriod;
        summary.billingPeriodStart = CfoChargebackModelHelper.formatBillingPeriodStartUtc(safePeriod);
        summary.billingPeriodEnd = CfoChargebackModelHelper.formatBillingPeriodEndUtc(safePeriod);
        summary.exportDisclaimer = CfoChargebackModelHelper.EXPORT_DISCLAIMER;
        summary.rows = new List<FinOpsChargebackRowDto>();

        List<FinOps_Chargeback_Snapshot__c> cleanSnapshots = queryChargebackSnapshots(safePeriod);
        populateChargebackTotals(summary, cleanSnapshots);
        CfoChargebackQueueable.ContractComparison comp = CfoChargebackQueueable.evaluateContractModels(
            summary.totalFlexCredits * 12,
            new CfoChargebackQueueable.ModelAssumptions()
        );
        summary.comparisonBasis = comp.comparisonBasis;
        summary.modelAssumptionsSummary = comp.assumptionsSummary;
        summary.flexPayGoAnnualUsd = comp.flexPayGoAnnualUsd;
        summary.flexCommitAnnualUsd = comp.flexCommitAnnualUsd;
        summary.profilePricingAnnualUsd = comp.profilePricingAnnualUsd;
        summary.aelaThresholdAnnualUsd = comp.aelaThresholdAnnualUsd;
        summary.recommendedContractModel = comp.recommendedModel;
        summary.estimatedAnnualSavingsUsd = comp.estimatedAnnualSavingsUsd;
        summary.focusCsvContent = CfoChargebackQueueable.generateFocusCsv(cleanSnapshots);
        return summary;
    }

    /**
     * @description Exports formula-safe Estimated Allocation CSV (FOCUS-Aligned) for a billing period.
     * @param billingPeriod Target YYYY-MM billing period.
     * @return Formula-safe CSV string.
     */
    public static String exportChargebackCsv(String billingPeriod) {
        return CfoChargebackQueueable.generateFocusCsv(queryChargebackSnapshots(normalizePeriod(billingPeriod)));
    }

    /**
     * @description Validates Admin CRUD permissions and normalizes the target chargeback period.
     * @param billingPeriod Target YYYY-MM billing period.
     * @return Validated YYYY-MM billing period string.
     */
    public static String validateAndNormalizeChargebackPeriod(String billingPeriod) {
        if (!Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isCreateable()
            || !Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isUpdateable()) {
            throw newAuraException(
                'Access denied: FinOps Guard Admin permissions required to run chargeback allocation.'
            );
        }
        return normalizePeriod(billingPeriod);
    }

    /**
     * @description Queries invoice variance records under USER_MODE with explicit null check
     *              directly enclosing the parameterized SOQL bind for SFGE verification.
     * @param invoicePeriod Optional YYYY-MM audit period filter.
     * @return List of top-level FinOpsInvoiceDiscrepancyDto records.
     */
    public static List<FinOpsInvoiceDiscrepancyDto> fetchInvoiceDiscrepancies(String invoicePeriod) {
        List<FinOpsInvoiceDiscrepancyDto> results = new List<FinOpsInvoiceDiscrepancyDto>();
        if (!Schema.sObjectType.FinOps_Invoice_Discrepancy__c.isAccessible()) {
            return results;
        }
        List<FinOps_Invoice_Discrepancy__c> rawRows = queryDiscrepancyRows(parseOptionalPeriod(invoicePeriod));
        for (SObject sobj : Security.stripInaccessible(AccessType.READABLE, rawRows).getRecords()) {
            results.add(mapDiscrepancyDto((FinOps_Invoice_Discrepancy__c) sobj));
        }
        return results;
    }

    /**
     * @description Executes production period invoice reconciliation via InvoiceDisputeAuditService
     *              after enforcing Admin create/read permissions and returns explicit telemetry status
     *              and completeness alongside independent contract-totals checks (MW-20).
     * @param input     ReconciliationInput containing period, Order Form ref, and optional invoice totals.
     * @param telemetry DigitalWalletTelemetryService instance.
     * @return FinOpsReconciliationResultDto carrying telemetry status, completeness, and findings.
     */
    public static FinOpsReconciliationResultDto runPeriodReconciliation(
        ReconciliationInput input,
        DigitalWalletTelemetryService telemetry
    ) {
        if (!Schema.sObjectType.FinOps_Invoice_Discrepancy__c.isCreateable()
            || !Schema.sObjectType.FinOps_Invoice_Discrepancy__c.isAccessible()) {
            throw newAuraException(
                'Access denied: FinOps Guard Admin permissions required to run period invoice reconciliation.'
            );
        }
        ReconciliationInput safeIn = input == null ? new ReconciliationInput() : input;
        String safePeriod = normalizePeriod(safeIn.invoicePeriod);
        InvoiceDisputeAuditService.OrderFormContract contract = new InvoiceDisputeAuditService.OrderFormContract();
        contract.orderFormReference = String.isBlank(safeIn.orderFormRef) ? ('OF-' + safePeriod) : safeIn.orderFormRef.trim().left(80);
        contract.contractedUsdPerCredit = safeIn.unitPriceUsd;
        contract.contractedPeriodCredits = safeIn.contractedCredits;
        contract.billedPeriodCredits = safeIn.billedCredits;

        InvoiceDisputeAuditService auditSvc = new InvoiceDisputeAuditService(telemetry);
        List<FinOpsInvoiceDiscrepancyDto> dtos = new List<FinOpsInvoiceDiscrepancyDto>();
        for (FinOps_Invoice_Discrepancy__c rec : auditSvc.auditPeriodAgainstOrderForm(safePeriod, contract, true)) {
            dtos.add(mapDiscrepancyDto(rec));
        }

        FinOpsReconciliationResultDto outcome = new FinOpsReconciliationResultDto();
        outcome.auditPeriod = safePeriod;
        outcome.orderFormRef = contract.orderFormReference;
        outcome.telemetryStatus = String.isBlank(auditSvc.lastTelemetryStatus) ? 'ERROR' : auditSvc.lastTelemetryStatus;
        outcome.telemetryDetail = auditSvc.lastTelemetryDetail;
        outcome.telemetryComplete = (auditSvc.lastTelemetryComplete == true);
        outcome.usageReconciliationExecuted = (auditSvc.lastTelemetryComplete == true);
        outcome.contractTotalsEvaluated = (contract.contractedPeriodCredits != null
            && contract.billedPeriodCredits != null);
        outcome.findings = dtos;
        outcome.findingCount = dtos.size();
        return outcome;
    }

    /**
     * @description Builds a canonical Invoice Review & Evidence Packet for selected discrepancies.
     * @param discrepancyIds List of FinOps_Invoice_Discrepancy__c record Ids.
     * @param orderFormRef   Customer Order Form reference string.
     * @param telemetry      DigitalWalletTelemetryService instance.
     * @return Top-level FinOpsDisputePacketDto ready for display or LWS-safe export in LWC.
     */
    public static FinOpsDisputePacketDto buildDisputeEvidencePacket(
        List<Id> discrepancyIds,
        String orderFormRef,
        DigitalWalletTelemetryService telemetry
    ) {
        if (discrepancyIds == null || discrepancyIds.isEmpty()) {
            throw newAuraException('Select at least one variance record to generate a Review Evidence Packet.');
        }
        InvoiceDisputeAuditService.DisputeEvidencePacket packet =
            new InvoiceDisputeAuditService(telemetry).generateDisputeEvidencePacket(discrepancyIds, orderFormRef);

        FinOpsDisputePacketDto result = new FinOpsDisputePacketDto();
        result.packetId = packet.packetId;
        result.orderFormRef = packet.orderFormRef;
        result.generatedAt = packet.generatedAt;
        result.discrepancyCount = packet.discrepancyCount;
        result.quantifiedCount = packet.quantifiedCount;
        result.unquantifiedCount = packet.unquantifiedCount;
        result.totalDisputedUsd = packet.totalDisputedUsd;
        result.combinedEvidenceHash = packet.combinedEvidenceHash;
        result.hashIntegrityLabel = packet.hashIntegrityLabel;
        result.ruleVersion = packet.ruleVersion;
        result.markdownReport = packet.markdownReport;
        result.jsonPayload = packet.jsonPayload;
        return result;
    }

    /**
     * @description Constructs a sanitized AuraHandledException with an explicit user-facing message.
     * @param userFriendlyMessage Safe message displayed to LWC clients.
     * @return Configured AuraHandledException instance.
     */
    public static AuraHandledException newAuraException(String userFriendlyMessage) {
        AuraHandledException ex = new AuraHandledException(userFriendlyMessage);
        ex.setMessage(userFriendlyMessage);
        return ex;
    }

    private static void populateChargebackTotals(
        FinOpsChargebackMatrixDto summary,
        List<FinOps_Chargeback_Snapshot__c> cleanSnapshots
    ) {
        Decimal actions = 0;
        Boolean hasAnyNonNullActions = false;
        Decimal measuredCostUsd = 0;
        Integer measuredRowCount = 0;
        Integer unmeasuredRowCount = 0;
        Decimal estimatedAttempts = 0;
        Decimal estimatedFallbackUsd = 0;
        Boolean hasDloRows = false;
        Boolean hasEstimatedRows = false;
        Boolean hasUnverifiedLegacyRows = false;
        Decimal credits = 0;
        Decimal usd = 0;
        Decimal budget = 0;
        Decimal variance = 0;
        Decimal unattrCr = 0;
        Decimal unattrUsd = 0;

        for (FinOps_Chargeback_Snapshot__c snap : cleanSnapshots) {
            FinOpsChargebackRowDto row = mapChargebackRow(snap);
            summary.rows.add(row);
            Boolean isEstimatedOnly = CfoChargebackRollupHelper.SOURCE_ESTIMATED_DECISION_ATTEMPT.equals(row.allocationSource);
            Boolean isUnverifiedLegacy = CfoChargebackRollupHelper.SOURCE_UNVERIFIED_LEGACY.equals(row.allocationSource);
            if (isEstimatedOnly) {
                hasEstimatedRows = true;
                estimatedFallbackUsd += row.allocatedCostUsd;
                estimatedAttempts += positiveOrZero(row.estimatedAttemptCount);
                unmeasuredRowCount += positiveIntOrOne(row.unmeasuredActionRows);
            } else if (isUnverifiedLegacy) {
                hasUnverifiedLegacyRows = true;
                unmeasuredRowCount += positiveIntOrOne(row.unmeasuredActionRows);
            } else {
                hasDloRows = true;
                if (row.totalActions != null) {
                    actions += row.totalActions;
                    hasAnyNonNullActions = true;
                }
                if (row.measuredActionRows != null || row.unmeasuredActionRows != null) {
                    Integer mRows = row.measuredActionRows == null ? 0 : row.measuredActionRows;
                    Integer uRows = row.unmeasuredActionRows == null ? 0 : row.unmeasuredActionRows;
                    measuredRowCount += mRows;
                    unmeasuredRowCount += uRows;
                    if (row.measuredActionsCostUsd != null) {
                        measuredCostUsd += row.measuredActionsCostUsd;
                    } else if (mRows > 0 && uRows == 0) {
                        measuredCostUsd += row.allocatedCostUsd;
                    }
                } else if (row.totalActions != null && row.totalActions > 0) {
                    measuredCostUsd += row.allocatedCostUsd;
                    measuredRowCount += 1;
                } else {
                    unmeasuredRowCount += 1;
                }
            }
            credits += row.totalFlexCredits;
            usd += row.allocatedCostUsd;
            budget += row.budgetUsd;
            variance += row.varianceUsd;
            if (row.isUnattributed == true) {
                unattrCr += row.totalFlexCredits;
                unattrUsd += row.allocatedCostUsd;
            }
        }

        summary.totalActions = hasAnyNonNullActions ? actions : null;
        summary.measuredActionsCostUsd = measuredCostUsd.setScale(2);
        summary.measuredActionRowCount = measuredRowCount;
        summary.unmeasuredActionRowCount = unmeasuredRowCount;
        summary.allocationSource = resolveAggregateAllocationSource(
            hasDloRows,
            hasEstimatedRows,
            hasUnverifiedLegacyRows
        );
        summary.totalEstimatedAttempts = estimatedAttempts > 0 ? estimatedAttempts.setScale(0) : null;
        summary.estimatedFallbackCostUsd = estimatedFallbackUsd.setScale(2);
        summary.totalFlexCredits = credits;
        summary.totalAllocatedCostUsd = usd;
        summary.totalBudgetUsd = budget;
        summary.totalVarianceUsd = variance;
        summary.totalUnattributedCredits = unattrCr.setScale(4);
        summary.totalUnattributedUsd = unattrUsd.setScale(2);
    }

    private static List<FinOps_Invoice_Discrepancy__c> queryDiscrepancyRows(String safePeriod) {
        if (safePeriod != null) {
            return [
                SELECT Id, Name, Audit_Period__c, Discrepancy_Type__c, Severity__c, Status__c,
                       Resource_Api_Name__c, Department_Cost_Center__c, Contracted_Credits__c,
                       Billed_Credits__c, Variance_Credits__c, Disputed_Amount_USD__c,
                       Order_Form_Reference__c, Evidence_Hash__c, Evidence_Summary__c, Detected_At__c
                FROM FinOps_Invoice_Discrepancy__c
                WHERE Audit_Period__c = :safePeriod
                WITH USER_MODE
                ORDER BY Disputed_Amount_USD__c DESC
                LIMIT 200
            ];
        }
        return [
            SELECT Id, Name, Audit_Period__c, Discrepancy_Type__c, Severity__c, Status__c,
                   Resource_Api_Name__c, Department_Cost_Center__c, Contracted_Credits__c,
                   Billed_Credits__c, Variance_Credits__c, Disputed_Amount_USD__c,
                   Order_Form_Reference__c, Evidence_Hash__c, Evidence_Summary__c, Detected_At__c
            FROM FinOps_Invoice_Discrepancy__c
            WITH USER_MODE
            ORDER BY Detected_At__c DESC
            LIMIT 200
        ];
    }

    private static List<FinOps_Chargeback_Snapshot__c> queryChargebackSnapshots(String safePeriod) {
        List<FinOps_Chargeback_Snapshot__c> clean = new List<FinOps_Chargeback_Snapshot__c>();
        if (safePeriod == null || !Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isAccessible()) {
            return clean;
        }
        List<FinOps_Chargeback_Snapshot__c> raw = [
            SELECT Id, Snapshot_Period__c, Department_Cost_Center__c, Business_Unit__c,
                   Bot_Api_Name__c, Total_Actions__c, Measured_Actions_Cost_USD__c,
                   Measured_Action_Rows__c, Unmeasured_Action_Rows__c, Allocation_Source__c,
                   Estimated_Attempt_Count__c, Total_Flex_Credits__c,
                   Allocated_Cost_USD__c, Budget_USD__c, Variance_USD__c,
                   Flex_Model_Projected_Annual_USD__c, Profile_Pricing_Annual_USD__c,
                   AELA_Threshold_Annual_USD__c, Recommended_Contract_Model__c, Focus_Export_Key__c
            FROM FinOps_Chargeback_Snapshot__c
            WHERE Snapshot_Period__c = :safePeriod
            WITH USER_MODE
            ORDER BY Allocated_Cost_USD__c DESC
            LIMIT 500
        ];
        for (SObject sobj : Security.stripInaccessible(AccessType.READABLE, raw).getRecords()) {
            clean.add((FinOps_Chargeback_Snapshot__c) sobj);
        }
        return clean;
    }

    private static FinOpsChargebackRowDto mapChargebackRow(FinOps_Chargeback_Snapshot__c snap) {
        FinOpsChargebackRowDto row = new FinOpsChargebackRowDto();
        row.id = snap.Id;
        row.snapshotPeriod = snap.Snapshot_Period__c;
        row.isUnattributed = CfoChargebackRollupHelper.isUnattributedCostCenter(snap.Department_Cost_Center__c);
        row.departmentCostCenter = row.isUnattributed
            ? CfoChargebackRollupHelper.UNATTRIBUTED_COST_CENTER
            : snap.Department_Cost_Center__c;
        row.businessUnit = snap.Business_Unit__c;
        row.botApiName = snap.Bot_Api_Name__c;
        String resolvedSource = String.isBlank(snap.Allocation_Source__c)
            ? CfoChargebackRollupHelper.SOURCE_UNVERIFIED_LEGACY
            : snap.Allocation_Source__c;
        Boolean isUnconfirmedSource =
            CfoChargebackRollupHelper.SOURCE_ESTIMATED_DECISION_ATTEMPT.equals(resolvedSource)
            || CfoChargebackRollupHelper.SOURCE_UNVERIFIED_LEGACY.equals(resolvedSource);
        row.allocationSource = resolvedSource;
        row.totalActions = isUnconfirmedSource ? null : snap.Total_Actions__c;
        row.measuredActionsCostUsd = isUnconfirmedSource ? 0.00 : snap.Measured_Actions_Cost_USD__c;
        row.measuredActionRows = isUnconfirmedSource
            ? 0
            : (snap.Measured_Action_Rows__c == null ? null : snap.Measured_Action_Rows__c.intValue());
        row.unmeasuredActionRows = snap.Unmeasured_Action_Rows__c == null
            ? (isUnconfirmedSource ? 1 : null)
            : snap.Unmeasured_Action_Rows__c.intValue();
        row.estimatedAttemptCount = snap.Estimated_Attempt_Count__c;
        row.totalFlexCredits = zeroIfNull(snap.Total_Flex_Credits__c);
        row.allocatedCostUsd = zeroIfNull(snap.Allocated_Cost_USD__c);
        row.budgetUsd = zeroIfNull(snap.Budget_USD__c);
        row.varianceUsd = zeroIfNull(snap.Variance_USD__c);
        row.flexAnnualUsd = zeroIfNull(snap.Flex_Model_Projected_Annual_USD__c);
        row.profileAnnualUsd = zeroIfNull(snap.Profile_Pricing_Annual_USD__c);
        row.aelaFloorUsd = zeroIfNull(snap.AELA_Threshold_Annual_USD__c);
        row.recommendedContractModel = snap.Recommended_Contract_Model__c;
        row.focusExportKey = snap.Focus_Export_Key__c;
        return row;
    }

    private static FinOpsInvoiceDiscrepancyDto mapDiscrepancyDto(FinOps_Invoice_Discrepancy__c rec) {
        FinOpsInvoiceDiscrepancyDto dto = new FinOpsInvoiceDiscrepancyDto();
        dto.id = rec.Id;
        dto.name = rec.Name;
        dto.auditPeriod = rec.Audit_Period__c;
        dto.discrepancyType = rec.Discrepancy_Type__c;
        dto.reviewClassification = InvoiceDisputeEvidenceHelper.POTENTIAL_OVERLAP_TYPE.equals(rec.Discrepancy_Type__c)
            ? InvoiceDisputeEvidenceHelper.POTENTIAL_OVERLAP_TYPE
            : 'POSSIBLE_VARIANCE_PENDING_REVIEW';
        dto.severity = rec.Severity__c;
        dto.status = rec.Status__c;
        dto.resourceApiName = rec.Resource_Api_Name__c;
        dto.departmentCostCenter = rec.Department_Cost_Center__c;
        dto.contractedCredits = rec.Contracted_Credits__c;
        dto.billedCredits = rec.Billed_Credits__c;
        dto.varianceCredits = rec.Variance_Credits__c;
        if ('PERIOD_INVOICE_RECONCILIATION'.equals(rec.Resource_Api_Name__c)
            && rec.Evidence_Summary__c != null
            && rec.Evidence_Summary__c.toLowerCase().contains('net unexplained residual')
            && rec.Contracted_Credits__c != null
            && rec.Billed_Credits__c != null
            && rec.Variance_Credits__c != null) {
            Decimal attributedCr = Math.max(
                0,
                rec.Billed_Credits__c - rec.Contracted_Credits__c - rec.Variance_Credits__c
            ).setScale(4);
            dto.attributedRowVarianceCredits = attributedCr;
            dto.adjustedReconciliationBaseCredits = (rec.Contracted_Credits__c + attributedCr).setScale(4);
        }
        dto.disputedAmountUsd = rec.Disputed_Amount_USD__c;
        dto.orderFormReference = rec.Order_Form_Reference__c;
        dto.evidenceHash = rec.Evidence_Hash__c;
        dto.evidenceSummary = rec.Evidence_Summary__c;
        dto.detectedAt = rec.Detected_At__c;
        return dto;
    }

    private static String parseOptionalPeriod(String invoicePeriod) {
        if (String.isNotBlank(invoicePeriod) && Pattern.matches('^\\d{4}-\\d{2}$', invoicePeriod.trim())) {
            return invoicePeriod.trim();
        }
        return null;
    }

    private static String normalizePeriod(String rawPeriod) {
        String parsed = parseOptionalPeriod(rawPeriod);
        return parsed == null ? Datetime.now().formatGmt('yyyy-MM') : parsed;
    }

    private static String resolveAggregateAllocationSource(
        Boolean hasDloRows,
        Boolean hasEstimatedRows,
        Boolean hasUnverifiedLegacyRows
    ) {
        if (hasDloRows && (hasEstimatedRows || hasUnverifiedLegacyRows)) {
            return 'MIXED_DLO_AND_ESTIMATED';
        }
        if (hasEstimatedRows) {
            return CfoChargebackRollupHelper.SOURCE_ESTIMATED_DECISION_ATTEMPT;
        }
        if (hasUnverifiedLegacyRows) {
            return CfoChargebackRollupHelper.SOURCE_UNVERIFIED_LEGACY;
        }
        if (hasDloRows) {
            return CfoChargebackRollupHelper.SOURCE_TELEMETRY_DLO;
        }
        return 'NONE';
    }

    private static Decimal zeroIfNull(Decimal value) {
        return value == null ? 0 : value;
    }

    private static Decimal positiveOrZero(Decimal value) {
        return (value != null && value > 0) ? value : 0;
    }

    private static Integer positiveIntOrOne(Integer value) {
        return (value != null && value > 0) ? value : 1;
    }
}

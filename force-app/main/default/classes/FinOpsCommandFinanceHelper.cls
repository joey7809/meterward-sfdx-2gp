/**
 * @description Internal helper for FinOpsCommandController owning CFO Chargeback Matrix queries,
 *              FOCUS CSV export, forensic invoice discrepancy queries (with literal SOQL null guards),
 *              Dispute Evidence Packet generation, and safe AuraHandledException construction.
 *              Strictly enforces 'with sharing', WITH USER_MODE, and Security.stripInaccessible.
 */
public with sharing class FinOpsCommandFinanceHelper {

    /**
     * @description Builds the monthly CFO Chargeback Matrix and Contract Optimizer summary.
     * @param billingPeriod Target YYYY-MM billing period (defaults to current UTC month).
     * @return ChargebackMatrixSummary with per-department rows, contract comparison, and FOCUS CSV.
     */
    public static FinOpsCommandController.ChargebackMatrixSummary buildChargebackMatrix(String billingPeriod) {
        String safePeriod = normalizePeriod(billingPeriod);
        FinOpsCommandController.ChargebackMatrixSummary summary =
            new FinOpsCommandController.ChargebackMatrixSummary();
        summary.billingPeriod = safePeriod;
        summary.totalActions = 0;
        summary.totalFlexCredits = 0;
        summary.totalAllocatedCostUsd = 0;
        summary.totalBudgetUsd = 0;
        summary.totalVarianceUsd = 0;
        summary.rows = new List<FinOpsCommandController.ChargebackRow>();

        Decimal totalActions = 0;
        Decimal totalFlexCredits = 0;
        Decimal totalAllocatedCostUsd = 0;
        Decimal totalBudgetUsd = 0;
        Decimal totalVarianceUsd = 0;

        List<FinOps_Chargeback_Snapshot__c> cleanSnapshots = queryChargebackSnapshots(safePeriod);
        for (FinOps_Chargeback_Snapshot__c snap : cleanSnapshots) {
            FinOpsCommandController.ChargebackRow row = mapChargebackRow(snap);
            summary.rows.add(row);
            totalActions += zeroIfNull(row.totalActions);
            totalFlexCredits += zeroIfNull(row.totalFlexCredits);
            totalAllocatedCostUsd += zeroIfNull(row.allocatedCostUsd);
            totalBudgetUsd += zeroIfNull(row.budgetUsd);
            totalVarianceUsd += zeroIfNull(row.varianceUsd);
        }

        summary.totalActions = totalActions;
        summary.totalFlexCredits = totalFlexCredits;
        summary.totalAllocatedCostUsd = totalAllocatedCostUsd;
        summary.totalBudgetUsd = totalBudgetUsd;
        summary.totalVarianceUsd = totalVarianceUsd;

        CfoChargebackQueueable.ContractComparison orgComparison =
            CfoChargebackQueueable.evaluateContractModels(
                totalFlexCredits * 12,
                CfoChargebackQueueable.DEFAULT_ESTIMATED_SEATS
            );
        summary.flexPayGoAnnualUsd = orgComparison.flexPayGoAnnualUsd;
        summary.flexCommitAnnualUsd = orgComparison.flexCommitAnnualUsd;
        summary.profilePricingAnnualUsd = orgComparison.profilePricingAnnualUsd;
        summary.aelaThresholdAnnualUsd = orgComparison.aelaThresholdAnnualUsd;
        summary.recommendedContractModel = orgComparison.recommendedModel;
        summary.estimatedAnnualSavingsUsd = orgComparison.estimatedAnnualSavingsUsd;
        summary.focusCsvContent = CfoChargebackQueueable.generateFocusCsv(cleanSnapshots);
        return summary;
    }

    /**
     * @description Exports sanitized FOCUS 1.0 CSV for the specified billing period.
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
        Boolean canWrite = Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isCreateable()
            && Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isUpdateable();
        if (!canWrite) {
            throw newAuraException(
                'Access denied: FinOps Guard Admin permissions required to run chargeback allocation.'
            );
        }
        return normalizePeriod(billingPeriod);
    }

    /**
     * @description Queries forensic invoice discrepancies under USER_MODE with explicit null check
     *              directly enclosing the parameterized SOQL bind for SFGE verification.
     * @param invoicePeriod Optional YYYY-MM audit period filter.
     * @return List of namespace-safe InvoiceDiscrepancyDto records.
     */
    public static List<FinOpsCommandController.InvoiceDiscrepancyDto> fetchInvoiceDiscrepancies(String invoicePeriod) {
        List<FinOpsCommandController.InvoiceDiscrepancyDto> results =
            new List<FinOpsCommandController.InvoiceDiscrepancyDto>();
        if (!Schema.sObjectType.FinOps_Invoice_Discrepancy__c.isAccessible()) {
            return results;
        }

        String safePeriod = null;
        if (String.isNotBlank(invoicePeriod)) {
            String candidate = invoicePeriod.trim();
            if (Pattern.matches('^\\d{4}-\\d{2}$', candidate)) {
                safePeriod = candidate;
            }
        }

        List<FinOps_Invoice_Discrepancy__c> rawRows;
        if (safePeriod != null) {
            rawRows = [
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
        } else {
            rawRows = [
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

        SObjectAccessDecision readDecision = Security.stripInaccessible(AccessType.READABLE, rawRows);
        for (SObject sobj : readDecision.getRecords()) {
            results.add(mapDiscrepancyDto((FinOps_Invoice_Discrepancy__c) sobj));
        }
        return results;
    }

    /**
     * @description Builds a tamper-evident Forensic Dispute Evidence Packet for selected discrepancies.
     * @param discrepancyIds List of FinOps_Invoice_Discrepancy__c record Ids.
     * @param orderFormRef   Customer Order Form reference string.
     * @param telemetry      DigitalWalletTelemetryService instance.
     * @return DisputePacketResult ready for display or export in LWC.
     */
    public static FinOpsCommandController.DisputePacketResult buildDisputeEvidencePacket(
        List<Id> discrepancyIds,
        String orderFormRef,
        DigitalWalletTelemetryService telemetry
    ) {
        if (discrepancyIds == null || discrepancyIds.isEmpty()) {
            throw newAuraException('Select at least one billing discrepancy to generate a Dispute Packet.');
        }

        InvoiceDisputeAuditService auditSvc = new InvoiceDisputeAuditService(telemetry);
        InvoiceDisputeAuditService.DisputeEvidencePacket packet =
            auditSvc.generateDisputeEvidencePacket(discrepancyIds, orderFormRef);

        FinOpsCommandController.DisputePacketResult result = new FinOpsCommandController.DisputePacketResult();
        result.packetId = packet.packetId;
        result.orderFormRef = packet.orderFormRef;
        result.generatedAt = packet.generatedAt;
        result.discrepancyCount = packet.discrepancyCount;
        result.totalDisputedUsd = packet.totalDisputedUsd;
        result.combinedEvidenceHash = packet.combinedEvidenceHash;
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

    private static List<FinOps_Chargeback_Snapshot__c> queryChargebackSnapshots(String safePeriod) {
        List<FinOps_Chargeback_Snapshot__c> clean = new List<FinOps_Chargeback_Snapshot__c>();
        Boolean canRead = Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isAccessible();
        if (safePeriod == null || !canRead) {
            return clean;
        }
        List<FinOps_Chargeback_Snapshot__c> raw = [
            SELECT Id, Snapshot_Period__c, Department_Cost_Center__c, Business_Unit__c,
                   Bot_Api_Name__c, Total_Actions__c, Total_Flex_Credits__c,
                   Allocated_Cost_USD__c, Budget_USD__c, Variance_USD__c,
                   Flex_Model_Projected_Annual_USD__c, Profile_Pricing_Annual_USD__c,
                   AELA_Threshold_Annual_USD__c, Recommended_Contract_Model__c, Focus_Export_Key__c
            FROM FinOps_Chargeback_Snapshot__c
            WHERE Snapshot_Period__c = :safePeriod
            WITH USER_MODE
            ORDER BY Allocated_Cost_USD__c DESC
            LIMIT 500
        ];
        SObjectAccessDecision readDecision = Security.stripInaccessible(AccessType.READABLE, raw);
        for (SObject sobj : readDecision.getRecords()) {
            clean.add((FinOps_Chargeback_Snapshot__c) sobj);
        }
        return clean;
    }

    private static FinOpsCommandController.ChargebackRow mapChargebackRow(FinOps_Chargeback_Snapshot__c snap) {
        FinOpsCommandController.ChargebackRow row = new FinOpsCommandController.ChargebackRow();
        row.id = snap.Id;
        row.snapshotPeriod = snap.Snapshot_Period__c;
        row.departmentCostCenter = snap.Department_Cost_Center__c;
        row.businessUnit = snap.Business_Unit__c;
        row.botApiName = snap.Bot_Api_Name__c;
        row.totalActions = zeroIfNull(snap.Total_Actions__c);
        row.totalFlexCredits = zeroIfNull(snap.Total_Flex_Credits__c);
        row.allocatedCostUsd = zeroIfNull(snap.Allocated_Cost_USD__c);
        row.budgetUsd = zeroIfNull(snap.Budget_USD__c);
        row.varianceUsd = zeroIfNull(snap.Variance_USD__c);
        row.recommendedContractModel = snap.Recommended_Contract_Model__c;
        row.focusExportKey = snap.Focus_Export_Key__c;
        return row;
    }

    private static FinOpsCommandController.InvoiceDiscrepancyDto mapDiscrepancyDto(FinOps_Invoice_Discrepancy__c rec) {
        FinOpsCommandController.InvoiceDiscrepancyDto dto = new FinOpsCommandController.InvoiceDiscrepancyDto();
        dto.id = rec.Id;
        dto.name = rec.Name;
        dto.auditPeriod = rec.Audit_Period__c;
        dto.discrepancyType = rec.Discrepancy_Type__c;
        dto.severity = rec.Severity__c;
        dto.status = rec.Status__c;
        dto.resourceApiName = rec.Resource_Api_Name__c;
        dto.departmentCostCenter = rec.Department_Cost_Center__c;
        dto.contractedCredits = rec.Contracted_Credits__c;
        dto.billedCredits = rec.Billed_Credits__c;
        dto.varianceCredits = rec.Variance_Credits__c;
        dto.disputedAmountUsd = rec.Disputed_Amount_USD__c;
        dto.orderFormReference = rec.Order_Form_Reference__c;
        dto.evidenceHash = rec.Evidence_Hash__c;
        dto.evidenceSummary = rec.Evidence_Summary__c;
        dto.detectedAt = rec.Detected_At__c;
        return dto;
    }

    private static String normalizePeriod(String rawPeriod) {
        Boolean validPeriod = String.isNotBlank(rawPeriod) && Pattern.matches('^\\d{4}-\\d{2}$', rawPeriod.trim());
        return validPeriod ? rawPeriod.trim() : Datetime.now().formatGmt('yyyy-MM');
    }

    private static Decimal zeroIfNull(Decimal value) {
        return value == null ? 0 : value;
    }
}

/**
 * @description Evidence assembly and CXI double-billing correlation helper for
 *              InvoiceDisputeAuditService. Produces SHA-256 tamper-evident digests,
 *              FinOps_Invoice_Discrepancy__c records, and formatted DisputeEvidencePacket
 *              briefs under strict with sharing.
 */
public with sharing class InvoiceDisputeEvidenceHelper {

    private static final Pattern CXI_CATEGORY_PATTERN = Pattern.compile('CXI|DATA360|DATA_CLOUD');
    private static final Pattern AGENTFORCE_CATEGORY_PATTERN = Pattern.compile('AGENTFORCE|FLEX');

    /**
     * @description Parameter object capturing fields required to create a FinOps_Invoice_Discrepancy__c record.
     */
    public class DiscrepancyInput {
        public String auditPeriod;
        public String discrepancyType;
        public String severity;
        public String resourceName;
        public String costCenter;
        public Decimal contractedCredits;
        public Decimal billedCredits;
        public Decimal varianceCredits;
        public Decimal disputedUsd;
        public String orderFormRef;
        public String summary;
        public Datetime detectedAt;
    }

    /**
     * @description Parameter object capturing canonical fields for SHA-256 evidence digest generation.
     */
    public class EvidenceHashInput {
        public String period;
        public String discrepancyType;
        public String resource;
        public Decimal varianceCredits;
        public Decimal disputedUsd;
    }

    private class CxiGroupSummary {
        public Boolean hasCxiMeter = false;
        public Boolean hasAgentforceMeter = false;
        public Decimal duplicateCredits = 0;
        public Decimal totalCredits = 0;
        public String resourceName;
        public String costCenter;
    }

    private class PacketAccumulator {
        public Decimal totalDisputedUsd = 0;
        public List<String> hashInputs = new List<String>();
        public List<String> mdLines = new List<String>();
        public List<Map<String, Object>> jsonRows = new List<Map<String, Object>>();
    }

    /**
     * @description Inspects correlation windows to detect CXI / Data 360 and Agentforce double billing.
     * @param ctx Active row evaluation context containing correlation buckets and target discrepancy list.
     */
    public static void evaluateCxiDoubleBilling(InvoiceDisputeAuditHelper.RowEvaluationContext ctx) {
        for (String corrKey : ctx.byCorrelationKey.keySet()) {
            List<DigitalWalletTelemetryService.TelemetryUsageRow> grouped = ctx.byCorrelationKey.get(corrKey);
            if (grouped.size() >= 2) {
                evaluateCxiGroup(corrKey, grouped, ctx);
            }
        }
    }

    /**
     * @description Builds a FinOps_Invoice_Discrepancy__c record with a SHA-256 tamper-evident hash.
     * @param input Structured discrepancy parameters.
     * @return Populated FinOps_Invoice_Discrepancy__c record.
     */
    public static FinOps_Invoice_Discrepancy__c buildDiscrepancyRecord(DiscrepancyInput input) {
        String safeResource = String.isBlank(input.resourceName) ? 'UNKNOWN_RESOURCE' : input.resourceName.left(120);
        EvidenceHashInput hashInput = new EvidenceHashInput();
        hashInput.period = input.auditPeriod;
        hashInput.discrepancyType = input.discrepancyType;
        hashInput.resource = safeResource;
        hashInput.varianceCredits = input.varianceCredits;
        hashInput.disputedUsd = input.disputedUsd;

        return new FinOps_Invoice_Discrepancy__c(
            Audit_Period__c = input.auditPeriod,
            Discrepancy_Type__c = input.discrepancyType,
            Severity__c = input.severity,
            Status__c = 'DETECTED',
            Resource_Api_Name__c = safeResource,
            Department_Cost_Center__c = String.isBlank(input.costCenter) ? 'UNASSIGNED' : input.costCenter.left(80),
            Contracted_Credits__c = input.contractedCredits,
            Billed_Credits__c = input.billedCredits,
            Variance_Credits__c = input.varianceCredits,
            Disputed_Amount_USD__c = input.disputedUsd,
            Order_Form_Reference__c = String.isBlank(input.orderFormRef) ? 'OF-DEFAULT-2026' : input.orderFormRef.left(80),
            Evidence_Hash__c = computeEvidenceHash(hashInput),
            Evidence_Summary__c = input.summary,
            Detected_At__c = input.detectedAt
        );
    }

    /**
     * @description Computes a deterministic SHA-256 hex digest over canonical discrepancy fields.
     * @param input Canonical hash parameters.
     * @return 64-character lowercase hexadecimal SHA-256 digest.
     */
    public static String computeEvidenceHash(EvidenceHashInput input) {
        String canonical = safeText(input.period)
            + '|' + safeText(input.discrepancyType)
            + '|' + safeText(input.resource)
            + '|' + String.valueOf(input.varianceCredits)
            + '|' + String.valueOf(input.disputedUsd);
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(canonical)));
    }

    /**
     * @description Assembles a formatted Forensic Dispute Evidence Packet from readable discrepancies.
     * @param readableRecords FLS-stripped FinOps_Invoice_Discrepancy__c records.
     * @param orderFormRef    Optional Order Form reference override.
     * @return Populated InvoiceDisputeAuditService.DisputeEvidencePacket.
     */
    public static InvoiceDisputeAuditService.DisputeEvidencePacket assembleDisputePacket(
        List<FinOps_Invoice_Discrepancy__c> readableRecords,
        String orderFormRef
    ) {
        String resolvedOrderRef = String.isNotBlank(orderFormRef) ? orderFormRef.trim() : 'OF-CONTRACT-REF';
        Datetime generatedAt = Datetime.now();
        String generatedIso = generatedAt.formatGmt('yyyy-MM-dd\'T\'HH:mm:ss\'Z\'');
        PacketAccumulator acc = new PacketAccumulator();
        acc.mdLines.addAll(new List<String>{
            '# Forensic Billing Dispute Evidence Package',
            '- **Order Form Reference:** ' + resolvedOrderRef,
            '- **Generated (UTC):** ' + generatedIso,
            '- **Org Id:** ' + UserInfo.getOrganizationId(),
            '- **Telemetry Source:** TenantEnrichedUsageEvent__dll (Zero-Egress On-Platform Reconciliation)',
            '',
            '| Discrepancy # | Period | Type | Resource | Variance Credits | Disputed USD | Evidence SHA-256 |',
            '| :--- | :--- | :--- | :--- | ---: | ---: | :--- |'
        });

        for (FinOps_Invoice_Discrepancy__c rec : readableRecords) {
            appendPacketRow(rec, acc);
        }

        String combinedHash = EncodingUtil.convertToHex(
            Crypto.generateDigest('SHA-256', Blob.valueOf(resolvedOrderRef + '|' + String.join(acc.hashInputs, '|')))
        );
        String packetId = 'DSP-' + combinedHash.substring(0, 12).toUpperCase();
        acc.mdLines.addAll(new List<String>{
            '',
            '## Summary Totals',
            '- **Packet Id:** `' + packetId + '`',
            '- **Total Discrepancies:** ' + readableRecords.size(),
            '- **Total Disputed Credit Memo Requested:** USD ' + acc.totalDisputedUsd.setScale(2),
            '- **Combined Tamper-Evident SHA-256 Digest:** `' + combinedHash + '`'
        });

        InvoiceDisputeAuditService.DisputeEvidencePacket packet =
            new InvoiceDisputeAuditService.DisputeEvidencePacket();
        packet.packetId = packetId;
        packet.orderFormRef = resolvedOrderRef;
        packet.generatedAt = generatedAt;
        packet.discrepancyCount = readableRecords.size();
        packet.totalDisputedUsd = acc.totalDisputedUsd.setScale(2);
        packet.combinedEvidenceHash = combinedHash;
        packet.markdownReport = String.join(acc.mdLines, '\n');
        packet.jsonPayload = serializePacketPayload(packet, generatedIso, acc.jsonRows);
        return packet;
    }

    private static String serializePacketPayload(
        InvoiceDisputeAuditService.DisputeEvidencePacket packet,
        String generatedIso,
        List<Map<String, Object>> jsonRows
    ) {
        return JSON.serializePretty(new Map<String, Object>{
            'packetId' => packet.packetId,
            'orderFormReference' => packet.orderFormRef,
            'organizationId' => UserInfo.getOrganizationId(),
            'generatedAtUtc' => generatedIso,
            'totalDisputedUsd' => packet.totalDisputedUsd,
            'combinedEvidenceHash' => packet.combinedEvidenceHash,
            'discrepancies' => jsonRows
        });
    }

    private static void evaluateCxiGroup(
        String corrKey,
        List<DigitalWalletTelemetryService.TelemetryUsageRow> grouped,
        InvoiceDisputeAuditHelper.RowEvaluationContext ctx
    ) {
        CxiGroupSummary summary = new CxiGroupSummary();
        for (DigitalWalletTelemetryService.TelemetryUsageRow gRow : grouped) {
            accumulateCxiRow(summary, gRow);
        }
        if (!summary.hasCxiMeter || !summary.hasAgentforceMeter || summary.duplicateCredits <= 0) {
            return;
        }
        Decimal disputedUsd = (summary.duplicateCredits * ctx.rates.usdPerCredit).setScale(2);
        DiscrepancyInput input = new DiscrepancyInput();
        input.auditPeriod = ctx.auditPeriod;
        input.discrepancyType = 'CXI_DOUBLE_BILLING';
        input.severity = 'CRITICAL';
        input.resourceName = summary.resourceName;
        input.costCenter = summary.costCenter;
        input.contractedCredits = (summary.totalCredits - summary.duplicateCredits).setScale(4);
        input.billedCredits = summary.totalCredits.setScale(4);
        input.varianceCredits = summary.duplicateCredits.setScale(4);
        input.disputedUsd = disputedUsd;
        input.orderFormRef = ctx.rates.orderFormReference;
        input.summary = 'Double-billing detected on CorrelationKey ' + corrKey
            + ': CXI/Data 360 meter (' + summary.duplicateCredits.setScale(0)
            + ' credits) billed concurrently with bundled Agentforce Flex meter.';
        input.detectedAt = ctx.detectedAt;
        ctx.discrepancies.add(buildDiscrepancyRecord(input));
    }

    private static void accumulateCxiRow(
        CxiGroupSummary summary,
        DigitalWalletTelemetryService.TelemetryUsageRow gRow
    ) {
        String cat = safeText(gRow.usageCategory).toUpperCase();
        Decimal rowCredits = gRow.creditsConsumed == null ? 0 : gRow.creditsConsumed;
        summary.totalCredits += rowCredits;
        if (CXI_CATEGORY_PATTERN.matcher(cat).find()) {
            summary.hasCxiMeter = true;
            summary.duplicateCredits += rowCredits;
        } else if (AGENTFORCE_CATEGORY_PATTERN.matcher(cat).find()) {
            summary.hasAgentforceMeter = true;
        }
        if (summary.resourceName == null && String.isNotBlank(gRow.resourceApiName)) {
            summary.resourceName = gRow.resourceApiName;
        }
        if (summary.costCenter == null && String.isNotBlank(gRow.departmentCostCenter)) {
            summary.costCenter = gRow.departmentCostCenter;
        }
    }

    private static void appendPacketRow(FinOps_Invoice_Discrepancy__c rec, PacketAccumulator acc) {
        Decimal amount = rec.Disputed_Amount_USD__c == null ? 0 : rec.Disputed_Amount_USD__c;
        acc.totalDisputedUsd += amount;
        String hashVal = rec.Evidence_Hash__c;
        if (String.isBlank(hashVal)) {
            EvidenceHashInput hashInput = new EvidenceHashInput();
            hashInput.period = rec.Audit_Period__c;
            hashInput.discrepancyType = rec.Discrepancy_Type__c;
            hashInput.resource = rec.Resource_Api_Name__c;
            hashInput.varianceCredits = rec.Variance_Credits__c;
            hashInput.disputedUsd = amount;
            hashVal = computeEvidenceHash(hashInput);
        }
        acc.hashInputs.add(hashVal);

        String varianceLabel = rec.Variance_Credits__c == null
            ? '0'
            : String.valueOf(rec.Variance_Credits__c.setScale(2));
        acc.mdLines.add(
            '| ' + safeText(rec.Name)
            + ' | ' + safeText(rec.Audit_Period__c)
            + ' | ' + safeText(rec.Discrepancy_Type__c)
            + ' | ' + safeText(rec.Resource_Api_Name__c)
            + ' | ' + varianceLabel
            + ' | USD ' + amount.setScale(2)
            + ' | `' + hashVal.left(16) + '...` |'
        );

        acc.jsonRows.add(new Map<String, Object>{
            'recordNumber' => rec.Name,
            'auditPeriod' => rec.Audit_Period__c,
            'discrepancyType' => rec.Discrepancy_Type__c,
            'severity' => rec.Severity__c,
            'resourceApiName' => rec.Resource_Api_Name__c,
            'departmentCostCenter' => rec.Department_Cost_Center__c,
            'contractedCredits' => rec.Contracted_Credits__c,
            'billedCredits' => rec.Billed_Credits__c,
            'varianceCredits' => rec.Variance_Credits__c,
            'disputedAmountUsd' => amount,
            'evidenceHash' => hashVal,
            'evidenceSummary' => rec.Evidence_Summary__c
        });
    }

    private static String safeText(String val) {
        return String.isBlank(val) ? '' : val;
    }
}

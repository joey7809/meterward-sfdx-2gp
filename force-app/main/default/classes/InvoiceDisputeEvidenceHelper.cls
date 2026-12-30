/**
 * @description Evidence assembly and CXI / Agentforce co-occurrence review helper for
 *              InvoiceDisputeAuditService. Classifies CXI + Agentforce co-occurrence honestly as
 *              POTENTIAL_OVERLAP_NEEDS_REVIEW (never asserting double billing as proven), computes
 *              SHA-256 Payload Integrity Digests over full canonical evidence payloads (rule version
 *              v2.5.1, actor Id, UTC timestamp, source record IDs/counts, sorted line items), and
 *              labels digests as export consistency checks only (MW-20).
 */
public with sharing class InvoiceDisputeEvidenceHelper {

    public static final String RECONCILIATION_RULE_VERSION = 'v2.5.1';
    public static final String POTENTIAL_OVERLAP_TYPE = 'POTENTIAL_OVERLAP_NEEDS_REVIEW';
    public static final String INTEGRITY_DIGEST_LABEL =
        'Payload Integrity Digest (SHA-256) — Verifies Export Consistency Only, Not Billing Authenticity';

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
        public List<String> sourceRecordIds;
    }

    /**
     * @description Full canonical parameter object for SHA-256 payload integrity digest generation.
     */
    public class EvidenceHashInput {
        public String ruleVersion;
        public String orgId;
        public String actorUserId;
        public String capturedAtUtc;
        public String period;
        public String discrepancyType;
        public String resource;
        public String costCenter;
        public String orderFormRef;
        public Decimal contractedCredits;
        public Decimal billedCredits;
        public Decimal varianceCredits;
        public Decimal disputedUsd;
        public List<String> sourceRecordIds;
        public String summary;
    }

    private class CxiGroupSummary {
        public Boolean hasCxiMeter = false;
        public Boolean hasAgentforceMeter = false;
        public Decimal overlapCredits = 0;
        public Decimal totalCredits = 0;
        public String resourceName;
        public String costCenter;
        public List<String> sourceKeys = new List<String>();
    }

    private class PacketAccumulator {
        public Decimal totalDisputedUsd = 0;
        public Integer quantifiedCount = 0;
        public Integer unquantifiedCount = 0;
        public Integer separatedControlTotalCount = 0;
        public Decimal separatedControlTotalReferenceUsd = 0;
        public Set<String> rowDetailPeriods = new Set<String>();
        public List<String> sourceRecordIds = new List<String>();
        public List<String> canonicalLineTokens = new List<String>();
        public List<String> mdLines = new List<String>();
        public List<Map<String, Object>> jsonRows = new List<Map<String, Object>>();
    }

    /**
     * @description Inspects correlation windows to flag CXI / Data 360 and Agentforce co-occurrence
     *              for human review as POTENTIAL_OVERLAP_NEEDS_REVIEW (never proven double billing).
     * @param ctx Active row evaluation context containing correlation buckets and target discrepancy list.
     */
    public static void evaluateCxiPotentialOverlap(InvoiceDisputeAuditHelper.RowEvaluationContext ctx) {
        for (String corrKey : ctx.byCorrelationKey.keySet()) {
            List<DigitalWalletTelemetryService.TelemetryUsageRow> grouped = ctx.byCorrelationKey.get(corrKey);
            if (grouped.size() >= 2) {
                evaluateCxiGroup(corrKey, grouped, ctx);
            }
        }
    }

    /**
     * @description Builds a FinOps_Invoice_Discrepancy__c record with a full canonical SHA-256 digest.
     * @param input Structured discrepancy parameters.
     * @return Populated FinOps_Invoice_Discrepancy__c record.
     */
    public static FinOps_Invoice_Discrepancy__c buildDiscrepancyRecord(DiscrepancyInput input) {
        String safeResource = defaultText(input.resourceName, 'UNKNOWN_RESOURCE').left(120);
        String safeCostCenter = defaultText(input.costCenter, 'UNATTRIBUTED').left(80);
        String safeOrderForm = defaultText(input.orderFormRef, 'OF-DEFAULT-2026').left(80);
        Datetime effectiveDetected = input.detectedAt == null ? Datetime.now() : input.detectedAt;

        EvidenceHashInput hashInput = new EvidenceHashInput();
        hashInput.ruleVersion = RECONCILIATION_RULE_VERSION;
        hashInput.orgId = UserInfo.getOrganizationId();
        hashInput.actorUserId = UserInfo.getUserId();
        hashInput.capturedAtUtc = effectiveDetected.formatGmt('yyyy-MM-dd\'T\'HH:mm:ss\'Z\'');
        hashInput.period = input.auditPeriod;
        hashInput.discrepancyType = input.discrepancyType;
        hashInput.resource = safeResource;
        hashInput.costCenter = safeCostCenter;
        hashInput.orderFormRef = safeOrderForm;
        hashInput.contractedCredits = input.contractedCredits;
        hashInput.billedCredits = input.billedCredits;
        hashInput.varianceCredits = input.varianceCredits;
        hashInput.disputedUsd = input.disputedUsd;
        hashInput.sourceRecordIds = input.sourceRecordIds;
        hashInput.summary = input.summary;

        return new FinOps_Invoice_Discrepancy__c(
            Audit_Period__c = input.auditPeriod,
            Discrepancy_Type__c = input.discrepancyType,
            Severity__c = input.severity,
            Status__c = 'DETECTED',
            Resource_Api_Name__c = safeResource,
            Department_Cost_Center__c = safeCostCenter,
            Contracted_Credits__c = input.contractedCredits,
            Billed_Credits__c = input.billedCredits,
            Variance_Credits__c = input.varianceCredits,
            Disputed_Amount_USD__c = input.disputedUsd,
            Order_Form_Reference__c = safeOrderForm,
            Evidence_Hash__c = computeEvidenceHash(hashInput),
            Evidence_Summary__c = input.summary,
            Detected_At__c = effectiveDetected
        );
    }

    /**
     * @description Computes a deterministic SHA-256 hex digest over the full canonical finding payload
     *              (rule version, org Id, actor Id, UTC timestamp, sorted source keys, and metrics).
     * @param input Canonical hash parameters.
     * @return 64-character lowercase hexadecimal SHA-256 digest.
     */
    public static String computeEvidenceHash(EvidenceHashInput input) {
        List<String> sortedSources = new List<String>();
        if (input.sourceRecordIds != null) {
            sortedSources.addAll(input.sourceRecordIds);
            sortedSources.sort();
        }
        String canonical = String.join(new List<String>{
            defaultText(input.ruleVersion, RECONCILIATION_RULE_VERSION),
            defaultText(input.orgId, UserInfo.getOrganizationId()),
            defaultText(input.actorUserId, UserInfo.getUserId()),
            defaultText(input.capturedAtUtc, ''),
            String.valueOf(sortedSources.size()),
            String.join(sortedSources, ';'),
            defaultText(input.period, ''),
            defaultText(input.discrepancyType, ''),
            defaultText(input.resource, ''),
            defaultText(input.costCenter, ''),
            defaultText(input.orderFormRef, ''),
            String.valueOf(input.contractedCredits),
            String.valueOf(input.billedCredits),
            String.valueOf(input.varianceCredits),
            String.valueOf(input.disputedUsd),
            defaultText(input.summary, '')
        }, '|');
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(canonical)));
    }

    /**
     * @description Assembles a canonical Invoice Review & Evidence Packet from readable discrepancies,
     *              computing SHA-256 over the full canonical packet (rule version v2.5.1, actor Id,
     *              UTC timestamp, source record IDs & count, and deterministically sorted line items).
     * @param readableRecords FLS-stripped FinOps_Invoice_Discrepancy__c records.
     * @param orderFormRef    Optional Order Form reference override.
     * @return Populated InvoiceDisputeAuditService.DisputeEvidencePacket.
     */
    public static InvoiceDisputeAuditService.DisputeEvidencePacket assembleDisputePacket(
        List<FinOps_Invoice_Discrepancy__c> readableRecords,
        String orderFormRef
    ) {
        String resolvedOrderRef = defaultText(orderFormRef, 'OF-CONTRACT-REF');
        Datetime generatedAt = Datetime.now();
        String generatedIso = generatedAt.formatGmt('yyyy-MM-dd\'T\'HH:mm:ss\'Z\'');
        List<FinOps_Invoice_Discrepancy__c> sortedRecords = sortDiscrepanciesDeterministically(readableRecords);

        PacketAccumulator acc = new PacketAccumulator();
        acc.rowDetailPeriods = collectRowDetailPeriods(sortedRecords);
        appendPacketHeader(acc, resolvedOrderRef, generatedIso);
        for (FinOps_Invoice_Discrepancy__c rec : sortedRecords) {
            appendPacketRow(rec, acc);
        }

        acc.sourceRecordIds.sort();
        acc.canonicalLineTokens.sort();
        String combinedHash = computeCanonicalPacketDigest(resolvedOrderRef, generatedIso, acc);
        String packetId = 'REV-' + combinedHash.substring(0, 12).toUpperCase();
        appendPacketFooter(acc, packetId, combinedHash);

        InvoiceDisputeAuditService.DisputeEvidencePacket packet =
            new InvoiceDisputeAuditService.DisputeEvidencePacket();
        packet.packetId = packetId;
        packet.orderFormRef = resolvedOrderRef;
        packet.generatedAt = generatedAt;
        packet.discrepancyCount = sortedRecords.size();
        packet.quantifiedCount = acc.quantifiedCount;
        packet.unquantifiedCount = acc.unquantifiedCount;
        packet.totalDisputedUsd = (acc.quantifiedCount == 0 && acc.unquantifiedCount > 0)
            ? null
            : acc.totalDisputedUsd.setScale(2);
        packet.combinedEvidenceHash = combinedHash;
        packet.hashIntegrityLabel = INTEGRITY_DIGEST_LABEL;
        packet.ruleVersion = RECONCILIATION_RULE_VERSION;
        packet.markdownReport = String.join(acc.mdLines, '\n');
        packet.jsonPayload = serializePacketPayload(packet, generatedIso, acc);
        return packet;
    }

    private static void appendPacketHeader(PacketAccumulator acc, String resolvedOrderRef, String generatedIso) {
        acc.mdLines.addAll(new List<String>{
            '# Invoice Variance Review & Evidence Package (Pending Human Review)',
            '- **Review Posture:** Possible variances pending human finance verification — does not establish vendor billing error without invoice reconciliation.',
            '- **Reconciliation Rule Version:** ' + RECONCILIATION_RULE_VERSION,
            '- **Order Form Reference:** ' + resolvedOrderRef,
            '- **Generated (UTC):** ' + generatedIso,
            '- **Actor User Id:** ' + UserInfo.getUserId(),
            '- **Org Id:** ' + UserInfo.getOrganizationId(),
            '- **Digest Scope:** ' + INTEGRITY_DIGEST_LABEL,
            '',
            '| Discrepancy # | Period | Classification | Resource | Variance Credits | Variance USD | Record Digest |',
            '| :--- | :--- | :--- | :--- | ---: | ---: | :--- |'
        });
    }

    private static void appendPacketFooter(PacketAccumulator acc, String packetId, String combinedHash) {
        String totalLine;
        if (acc.quantifiedCount == 0 && acc.unquantifiedCount > 0) {
            totalLine = '- **Total Estimated Variance Pending Review:** N/A (Unquantified — '
                + acc.unquantifiedCount + ' item(s) pending evidence)';
        } else if (acc.unquantifiedCount > 0) {
            totalLine = '- **Quantified Subtotal Pending Review (Partial):** USD '
                + acc.totalDisputedUsd.setScale(2) + ' (excludes ' + acc.unquantifiedCount
                + ' unquantified item(s) pending evidence)';
        } else {
            totalLine = '- **Total Estimated Variance Pending Review:** USD ' + acc.totalDisputedUsd.setScale(2);
        }
        String controlNote = acc.separatedControlTotalCount > 0
            ? ' | Separated Un-Netted Control Totals: ' + acc.separatedControlTotalCount
              + ' (reference USD ' + acc.separatedControlTotalReferenceUsd.setScale(2)
              + ' — excluded from additive row subtotal to prevent double-counting)'
            : '';
        acc.mdLines.addAll(new List<String>{
            '',
            '## Summary Totals (Pending Human Sign-Off)',
            '- **Packet Id:** `' + packetId + '`',
            '- **Source Record Count:** ' + acc.sourceRecordIds.size()
                + ' (Quantified: ' + acc.quantifiedCount + ' | Unquantified Pending Evidence: '
                + acc.unquantifiedCount + controlNote + ')',
            '- **Source Record IDs:** ' + String.join(acc.sourceRecordIds, ', '),
            totalLine,
            '- **' + INTEGRITY_DIGEST_LABEL + ':** `' + combinedHash + '`'
        });
    }

    private static String computeCanonicalPacketDigest(String orderFormRef, String generatedIso, PacketAccumulator acc) {
        String totalCanonical = (acc.quantifiedCount == 0 && acc.unquantifiedCount > 0)
            ? 'UNQUANTIFIED'
            : String.valueOf(acc.totalDisputedUsd.setScale(2));
        String canonicalPacket = String.join(new List<String>{
            RECONCILIATION_RULE_VERSION,
            UserInfo.getOrganizationId(),
            UserInfo.getUserId(),
            generatedIso,
            orderFormRef,
            String.valueOf(acc.sourceRecordIds.size()),
            String.valueOf(acc.quantifiedCount),
            String.valueOf(acc.unquantifiedCount),
            String.join(acc.sourceRecordIds, ';'),
            totalCanonical,
            String.join(acc.canonicalLineTokens, '\n')
        }, '|');
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(canonicalPacket)));
    }

    private static String serializePacketPayload(
        InvoiceDisputeAuditService.DisputeEvidencePacket packet,
        String generatedIso,
        PacketAccumulator acc
    ) {
        return JSON.serializePretty(new Map<String, Object>{
            'packetId' => packet.packetId,
            'ruleVersion' => RECONCILIATION_RULE_VERSION,
            'reviewPosture' => 'POSSIBLE_VARIANCE_PENDING_HUMAN_REVIEW',
            'hashIntegrityLabel' => INTEGRITY_DIGEST_LABEL,
            'orderFormReference' => packet.orderFormRef,
            'organizationId' => UserInfo.getOrganizationId(),
            'actorUserId' => UserInfo.getUserId(),
            'generatedAtUtc' => generatedIso,
            'sourceRecordCount' => acc.sourceRecordIds.size(),
            'quantifiedCount' => acc.quantifiedCount,
            'unquantifiedCount' => acc.unquantifiedCount,
            'separatedControlTotalCount' => acc.separatedControlTotalCount,
            'separatedControlTotalReferenceUsd' => acc.separatedControlTotalReferenceUsd.setScale(2),
            'isPartialSubtotal' => (acc.quantifiedCount > 0 && acc.unquantifiedCount > 0),
            'sourceRecordIds' => acc.sourceRecordIds,
            'totalDisputedUsd' => packet.totalDisputedUsd,
            'combinedEvidenceHash' => packet.combinedEvidenceHash,
            'discrepancies' => acc.jsonRows
        });
    }

    private static List<FinOps_Invoice_Discrepancy__c> sortDiscrepanciesDeterministically(
        List<FinOps_Invoice_Discrepancy__c> records
    ) {
        Map<String, FinOps_Invoice_Discrepancy__c> keyed = new Map<String, FinOps_Invoice_Discrepancy__c>();
        List<String> keys = new List<String>();
        Integer idx = 0;
        for (FinOps_Invoice_Discrepancy__c rec : records) {
            String sortKey = defaultText(rec.Audit_Period__c, '') + '|' + defaultText(rec.Discrepancy_Type__c, '')
                + '|' + defaultText(rec.Resource_Api_Name__c, '') + '|' + String.valueOf(rec.Id) + '|' + idx;
            keyed.put(sortKey, rec);
            keys.add(sortKey);
            idx += 1;
        }
        keys.sort();
        List<FinOps_Invoice_Discrepancy__c> ordered = new List<FinOps_Invoice_Discrepancy__c>();
        for (String key : keys) {
            ordered.add(keyed.get(key));
        }
        return ordered;
    }

    private static void evaluateCxiGroup(
        String corrKey,
        List<DigitalWalletTelemetryService.TelemetryUsageRow> grouped,
        InvoiceDisputeAuditHelper.RowEvaluationContext ctx
    ) {
        CxiGroupSummary summary = new CxiGroupSummary();
        for (DigitalWalletTelemetryService.TelemetryUsageRow gRow : grouped) {
            accumulateCxiRow(summary, gRow, corrKey);
        }
        if (!summary.hasCxiMeter || !summary.hasAgentforceMeter || summary.overlapCredits <= 0) {
            return;
        }
        DiscrepancyInput input = new DiscrepancyInput();
        input.auditPeriod = ctx.auditPeriod;
        input.discrepancyType = POTENTIAL_OVERLAP_TYPE;
        input.severity = 'HIGH';
        input.resourceName = summary.resourceName;
        input.costCenter = summary.costCenter;
        input.contractedCredits = (summary.totalCredits - summary.overlapCredits).setScale(4);
        input.billedCredits = summary.totalCredits.setScale(4);
        input.varianceCredits = summary.overlapCredits.setScale(4);
        input.disputedUsd = (summary.overlapCredits * ctx.rates.usdPerCredit).setScale(2);
        input.orderFormRef = ctx.rates.orderFormReference;
        input.sourceRecordIds = summary.sourceKeys;
        input.summary = 'Possible variance pending human review — co-occurrence does not establish double billing. '
            + 'CorrelationKey ' + corrKey + ': CXI/Data 360 meter (' + summary.overlapCredits.setScale(0)
            + ' credits) co-occurred with Agentforce Flex meter. Verify contract bundling and invoice lines.';
        input.detectedAt = ctx.detectedAt;
        ctx.discrepancies.add(buildDiscrepancyRecord(input));
    }

    private static void accumulateCxiRow(
        CxiGroupSummary summary,
        DigitalWalletTelemetryService.TelemetryUsageRow gRow,
        String corrKey
    ) {
        String cat = defaultText(gRow.usageCategory, '').toUpperCase();
        Decimal rowCredits = gRow.creditsConsumed == null ? 0 : gRow.creditsConsumed;
        summary.totalCredits += rowCredits;
        summary.sourceKeys.add(String.valueOf(gRow.eventDate) + '|' + String.valueOf(gRow.resourceApiName) + '|' + corrKey + '|' + cat);
        if (CXI_CATEGORY_PATTERN.matcher(cat).find()) {
            summary.hasCxiMeter = true;
            summary.overlapCredits += rowCredits;
        } else if (AGENTFORCE_CATEGORY_PATTERN.matcher(cat).find()) {
            summary.hasAgentforceMeter = true;
        }
        summary.resourceName = defaultText(summary.resourceName, gRow.resourceApiName);
        summary.costCenter = defaultText(summary.costCenter, gRow.departmentCostCenter);
    }

    private static Set<String> collectRowDetailPeriods(List<FinOps_Invoice_Discrepancy__c> records) {
        Set<String> periods = new Set<String>();
        for (FinOps_Invoice_Discrepancy__c rec : records) {
            if (rec != null
                && !'PERIOD_INVOICE_RECONCILIATION'.equals(rec.Resource_Api_Name__c)
                && String.isNotBlank(rec.Audit_Period__c)
                && rec.Variance_Credits__c != null
                && rec.Variance_Credits__c > 0) {
                periods.add(rec.Audit_Period__c);
            }
        }
        return periods;
    }

    private static Boolean isSeparatedControlTotal(
        FinOps_Invoice_Discrepancy__c rec,
        Set<String> rowDetailPeriods
    ) {
        if (!'PERIOD_INVOICE_RECONCILIATION'.equals(rec.Resource_Api_Name__c)) {
            return false;
        }
        if (String.isBlank(rec.Audit_Period__c) || !rowDetailPeriods.contains(rec.Audit_Period__c)) {
            return false;
        }
        String summaryLower = defaultText(rec.Evidence_Summary__c, '').toLowerCase();
        return !summaryLower.contains('net unexplained residual');
    }

    private static String classifyVarianceBasis(FinOps_Invoice_Discrepancy__c rec) {
        if ('PERIOD_INVOICE_RECONCILIATION'.equals(rec.Resource_Api_Name__c)) {
            String summaryLower = defaultText(rec.Evidence_Summary__c, '').toLowerCase();
            return summaryLower.contains('net unexplained residual')
                ? 'PERIOD_NET_RESIDUAL_VARIANCE'
                : 'PERIOD_CONTROL_TOTAL';
        }
        if ('DATA360_REGRESSION'.equals(rec.Discrepancy_Type__c)
            && rec.Variance_Credits__c != null
            && rec.Variance_Credits__c == 0
            && rec.Disputed_Amount_USD__c != null) {
            return 'MONETARY_UNIT_PRICE_VARIANCE';
        }
        return 'CREDIT_QUANTITY_VARIANCE';
    }

    private static void appendPacketRow(FinOps_Invoice_Discrepancy__c rec, PacketAccumulator acc) {
        Boolean isQuantified = (rec.Disputed_Amount_USD__c != null);
        Boolean separatedControl = isSeparatedControlTotal(rec, acc.rowDetailPeriods);
        if (separatedControl) {
            acc.separatedControlTotalCount += 1;
            if (isQuantified) {
                acc.separatedControlTotalReferenceUsd += rec.Disputed_Amount_USD__c;
            }
        } else if (isQuantified) {
            acc.quantifiedCount += 1;
            acc.totalDisputedUsd += rec.Disputed_Amount_USD__c;
        } else {
            acc.unquantifiedCount += 1;
        }
        String varianceBasis = classifyVarianceBasis(rec);
        String recordKey = defaultText(String.valueOf(rec.Id), rec.Name);
        acc.sourceRecordIds.add(recordKey);
        String hashVal = computeRecordCanonicalHash(rec, rec.Disputed_Amount_USD__c, recordKey);
        String usdCanonical = isQuantified ? String.valueOf(rec.Disputed_Amount_USD__c.setScale(2)) : 'UNQUANTIFIED';
        acc.canonicalLineTokens.add(recordKey + '|' + defaultText(rec.Audit_Period__c, '') + '|'
            + defaultText(rec.Discrepancy_Type__c, '') + '|' + usdCanonical + '|' + hashVal);
        String varLabel = rec.Variance_Credits__c == null
            ? 'Unquantified'
            : ('MONETARY_UNIT_PRICE_VARIANCE'.equals(varianceBasis)
                ? '0.00 (Rate USD)'
                : String.valueOf(rec.Variance_Credits__c.setScale(2)));
        String usdLabel = isQuantified
            ? ('USD ' + rec.Disputed_Amount_USD__c.setScale(2)
                + (separatedControl ? ' (Control Total — Excluded)' : ''))
            : 'Unquantified (N/A)';
        acc.mdLines.add('| ' + defaultText(rec.Name, '') + ' | ' + defaultText(rec.Audit_Period__c, '')
            + ' | ' + defaultText(rec.Discrepancy_Type__c, '') + ' | ' + defaultText(rec.Resource_Api_Name__c, '')
            + ' | ' + varLabel + ' | ' + usdLabel + ' | `' + hashVal.left(16) + '...` |');
        Map<String, Object> rowJson = toJsonRow(rec, rec.Disputed_Amount_USD__c, hashVal);
        rowJson.put('varianceBasis', varianceBasis);
        rowJson.put('controlTotalExcludedFromAdditiveTotal', separatedControl);
        if ('PERIOD_NET_RESIDUAL_VARIANCE'.equals(varianceBasis)
            && rec.Contracted_Credits__c != null
            && rec.Billed_Credits__c != null
            && rec.Variance_Credits__c != null) {
            Decimal attributedCr = Math.max(
                0,
                rec.Billed_Credits__c - rec.Contracted_Credits__c - rec.Variance_Credits__c
            ).setScale(4);
            Decimal adjustedBaseCr = (rec.Contracted_Credits__c + attributedCr).setScale(4);
            rowJson.put('attributedRowVarianceCredits', attributedCr);
            rowJson.put('adjustedReconciliationBaseCredits', adjustedBaseCr);
        }
        acc.jsonRows.add(rowJson);
    }

    private static Map<String, Object> toJsonRow(FinOps_Invoice_Discrepancy__c rec, Decimal amount, String hashVal) {
        return new Map<String, Object>{
            'recordId' => rec.Id,
            'recordNumber' => rec.Name,
            'auditPeriod' => rec.Audit_Period__c,
            'discrepancyType' => rec.Discrepancy_Type__c,
            'severity' => rec.Severity__c,
            'status' => rec.Status__c,
            'resourceApiName' => rec.Resource_Api_Name__c,
            'departmentCostCenter' => rec.Department_Cost_Center__c,
            'contractedCredits' => rec.Contracted_Credits__c,
            'billedCredits' => rec.Billed_Credits__c,
            'varianceCredits' => rec.Variance_Credits__c,
            'disputedAmountUsd' => amount,
            'evidenceHash' => hashVal,
            'evidenceSummary' => rec.Evidence_Summary__c
        };
    }

    private static String computeRecordCanonicalHash(FinOps_Invoice_Discrepancy__c rec, Decimal amount, String recordKey) {
        EvidenceHashInput hashInput = new EvidenceHashInput();
        hashInput.ruleVersion = RECONCILIATION_RULE_VERSION;
        hashInput.orgId = UserInfo.getOrganizationId();
        hashInput.actorUserId = UserInfo.getUserId();
        hashInput.capturedAtUtc = rec.Detected_At__c == null ? '' : rec.Detected_At__c.formatGmt('yyyy-MM-dd\'T\'HH:mm:ss\'Z\'');
        hashInput.period = rec.Audit_Period__c;
        hashInput.discrepancyType = rec.Discrepancy_Type__c;
        hashInput.resource = rec.Resource_Api_Name__c;
        hashInput.costCenter = rec.Department_Cost_Center__c;
        hashInput.orderFormRef = rec.Order_Form_Reference__c;
        hashInput.contractedCredits = rec.Contracted_Credits__c;
        hashInput.billedCredits = rec.Billed_Credits__c;
        hashInput.varianceCredits = rec.Variance_Credits__c;
        hashInput.disputedUsd = amount;
        hashInput.sourceRecordIds = new List<String>{ recordKey };
        hashInput.summary = rec.Evidence_Summary__c;
        return computeEvidenceHash(hashInput);
    }

    private static String defaultText(String val, String fallback) {
        return String.isBlank(val) ? fallback : val.trim();
    }
}

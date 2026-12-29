/**
 * @description Forensic Invoice Dispute Audit Service (Layer 3, 0 extra Flex Credits).
 *              Cross-checks TenantEnrichedUsageEvent__dll consumption telemetry against
 *              contractual Order Form rate cards to detect:
 *              1. CXI / Data 360 Double Billing (same correlation window billed across meters)
 *              2. Billing Rate Regressions (unit price exceeding contracted Order Form rate)
 *              3. Trigger/Flow 10x Cascade Overcharges (2 -> 20 credits escalation)
 *              4. Sandbox Billed at Production Rates (20 credits instead of contractual 16 credits)
 *
 *              Produces SHA-256 tamper-evident Evidence_Hash__c digests and structured
 *              Vendor Dispute Evidence Packages under strict with sharing / USER_MODE.
 */
public with sharing class InvoiceDisputeAuditService {

    public static final Decimal SANDBOX_CONTRACT_CREDITS = 16.0;
    public static final Decimal SANDBOX_VOICE_CONTRACT_CREDITS = 24.0;
    public static final Decimal PROD_STANDARD_CREDITS = 20.0;
    public static final Decimal DEFAULT_CONTRACT_USD_PER_CREDIT = 0.005;

    private final DigitalWalletTelemetryService telemetryService;

    /**
     * @description Contractual Order Form parameters compared against billed telemetry.
     */
    public class OrderFormContract {
        @AuraEnabled public String orderFormReference { get; set; }
        @AuraEnabled public Decimal contractedUsdPerCredit { get; set; }
        @AuraEnabled public Decimal sandboxCreditsPerAction { get; set; }
        @AuraEnabled public Decimal sandboxVoiceCreditsPerAction { get; set; }
        @AuraEnabled public Decimal productionCreditsPerAction { get; set; }
        @AuraEnabled public Boolean cxiBundledWithAgentforce { get; set; }

        public OrderFormContract() {
            this.orderFormReference = 'OF-DEFAULT-2026';
            this.contractedUsdPerCredit = DEFAULT_CONTRACT_USD_PER_CREDIT;
            this.sandboxCreditsPerAction = SANDBOX_CONTRACT_CREDITS;
            this.sandboxVoiceCreditsPerAction = SANDBOX_VOICE_CONTRACT_CREDITS;
            this.productionCreditsPerAction = PROD_STANDARD_CREDITS;
            this.cxiBundledWithAgentforce = true;
        }
    }

    /**
     * @description Structured Forensic Dispute Evidence Package ready for Salesforce AE / Billing Support.
     */
    public class DisputeEvidencePacket {
        @AuraEnabled public String packetId { get; set; }
        @AuraEnabled public String orderFormRef { get; set; }
        @AuraEnabled public Datetime generatedAt { get; set; }
        @AuraEnabled public Integer discrepancyCount { get; set; }
        @AuraEnabled public Decimal totalDisputedUsd { get; set; }
        @AuraEnabled public String combinedEvidenceHash { get; set; }
        @AuraEnabled public String markdownReport { get; set; }
        @AuraEnabled public String jsonPayload { get; set; }
    }

    /**
     * @description Default production constructor.
     */
    public InvoiceDisputeAuditService() {
        this(new DigitalWalletTelemetryService());
    }

    /**
     * @description Dependency-injection constructor for unit tests and mock SQL gateways.
     * @param service DigitalWalletTelemetryService instance.
     */
    public InvoiceDisputeAuditService(DigitalWalletTelemetryService service) {
        this.telemetryService = (service == null) ? new DigitalWalletTelemetryService() : service;
    }

    /**
     * @description Audits a billing period by reconciling TenantEnrichedUsageEvent__dll telemetry
     *              against the supplied Order Form contract and persists detected discrepancies.
     * @param auditPeriod   Billing period formatted YYYY-MM.
     * @param contract      OrderFormContract baseline parameters.
     * @param persistResult True to persist records to FinOps_Invoice_Discrepancy__c in USER_MODE.
     * @return List of detected FinOps_Invoice_Discrepancy__c records.
     */
    public List<FinOps_Invoice_Discrepancy__c> auditPeriodAgainstOrderForm(
        String auditPeriod,
        OrderFormContract contract,
        Boolean persistResult
    ) {
        String safePeriod = normalizePeriod(auditPeriod);
        OrderFormContract safeContract = (contract == null) ? new OrderFormContract() : contract;
        Date startDate = parsePeriodStart(safePeriod);
        Date endDate = startDate.addMonths(1).addDays(-1);

        List<DigitalWalletTelemetryService.TelemetryUsageRow> rows =
            this.telemetryService.getUsageTelemetryFromDlo(startDate, endDate, null);

        List<FinOps_Invoice_Discrepancy__c> findings = evaluateTelemetryRows(safePeriod, rows, safeContract);

        if (persistResult == true
            && !findings.isEmpty()
            && Schema.sObjectType.FinOps_Invoice_Discrepancy__c.isCreateable()) {
            SObjectAccessDecision insertDecision = Security.stripInaccessible(
                AccessType.CREATABLE,
                findings
            );
            List<FinOps_Invoice_Discrepancy__c> cleanFindings = new List<FinOps_Invoice_Discrepancy__c>();
            for (SObject sobj : insertDecision.getRecords()) {
                cleanFindings.add((FinOps_Invoice_Discrepancy__c) sobj);
            }
            Database.insert(cleanFindings, false, AccessLevel.USER_MODE);
            return cleanFindings;
        }

        return findings;
    }

    /**
     * @description Pure deterministic reconciliation engine over telemetry rows for audit and testing.
     * @param auditPeriod Billing period YYYY-MM.
     * @param rows        Telemetry usage rows from TenantEnrichedUsageEvent__dll.
     * @param contract    Contractual Order Form rates.
     * @return List of detected FinOps_Invoice_Discrepancy__c findings with SHA-256 hashes.
     */
    public List<FinOps_Invoice_Discrepancy__c> evaluateTelemetryRows(
        String auditPeriod,
        List<DigitalWalletTelemetryService.TelemetryUsageRow> rows,
        OrderFormContract contract
    ) {
        List<FinOps_Invoice_Discrepancy__c> discrepancies = new List<FinOps_Invoice_Discrepancy__c>();
        if (rows == null || rows.isEmpty()) {
            return discrepancies;
        }

        OrderFormContract safeContract = (contract == null) ? new OrderFormContract() : contract;
        Decimal safeUsdPerCredit = (safeContract.contractedUsdPerCredit == null || safeContract.contractedUsdPerCredit <= 0)
            ? DEFAULT_CONTRACT_USD_PER_CREDIT
            : safeContract.contractedUsdPerCredit;
        Decimal safeSandboxStd = (safeContract.sandboxCreditsPerAction == null || safeContract.sandboxCreditsPerAction <= 0)
            ? SANDBOX_CONTRACT_CREDITS
            : safeContract.sandboxCreditsPerAction;
        Decimal safeSandboxVoice = (safeContract.sandboxVoiceCreditsPerAction == null || safeContract.sandboxVoiceCreditsPerAction <= 0)
            ? SANDBOX_VOICE_CONTRACT_CREDITS
            : safeContract.sandboxVoiceCreditsPerAction;
        Datetime detectedNow = Datetime.now();

        // Index correlation windows to detect CXI / Data 360 + Agentforce double billing
        Map<String, List<DigitalWalletTelemetryService.TelemetryUsageRow>> byCorrelationKey =
            new Map<String, List<DigitalWalletTelemetryService.TelemetryUsageRow>>();

        for (DigitalWalletTelemetryService.TelemetryUsageRow row : rows) {
            if (row == null) {
                continue;
            }
            if (String.isNotBlank(row.correlationKey)) {
                String cKey = row.correlationKey.trim();
                if (!byCorrelationKey.containsKey(cKey)) {
                    byCorrelationKey.put(cKey, new List<DigitalWalletTelemetryService.TelemetryUsageRow>());
                }
                byCorrelationKey.get(cKey).add(row);
            }

            Decimal actions = (row.actionCount == null || row.actionCount <= 0) ? 1 : row.actionCount;
            Decimal billedCredits = row.creditsConsumed == null ? 0 : row.creditsConsumed;
            Decimal billedRate = (row.billedUnitPriceUsd == null || row.billedUnitPriceUsd <= 0)
                ? safeUsdPerCredit
                : row.billedUnitPriceUsd;

            // Track already-claimed credits on this row so mutually overlapping rules never double-count
            Decimal claimedVarianceCredits = 0;

            // Check 1: Billing Regression / Order Form Unit-Price Overcharge (e.g., March-July 2026 pattern)
            if (billedRate > (safeUsdPerCredit * 1.01)) {
                Decimal overchargeUsd = (billedCredits * (billedRate - safeUsdPerCredit)).setScale(2);
                Decimal equivalentExcessCredits = (overchargeUsd / safeUsdPerCredit).setScale(4);
                discrepancies.add(buildDiscrepancyRecord(
                    auditPeriod,
                    'DATA360_REGRESSION',
                    overchargeUsd >= 1000 ? 'CRITICAL' : 'HIGH',
                    row.resourceApiName,
                    row.departmentCostCenter,
                    billedCredits,
                    billedCredits + equivalentExcessCredits,
                    equivalentExcessCredits,
                    overchargeUsd,
                    safeContract.orderFormReference,
                    'Unit rate regression detected: billed at USD ' + billedRate.setScale(6)
                        + '/credit vs Order Form USD ' + safeUsdPerCredit.setScale(6)
                        + '/credit on ' + row.eventDate + ' (' + billedCredits.setScale(0) + ' credits).',
                    detectedNow
                ));
            }

            // Check 2: Sandbox Billed at Production Credit Rate (aware of 24-credit Voice vs 16-credit Standard)
            if (String.isNotBlank(row.environmentType)
                && row.environmentType.toUpperCase().contains('SANDBOX')) {
                Boolean isVoiceRow = String.isNotBlank(row.actionType) && row.actionType.toUpperCase().contains('VOICE');
                Decimal expectedPerAction = isVoiceRow ? safeSandboxVoice : safeSandboxStd;
                if ((billedCredits / actions) > (expectedPerAction + 0.5)) {
                    Decimal expectedCredits = (actions * expectedPerAction).setScale(4);
                    Decimal varianceCredits = Math.max(0, billedCredits - expectedCredits - claimedVarianceCredits).setScale(4);
                    if (varianceCredits > 0) {
                        claimedVarianceCredits += varianceCredits;
                        Decimal disputedUsd = (varianceCredits * safeUsdPerCredit).setScale(2);
                        discrepancies.add(buildDiscrepancyRecord(
                            auditPeriod,
                            'SANDBOX_BILLED_AS_PROD',
                            disputedUsd >= 500 ? 'HIGH' : 'MEDIUM',
                            row.resourceApiName,
                            row.departmentCostCenter,
                            expectedCredits,
                            billedCredits,
                            varianceCredits,
                            disputedUsd,
                            safeContract.orderFormReference,
                            'Sandbox environment metered at ' + (billedCredits / actions).setScale(2)
                                + ' credits/action vs contractual ' + expectedPerAction
                                + ' credits/action across ' + actions.setScale(0) + ' sandbox executions.',
                            detectedNow
                        ));
                    }
                }
            }

            // Check 3: Trigger/Flow 10x Cascade Overcharge (net of any Sandbox variance already claimed)
            if (row.triggeredDownstreamFlow == true
                && String.isNotBlank(row.actionType)
                && row.actionType.toUpperCase().contains('SIMPLE')
                && (billedCredits / actions) >= 18.0) {
                Decimal expectedCredits = (actions * 2.0).setScale(4);
                Decimal varianceCredits = Math.max(0, billedCredits - expectedCredits - claimedVarianceCredits).setScale(4);
                if (varianceCredits > 0) {
                    claimedVarianceCredits += varianceCredits;
                    Decimal disputedUsd = (varianceCredits * safeUsdPerCredit).setScale(2);
                    discrepancies.add(buildDiscrepancyRecord(
                        auditPeriod,
                        'TRIGGER_10X_OVERCHARGE',
                        disputedUsd >= 1000 ? 'CRITICAL' : 'HIGH',
                        row.resourceApiName,
                        row.departmentCostCenter,
                        expectedCredits,
                        billedCredits,
                        varianceCredits,
                        disputedUsd,
                        safeContract.orderFormReference,
                        'Simple topic action escalated 10x (' + (billedCredits / actions).setScale(1)
                            + ' credits/action) due to unguarded downstream Flow/Apex trigger.',
                        detectedNow
                    ));
                }
            }
        }

        // Check 4: CXI / Data 360 Double-Billing on shared correlation keys
        if (safeContract.cxiBundledWithAgentforce == true) {
            for (String corrKey : byCorrelationKey.keySet()) {
                List<DigitalWalletTelemetryService.TelemetryUsageRow> grouped = byCorrelationKey.get(corrKey);
                if (grouped.size() < 2) {
                    continue;
                }
                Boolean hasCxiMeter = false;
                Boolean hasAgentforceMeter = false;
                Decimal duplicateCredits = 0;
                Decimal totalCredits = 0;
                String resourceName = null;
                String costCenter = null;

                for (DigitalWalletTelemetryService.TelemetryUsageRow gRow : grouped) {
                    String cat = String.isBlank(gRow.usageCategory) ? '' : gRow.usageCategory.toUpperCase();
                    Decimal rowCredits = gRow.creditsConsumed == null ? 0 : gRow.creditsConsumed;
                    totalCredits += rowCredits;
                    if (cat.contains('CXI') || cat.contains('DATA360') || cat.contains('DATA_CLOUD')) {
                        hasCxiMeter = true;
                        duplicateCredits += rowCredits;
                    } else if (cat.contains('AGENTFORCE') || cat.contains('FLEX')) {
                        hasAgentforceMeter = true;
                    }
                    if (resourceName == null && String.isNotBlank(gRow.resourceApiName)) {
                        resourceName = gRow.resourceApiName;
                    }
                    if (costCenter == null && String.isNotBlank(gRow.departmentCostCenter)) {
                        costCenter = gRow.departmentCostCenter;
                    }
                }

                if (hasCxiMeter && hasAgentforceMeter && duplicateCredits > 0) {
                    Decimal disputedUsd = (duplicateCredits * safeUsdPerCredit).setScale(2);
                    discrepancies.add(buildDiscrepancyRecord(
                        auditPeriod,
                        'CXI_DOUBLE_BILLING',
                        'CRITICAL',
                        resourceName,
                        costCenter,
                        (totalCredits - duplicateCredits).setScale(4),
                        totalCredits.setScale(4),
                        duplicateCredits.setScale(4),
                        disputedUsd,
                        safeContract.orderFormReference,
                        'Double-billing detected on CorrelationKey ' + corrKey
                            + ': CXI/Data 360 meter (' + duplicateCredits.setScale(0)
                            + ' credits) billed concurrently with bundled Agentforce Flex meter.',
                        detectedNow
                    ));
                }
            }
        }

        return discrepancies;
    }

    /**
     * @description Builds a tamper-evident Forensic Dispute Evidence Packet for selected discrepancy Ids.
     *              Enforces WITH USER_MODE + Security.stripInaccessible(AccessType.READABLE).
     * @param discrepancyIds Selected FinOps_Invoice_Discrepancy__c record Ids.
     * @param orderFormRef   Optional Order Form reference override.
     * @return DisputeEvidencePacket containing SHA-256 digest, Markdown brief, and JSON payload.
     */
    public DisputeEvidencePacket generateDisputeEvidencePacket(
        List<Id> discrepancyIds,
        String orderFormRef
    ) {
        if (discrepancyIds == null || discrepancyIds.isEmpty()) {
            throw new IllegalArgumentException('At least one FinOps_Invoice_Discrepancy__c Id is required.');
        }

        List<FinOps_Invoice_Discrepancy__c> records = [
            SELECT Id, Name, Audit_Period__c, Discrepancy_Type__c, Severity__c, Status__c,
                   Resource_Api_Name__c, Department_Cost_Center__c, Contracted_Credits__c,
                   Billed_Credits__c, Variance_Credits__c, Disputed_Amount_USD__c,
                   Order_Form_Reference__c, Evidence_Hash__c, Evidence_Summary__c, Detected_At__c
            FROM FinOps_Invoice_Discrepancy__c
            WHERE Id IN :discrepancyIds
            WITH USER_MODE
            ORDER BY Disputed_Amount_USD__c DESC
        ];

        SObjectAccessDecision readDecision = Security.stripInaccessible(AccessType.READABLE, records);
        List<FinOps_Invoice_Discrepancy__c> readableRecords = new List<FinOps_Invoice_Discrepancy__c>();
        for (SObject sobj : readDecision.getRecords()) {
            readableRecords.add((FinOps_Invoice_Discrepancy__c) sobj);
        }
        if (readableRecords.isEmpty()) {
            throw new IllegalArgumentException('No accessible FinOps_Invoice_Discrepancy__c records found for the requested Ids.');
        }

        Decimal totalDisputedUsd = 0;
        List<String> hashInputs = new List<String>();
        List<String> mdLines = new List<String>();
        String resolvedOrderRef = String.isNotBlank(orderFormRef) ? orderFormRef.trim() : 'OF-CONTRACT-REF';
        Datetime generatedAt = Datetime.now();

        mdLines.add('# Forensic Billing Dispute Evidence Package');
        mdLines.add('- **Order Form Reference:** ' + resolvedOrderRef);
        mdLines.add('- **Generated (UTC):** ' + generatedAt.formatGmt('yyyy-MM-dd\'T\'HH:mm:ss\'Z\''));
        mdLines.add('- **Org Id:** ' + UserInfo.getOrganizationId());
        mdLines.add('- **Telemetry Source:** TenantEnrichedUsageEvent__dll (Zero-Egress On-Platform Reconciliation)');
        mdLines.add('');
        mdLines.add('| Discrepancy # | Period | Type | Resource | Variance Credits | Disputed USD | Evidence SHA-256 |');
        mdLines.add('| :--- | :--- | :--- | :--- | ---: | ---: | :--- |');

        List<Map<String, Object>> jsonRows = new List<Map<String, Object>>();
        for (FinOps_Invoice_Discrepancy__c rec : readableRecords) {
            Decimal amount = rec.Disputed_Amount_USD__c == null ? 0 : rec.Disputed_Amount_USD__c;
            totalDisputedUsd += amount;
            String hashVal = String.isBlank(rec.Evidence_Hash__c)
                ? computeEvidenceHash(rec.Audit_Period__c, rec.Discrepancy_Type__c, rec.Resource_Api_Name__c, rec.Variance_Credits__c, amount)
                : rec.Evidence_Hash__c;
            hashInputs.add(hashVal);

            mdLines.add(
                '| ' + safeText(rec.Name)
                + ' | ' + safeText(rec.Audit_Period__c)
                + ' | ' + safeText(rec.Discrepancy_Type__c)
                + ' | ' + safeText(rec.Resource_Api_Name__c)
                + ' | ' + (rec.Variance_Credits__c == null ? '0' : String.valueOf(rec.Variance_Credits__c.setScale(2)))
                + ' | USD ' + amount.setScale(2)
                + ' | `' + hashVal.left(16) + '...` |'
            );

            jsonRows.add(new Map<String, Object>{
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

        String combinedHash = EncodingUtil.convertToHex(
            Crypto.generateDigest('SHA-256', Blob.valueOf(resolvedOrderRef + '|' + String.join(hashInputs, '|')))
        );
        String packetId = 'DSP-' + combinedHash.substring(0, 12).toUpperCase();

        mdLines.add('');
        mdLines.add('## Summary Totals');
        mdLines.add('- **Packet Id:** `' + packetId + '`');
        mdLines.add('- **Total Discrepancies:** ' + readableRecords.size());
        mdLines.add('- **Total Disputed Credit Memo Requested:** USD ' + totalDisputedUsd.setScale(2));
        mdLines.add('- **Combined Tamper-Evident SHA-256 Digest:** `' + combinedHash + '`');

        DisputeEvidencePacket packet = new DisputeEvidencePacket();
        packet.packetId = packetId;
        packet.orderFormRef = resolvedOrderRef;
        packet.generatedAt = generatedAt;
        packet.discrepancyCount = readableRecords.size();
        packet.totalDisputedUsd = totalDisputedUsd.setScale(2);
        packet.combinedEvidenceHash = combinedHash;
        packet.markdownReport = String.join(mdLines, '\n');
        packet.jsonPayload = JSON.serializePretty(new Map<String, Object>{
            'packetId' => packetId,
            'orderFormReference' => resolvedOrderRef,
            'organizationId' => UserInfo.getOrganizationId(),
            'generatedAtUtc' => generatedAt.formatGmt('yyyy-MM-dd\'T\'HH:mm:ss\'Z\''),
            'totalDisputedUsd' => packet.totalDisputedUsd,
            'combinedEvidenceHash' => combinedHash,
            'discrepancies' => jsonRows
        });

        return packet;
    }

    private static FinOps_Invoice_Discrepancy__c buildDiscrepancyRecord(
        String auditPeriod,
        String discrepancyType,
        String severity,
        String resourceName,
        String costCenter,
        Decimal contractedCredits,
        Decimal billedCredits,
        Decimal varianceCredits,
        Decimal disputedUsd,
        String orderFormRef,
        String summary,
        Datetime detectedAt
    ) {
        String safeResource = String.isBlank(resourceName) ? 'UNKNOWN_RESOURCE' : resourceName.left(120);
        String hash = computeEvidenceHash(auditPeriod, discrepancyType, safeResource, varianceCredits, disputedUsd);

        return new FinOps_Invoice_Discrepancy__c(
            Audit_Period__c = auditPeriod,
            Discrepancy_Type__c = discrepancyType,
            Severity__c = severity,
            Status__c = 'DETECTED',
            Resource_Api_Name__c = safeResource,
            Department_Cost_Center__c = String.isBlank(costCenter) ? 'UNASSIGNED' : costCenter.left(80),
            Contracted_Credits__c = contractedCredits,
            Billed_Credits__c = billedCredits,
            Variance_Credits__c = varianceCredits,
            Disputed_Amount_USD__c = disputedUsd,
            Order_Form_Reference__c = String.isBlank(orderFormRef) ? 'OF-DEFAULT-2026' : orderFormRef.left(80),
            Evidence_Hash__c = hash,
            Evidence_Summary__c = summary,
            Detected_At__c = detectedAt
        );
    }

    @TestVisible
    private static String computeEvidenceHash(
        String period,
        String discType,
        String resource,
        Decimal varianceCredits,
        Decimal disputedUsd
    ) {
        String canonical = safeText(period) + '|' + safeText(discType) + '|' + safeText(resource)
            + '|' + String.valueOf(varianceCredits) + '|' + String.valueOf(disputedUsd);
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(canonical)));
    }

    private static String safeText(String val) {
        return String.isBlank(val) ? '' : val;
    }

    private static String normalizePeriod(String rawPeriod) {
        if (String.isNotBlank(rawPeriod) && Pattern.matches('^\\d{4}-\\d{2}$', rawPeriod.trim())) {
            return rawPeriod.trim();
        }
        return Datetime.now().formatGmt('yyyy-MM');
    }

    private static Date parsePeriodStart(String period) {
        List<String> parts = period.split('-');
        return Date.newInstance(Integer.valueOf(parts[0]), Integer.valueOf(parts[1]), 1);
    }
}

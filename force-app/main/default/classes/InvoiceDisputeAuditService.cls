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
        /**
         * @description Order Form identifier used on generated discrepancy records and evidence packets.
         */
        @AuraEnabled public String orderFormReference { get; set; }
        /**
         * @description Contracted unit price in USD per Flex Credit.
         */
        @AuraEnabled public Decimal contractedUsdPerCredit { get; set; }
        /**
         * @description Contractual Flex Credits metered per standard sandbox action.
         */
        @AuraEnabled public Decimal sandboxCreditsPerAction { get; set; }
        /**
         * @description Contractual Flex Credits metered per voice sandbox action.
         */
        @AuraEnabled public Decimal sandboxVoiceCreditsPerAction { get; set; }
        /**
         * @description Contractual Flex Credits metered per standard production action.
         */
        @AuraEnabled public Decimal productionCreditsPerAction { get; set; }
        /**
         * @description Indicates whether CXI / Data 360 metering is contractually bundled with Agentforce.
         */
        @AuraEnabled public Boolean cxiBundledWithAgentforce { get; set; }

        /**
         * @description Initializes contractual Order Form defaults aligned to 2026 Flex Credit terms.
         */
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
        /**
         * @description Deterministic short packet identifier derived from the combined SHA-256 digest.
         */
        @AuraEnabled public String packetId { get; set; }
        /**
         * @description Order Form reference cited in the dispute brief.
         */
        @AuraEnabled public String orderFormRef { get; set; }
        /**
         * @description UTC timestamp when the evidence packet was assembled.
         */
        @AuraEnabled public Datetime generatedAt { get; set; }
        /**
         * @description Number of accessible discrepancies included in this packet.
         */
        @AuraEnabled public Integer discrepancyCount { get; set; }
        /**
         * @description Sum of disputed USD amounts across all included discrepancies.
         */
        @AuraEnabled public Decimal totalDisputedUsd { get; set; }
        /**
         * @description Combined tamper-evident SHA-256 hex digest covering all discrepancy hashes.
         */
        @AuraEnabled public String combinedEvidenceHash { get; set; }
        /**
         * @description Human-readable Markdown dispute report formatted for billing support.
         */
        @AuraEnabled public String markdownReport { get; set; }
        /**
         * @description Pretty-printed JSON evidence payload for archival or case attachment.
         */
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
        if (persistResult == true) {
            return persistDiscrepancies(findings);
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
        return InvoiceDisputeAuditHelper.evaluateTelemetryRows(auditPeriod, rows, contract);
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
        List<FinOps_Invoice_Discrepancy__c> readableRecords = queryReadableDiscrepancies(discrepancyIds);
        return InvoiceDisputeEvidenceHelper.assembleDisputePacket(readableRecords, orderFormRef);
    }

    private static List<FinOps_Invoice_Discrepancy__c> persistDiscrepancies(
        List<FinOps_Invoice_Discrepancy__c> findings
    ) {
        if (findings.isEmpty() || !Schema.sObjectType.FinOps_Invoice_Discrepancy__c.isCreateable()) {
            return findings;
        }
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

    private static List<FinOps_Invoice_Discrepancy__c> queryReadableDiscrepancies(List<Id> discrepancyIds) {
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
            throw new IllegalArgumentException(
                'No accessible FinOps_Invoice_Discrepancy__c records found for the requested Ids.'
            );
        }
        return readableRecords;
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

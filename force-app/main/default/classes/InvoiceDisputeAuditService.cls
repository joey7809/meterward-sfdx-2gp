/**
 * @description Invoice Variance & Evidence Audit Service (Layer 3).
 *              Cross-checks TenantEnrichedUsageEvent__dll consumption telemetry and optional
 *              invoice-level totals against Order Form rate parameters to surface possible
 *              billing variances for human review:
 *              1. Potential CXI / Agentforce Overlap (POTENTIAL_OVERLAP_NEEDS_REVIEW — co-occurrence
 *                 does not establish double billing without invoice & contract verification)
 *              2. Unit Rate Regressions (unit price exceeding Order Form reference rate)
 *              3. Trigger/Flow Fan-Out Escalation Variances
 *              4. Sandbox Rate Variances
 *
 *              Produces canonical SHA-256 Payload Integrity Digests (verifying export consistency
 *              only, not billing authenticity) under strict with sharing / USER_MODE (MW-20).
 */
public with sharing class InvoiceDisputeAuditService {

    public static final Decimal SANDBOX_CONTRACT_CREDITS = 16.0;
    public static final Decimal SANDBOX_VOICE_CONTRACT_CREDITS = 24.0;
    public static final Decimal PROD_STANDARD_CREDITS = 20.0;
    public static final Decimal DEFAULT_CONTRACT_USD_PER_CREDIT = 0.005;

    private final DigitalWalletTelemetryService telemetryService;

    /**
     * @description Contractual Order Form parameters compared against telemetry or invoiced credits.
     */
    public class OrderFormContract {
        /** @description Order Form identifier recorded on variance findings and evidence packets. */
        public String orderFormReference;
        /** @description Contracted unit price in USD per Flex Credit. */
        public Decimal contractedUsdPerCredit;
        /** @description Contractual Flex Credits metered per standard sandbox action. */
        public Decimal sandboxCreditsPerAction;
        /** @description Contractual Flex Credits metered per voice sandbox action. */
        public Decimal sandboxVoiceCreditsPerAction;
        /** @description Contractual Flex Credits metered per standard production action. */
        public Decimal productionCreditsPerAction;
        /** @description Indicates whether CXI / Data 360 overlap checks should be flagged for review. */
        public Boolean cxiBundledWithAgentforce;
        /** @description Optional invoice-level contracted credits baseline for period reconciliation. */
        public Decimal contractedPeriodCredits;
        /** @description Optional invoice-level billed credits for period reconciliation. */
        public Decimal billedPeriodCredits;

        /**
         * @description Initializes contractual Order Form defaults aligned to list Flex Credit terms.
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
     * @description Structured Invoice Review & Evidence Package prepared for human finance sign-off.
     */
    public class DisputeEvidencePacket {
        /** @description Deterministic short packet identifier derived from the canonical SHA-256 digest. */
        public String packetId;
        /** @description Order Form reference cited in the review brief. */
        public String orderFormRef;
        /** @description UTC timestamp when the evidence packet was assembled. */
        public Datetime generatedAt;
        /** @description Number of accessible variance findings included in this packet. */
        public Integer discrepancyCount;
        /** @description Number of included variance records with quantified USD amounts (MW-22). */
        public Integer quantifiedCount;
        /** @description Number of included variance records remaining unquantified pending evidence (MW-22). */
        public Integer unquantifiedCount;
        /** @description Sum of estimated USD variance amounts across quantified items (null when all included items are unquantified). */
        public Decimal totalDisputedUsd;
        /** @description Canonical SHA-256 hex digest covering packet metadata and sorted line items. */
        public String combinedEvidenceHash;
        /** @description Honest provenance label explaining digest scope (export consistency only). */
        public String hashIntegrityLabel;
        /** @description MeterWard reconciliation rule version embedded in the canonical digest. */
        public String ruleVersion;
        /** @description Human-readable Markdown review brief for internal finance validation. */
        public String markdownReport;
        /** @description Pretty-printed canonical JSON evidence payload for archival. */
        public String jsonPayload;
    }

    /**
     * @description Default production constructor.
     */
    public InvoiceDisputeAuditService() {
        this(new DigitalWalletTelemetryService());
    }

    @TestVisible
    private static Integer testPageSizeOverride;

    @TestVisible
    private static Integer testMaxPagesOverride;

    @TestVisible
    private static Integer testMaxContinuationBatchesOverride;

    /** @description Explicit status returned by the last DLO telemetry query (MW-20). */
    public String lastTelemetryStatus;

    /** @description Diagnostic detail returned by the last DLO telemetry query (MW-20). */
    public String lastTelemetryDetail;

    /** @description True ONLY when the last DLO telemetry query completed cleanly with zero truncation (MW-20). */
    public Boolean lastTelemetryComplete = false;

    /**
     * @description Dependency-injection constructor for unit tests and mock SQL gateways.
     * @param service DigitalWalletTelemetryService instance.
     */
    public InvoiceDisputeAuditService(DigitalWalletTelemetryService service) {
        this.telemetryService = (service == null) ? new DigitalWalletTelemetryService() : service;
    }

    /**
     * @description Audits a billing period by reconciling TenantEnrichedUsageEvent__dll telemetry
     *              and optional invoice-level credit totals against the supplied Order Form contract.
     * @param auditPeriod   Billing period formatted YYYY-MM.
     * @param contract      OrderFormContract baseline parameters.
     * @param persistResult True to persist records to FinOps_Invoice_Discrepancy__c in USER_MODE.
     * @return List of detected FinOps_Invoice_Discrepancy__c records flagged for human review.
     */
    public List<FinOps_Invoice_Discrepancy__c> auditPeriodAgainstOrderForm(
        String auditPeriod,
        OrderFormContract contract,
        Boolean persistResult
    ) {
        String safePeriod = normalizePeriod(auditPeriod);
        OrderFormContract safeContract = (contract == null) ? new OrderFormContract() : contract;
        List<FinOps_Invoice_Discrepancy__c> findings = new List<FinOps_Invoice_Discrepancy__c>();

        // 1. DLO Usage-Based Reconciliation — strictly gated on COMPLETE, error-free telemetry (MW-20).
        //    Page-2 failures, permission errors, stale reads, or >10,000-row truncations NEVER persist partial findings!
        DigitalWalletTelemetryService.TelemetryResult telResult = fetchCompletePeriodTelemetry(safePeriod);
        this.lastTelemetryStatus = telResult.status;
        this.lastTelemetryDetail = telResult.statusDetail;
        this.lastTelemetryComplete = (telResult.isComplete == true && telResult.hasMore != true
            && (telResult.status == 'OK' || telResult.status == 'NO_DATA'));
        if (this.lastTelemetryComplete) {
            findings.addAll(evaluateTelemetryRows(safePeriod, telResult.rows, safeContract));
        }

        // 2. Contracted-vs-Billed Period Totals Check — nets out row-attributed credit variances when DLO rows ran (MW-20 REV-0012).
        FinOps_Invoice_Discrepancy__c periodVariance =
            InvoiceDisputeAuditHelper.evaluateInvoiceTotalsVariance(safePeriod, safeContract, findings);
        if (periodVariance != null) {
            findings.add(periodVariance);
        }

        if (persistResult == true) {
            return persistDiscrepancies(findings);
        }
        return findings;
    }

    /**
     * @description Executes ONLY the independent contracted-vs-billed invoice totals comparison
     *              without depending on DLO row completeness (MW-20 separation).
     * @param auditPeriod Billing period formatted YYYY-MM.
     * @param contract    OrderFormContract containing contracted and billed period totals.
     * @return Potential discrepancy record if billed total exceeds contracted entitlement, else null.
     */
    public FinOps_Invoice_Discrepancy__c auditContractTotalsOnly(
        String auditPeriod,
        OrderFormContract contract
    ) {
        return InvoiceDisputeAuditHelper.evaluateInvoiceTotalsVariance(
            normalizePeriod(auditPeriod),
            (contract == null) ? new OrderFormContract() : contract
        );
    }

    private DigitalWalletTelemetryService.TelemetryResult fetchCompletePeriodTelemetry(String safePeriod) {
        Date startDate = parsePeriodStart(safePeriod);
        Date endDate = startDate.addMonths(1).addDays(-1);
        DigitalWalletTelemetryService.TelemetryQueryOptions opts =
            new DigitalWalletTelemetryService.TelemetryQueryOptions();
        opts.startDate = startDate;
        opts.endDate = endDate;
        opts.reconcileLateArrivals = true;
        if (Test.isRunningTest() && testPageSizeOverride != null) {
            opts.pageSize = testPageSizeOverride;
        }
        if (Test.isRunningTest() && testMaxPagesOverride != null) {
            opts.maxPages = testMaxPagesOverride;
        }
        Integer maxBatches = (Test.isRunningTest() && testMaxContinuationBatchesOverride != null)
            ? testMaxContinuationBatchesOverride
            : 4;
        return this.telemetryService.queryCompleteUsageTelemetry(opts, maxBatches);
    }

    /**
     * @description Pure deterministic reconciliation engine over telemetry rows for audit and testing.
     * @param auditPeriod Billing period YYYY-MM.
     * @param rows        Telemetry usage rows from TenantEnrichedUsageEvent__dll.
     * @param contract    Contractual Order Form rates.
     * @return List of FinOps_Invoice_Discrepancy__c findings with canonical SHA-256 digests.
     */
    public List<FinOps_Invoice_Discrepancy__c> evaluateTelemetryRows(
        String auditPeriod,
        List<DigitalWalletTelemetryService.TelemetryUsageRow> rows,
        OrderFormContract contract
    ) {
        return InvoiceDisputeAuditHelper.evaluateTelemetryRows(auditPeriod, rows, contract);
    }

    /**
     * @description Builds a canonical Invoice Review & Evidence Packet for selected discrepancy Ids.
     *              Enforces WITH USER_MODE + Security.stripInaccessible(AccessType.READABLE).
     * @param discrepancyIds Selected FinOps_Invoice_Discrepancy__c record Ids.
     * @param orderFormRef   Optional Order Form reference override.
     * @return DisputeEvidencePacket containing canonical SHA-256 digest, Markdown brief, and JSON payload.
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
            ORDER BY Id ASC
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

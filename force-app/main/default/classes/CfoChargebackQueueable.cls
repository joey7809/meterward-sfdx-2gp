/**
 * @description Monthly CFO Chargeback & Illustrative Contract Optimizer Queueable.
 *              Allocates Agentforce and Data 360 Flex Credit spend in USD by Department Cost Center
 *              and Business Unit (explicitly tracking UNATTRIBUTED usage), evaluates configurable
 *              ILLUSTRATIVE_ESTIMATE contract models (Flex PayGo/Commit vs Profile vs AELA),
 *              upserts idempotent FinOps_Chargeback_Snapshot__c records under USER_MODE,
 *              and exports Estimated Allocation CSV (FOCUS-Aligned — reconcile against vendor
 *              invoice before ERP import) with OWASP formula-injection protection.
 */
public with sharing class CfoChargebackQueueable implements Queueable, System.Finalizer {

    // Illustrative default modeling assumptions (configurable via ModelAssumptions — not contractual pricing)
    public static final Decimal PAYGO_USD_PER_CREDIT = 0.005;
    public static final Decimal COMMIT_PACK_DISCOUNT_PCT = 10.0;
    public static final Decimal COMMIT_PACK_DISCOUNT_RATE = 0.90;
    public static final Decimal COMMIT_PACK_ANNUAL_CREDIT_THRESHOLD = 10000000;
    public static final Decimal PROFILE_PRICING_ANNUAL_PER_SEAT_USD = 1500.00;
    public static final Decimal AELA_ENTERPRISE_ANNUAL_FLOOR_USD = 250000.00;
    public static final Integer DEFAULT_ESTIMATED_SEATS = 25;

    private final String snapshotPeriod;
    private final ModelAssumptions modelAssumptions;
    private final DigitalWalletTelemetryService telemetryService;

    /**
     * @description Configurable modeling assumptions for illustrative contract comparison (MW-18).
     */
    public class ModelAssumptions {
        /** @description Illustrative PayGo rate in USD per Flex Credit. */
        public Decimal payGoUsdPerCredit;
        /** @description Illustrative Commit Pack discount percentage (0-90). */
        public Decimal commitDiscountPct;
        /** @description Illustrative annual credit threshold to qualify for Commit Pack pricing. */
        public Decimal commitAnnualCreditThreshold;
        /** @description Illustrative annual per-seat cost for Profile Pricing (UE+). */
        public Decimal profileAnnualPerSeatUsd;
        /** @description Estimated number of licensed seats using Agentforce. */
        public Integer activeSeats;
        /** @description Illustrative annual floor threshold for an AELA Enterprise contract. */
        public Decimal aelaAnnualFloorUsd;
        /** @description Explicit basis tag (always ILLUSTRATIVE_ESTIMATE). */
        public String comparisonBasis;

        /**
         * @description Initializes illustrative default modeling assumptions.
         */
        public ModelAssumptions() {
            this.payGoUsdPerCredit = PAYGO_USD_PER_CREDIT;
            this.commitDiscountPct = COMMIT_PACK_DISCOUNT_PCT;
            this.commitAnnualCreditThreshold = COMMIT_PACK_ANNUAL_CREDIT_THRESHOLD;
            this.profileAnnualPerSeatUsd = PROFILE_PRICING_ANNUAL_PER_SEAT_USD;
            this.activeSeats = DEFAULT_ESTIMATED_SEATS;
            this.aelaAnnualFloorUsd = AELA_ENTERPRISE_ANNUAL_FLOOR_USD;
            this.comparisonBasis = CfoChargebackModelHelper.ILLUSTRATIVE_BASIS;
        }
    }

    /**
     * @description Illustrative contract comparison output across Flex, Profile Pricing, and AELA.
     */
    public class ContractComparison {
        /** @description Explicit basis tag distinguishing illustrative estimate from actual contract terms. */
        public String comparisonBasis;
        /** @description Human-readable summary of configurable assumptions used in this comparison. */
        public String assumptionsSummary;
        /** @description Illustrative annual spend under Pay-As-You-Go Flex Credits. */
        public Decimal flexPayGoAnnualUsd;
        /** @description Illustrative annual spend under discounted Flex Credit Commit Pack terms. */
        public Decimal flexCommitAnnualUsd;
        /** @description Illustrative annual spend under Profile Pricing UE+ per-seat licensing. */
        public Decimal profilePricingAnnualUsd;
        /** @description Illustrative annual floor threshold for an AELA Enterprise contract. */
        public Decimal aelaThresholdAnnualUsd;
        /** @description Lowest-cost illustrative commercial model code under configured assumptions. */
        public String recommendedModel;
        /** @description Illustrative annual USD savings relative to Pay-As-You-Go assumptions. */
        public Decimal estimatedAnnualSavingsUsd;
    }

    /**
     * @description Production constructor targeting YYYY-MM billing period with default assumptions.
     * @param period Billing period in YYYY-MM format (defaults to current UTC month).
     */
    public CfoChargebackQueueable(String period) {
        this(period, new ModelAssumptions(), new DigitalWalletTelemetryService());
    }

    /**
     * @description Dependency-injection constructor for custom seat count and mock telemetry testing.
     * @param period    Billing period in YYYY-MM format.
     * @param seatCount Active licensed seats for Profile Pricing UE+ comparison.
     * @param service   DigitalWalletTelemetryService instance.
     */
    public CfoChargebackQueueable(
        String period,
        Integer seatCount,
        DigitalWalletTelemetryService service
    ) {
        this(period, buildAssumptionsForSeats(seatCount), service);
    }

    /**
     * @description Full constructor accepting configurable ModelAssumptions and telemetry gateway.
     * @param period      Billing period in YYYY-MM format.
     * @param assumptions Configurable ModelAssumptions for illustrative contract modeling.
     * @param service     DigitalWalletTelemetryService instance.
     */
    public CfoChargebackQueueable(
        String period,
        ModelAssumptions assumptions,
        DigitalWalletTelemetryService service
    ) {
        this.snapshotPeriod = normalizePeriod(period);
        this.modelAssumptions = (assumptions == null) ? new ModelAssumptions() : assumptions;
        this.telemetryService = (service == null) ? new DigitalWalletTelemetryService() : service;
    }

    /**
     * @description Transaction Finalizer safeguarding monthly chargeback jobs against unhandled async failures.
     * @param fCtx Salesforce FinalizerContext.
     */
    public void execute(System.FinalizerContext fCtx) {
        if (fCtx == null
            || fCtx.getResult() != ParentJobResult.UNHANDLED_EXCEPTION
            || !Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
            return;
        }
        String errMsg = fCtx.getException() != null ? fCtx.getException().getMessage() : 'Unhandled chargeback failure';
        FinOps_Audit_Log__c errLog = new FinOps_Audit_Log__c(
            Bot_Api_Name__c = 'CFO_CHARGEBACK_FINALIZER',
            Event_Type__c = 'TELEMETRY_SYNC',
            Severity__c = 'WARNING',
            Action_Taken__c = 'Chargeback Queueable Finalizer recorded unhandled async exception.',
            Reason_Detail__c = String.isBlank(errMsg) ? 'Unknown exception' : errMsg.left(1000),
            Execution_Layer__c = 'LAYER_3_FORENSIC_AUDIT',
            Environment_Type__c = FinOpsGuardrailService.isSandboxOrg() ? 'SANDBOX' : 'PRODUCTION',
            Pulse_Count__c = 1,
            Latency_Ms__c = 0,
            Actor_User_Id__c = UserInfo.getUserId(),
            Occurred_At__c = Datetime.now()
        );
        SObjectAccessDecision dec = Security.stripInaccessible(
            AccessType.CREATABLE,
            new List<FinOps_Audit_Log__c>{ errLog }
        );
        Database.insert(dec.getRecords(), false, AccessLevel.USER_MODE);
    }

    /**
     * @description Computes monthly chargeback allocations and upserts FinOps_Chargeback_Snapshot__c in bulk.
     * @param context Salesforce QueueableContext.
     */
    public void execute(QueueableContext context) {
        System.attachFinalizer(this);
        Date periodStart = parsePeriodStart(this.snapshotPeriod);
        Date periodEnd = periodStart.addMonths(1).addDays(-1);

        List<DigitalWalletTelemetryService.TelemetryUsageRow> dloRows =
            this.telemetryService.getUsageTelemetryFromDlo(periodStart, periodEnd, null);

        CfoChargebackRollupHelper.RollupContext rollupCtx =
            CfoChargebackRollupHelper.collectRollups(periodStart, dloRows);
        if (rollupCtx.rollups.isEmpty()) {
            return;
        }

        List<FinOps_Chargeback_Snapshot__c> snapshotsToUpsert = CfoChargebackModelHelper.buildSnapshots(
            this.snapshotPeriod,
            this.modelAssumptions,
            rollupCtx.rollups.values()
        );
        CfoChargebackModelHelper.upsertSnapshots(snapshotsToUpsert);
    }

    /**
     * @description Evaluates illustrative annual cost across commercial models using default assumptions.
     * @param projectedAnnualCredits Projected annual Flex Credits volume.
     * @param activeSeats            Estimated active seats using Agentforce.
     * @return ContractComparison tagged ILLUSTRATIVE_ESTIMATE.
     */
    public static ContractComparison evaluateContractModels(
        Decimal projectedAnnualCredits,
        Integer activeSeats
    ) {
        return CfoChargebackModelHelper.evaluateContractModels(projectedAnnualCredits, activeSeats);
    }

    /**
     * @description Evaluates illustrative annual cost using configurable ModelAssumptions.
     * @param projectedAnnualCredits Projected annual Flex Credits volume.
     * @param assumptions            Configurable discount %, seat rate, seat count, and AELA floor.
     * @return ContractComparison tagged ILLUSTRATIVE_ESTIMATE.
     */
    public static ContractComparison evaluateContractModels(
        Decimal projectedAnnualCredits,
        ModelAssumptions assumptions
    ) {
        return CfoChargebackModelHelper.evaluateContractModels(projectedAnnualCredits, assumptions);
    }

    /**
     * @description Generates a FOCUS 1.0 aligned Estimated Allocation CSV string with
     *              BillingPeriodEnd and OWASP CSV Formula Injection neutralization.
     * @param snapshots List of FinOps_Chargeback_Snapshot__c records.
     * @return RFC 4180 compliant, formula-safe Estimated Allocation CSV text.
     */
    public static String generateFocusCsv(List<FinOps_Chargeback_Snapshot__c> snapshots) {
        return CfoChargebackModelHelper.generateFocusCsv(snapshots);
    }

    /**
     * @description Neutralizes CSV formula injection (=, +, -, @, tab, CR) and applies RFC 4180 quoting.
     * @param rawCell Untrusted cell value.
     * @return Safe CSV cell token.
     */
    @TestVisible
    private static String escapeCsvCell(String rawCell) {
        return CfoChargebackModelHelper.escapeCsvCell(rawCell);
    }

    private static ModelAssumptions buildAssumptionsForSeats(Integer seatCount) {
        ModelAssumptions cfg = new ModelAssumptions();
        if (seatCount != null && seatCount > 0) {
            cfg.activeSeats = seatCount;
        }
        return cfg;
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

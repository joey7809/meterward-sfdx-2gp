/**
 * @description Monthly CFO Chargeback & Contract Optimizer Queueable.
 *              Allocates Agentforce and Data 360 Flex Credit spend in USD by Department Cost Center
 *              and Business Unit, compares 3 Salesforce commercial contract models
 *              (Flex Credits PayGo/Commit vs Profile Pricing UE+ vs AELA Enterprise),
 *              upserts idempotent FinOps_Chargeback_Snapshot__c records under USER_MODE,
 *              and exports FOCUS 1.0 / NetSuite / SAP GL CSV with formula-injection protection.
 */
public with sharing class CfoChargebackQueueable implements Queueable, System.Finalizer {

    // Calibrated to official 2026 Salesforce Flex Credit rate card (500 USD per 100k credits)
    public static final Decimal PAYGO_USD_PER_CREDIT = 0.005;
    public static final Decimal COMMIT_PACK_DISCOUNT_RATE = 0.90;
    public static final Decimal COMMIT_PACK_ANNUAL_CREDIT_THRESHOLD = 10000000;
    public static final Decimal PROFILE_PRICING_ANNUAL_PER_SEAT_USD = 1500.00;
    public static final Decimal AELA_ENTERPRISE_ANNUAL_FLOOR_USD = 250000.00;
    public static final Integer DEFAULT_ESTIMATED_SEATS = 25;

    private final String snapshotPeriod;
    private final Integer licensedAgentSeats;
    private final DigitalWalletTelemetryService telemetryService;

    /**
     * @description Contract comparison output comparing Flex Credits vs Profile Pricing vs AELA.
     */
    public class ContractComparison {
        /**
         * @description Projected annual spend under Pay-As-You-Go Flex Credits.
         */
        @AuraEnabled public Decimal flexPayGoAnnualUsd { get; set; }
        /**
         * @description Projected annual spend under discounted Flex Credit Commit Pack terms.
         */
        @AuraEnabled public Decimal flexCommitAnnualUsd { get; set; }
        /**
         * @description Projected annual spend under Profile Pricing UE+ per-seat licensing.
         */
        @AuraEnabled public Decimal profilePricingAnnualUsd { get; set; }
        /**
         * @description Annual floor threshold for an AELA Enterprise contract.
         */
        @AuraEnabled public Decimal aelaThresholdAnnualUsd { get; set; }
        /**
         * @description Lowest-cost recommended Salesforce commercial contract model code.
         */
        @AuraEnabled public String recommendedModel { get; set; }
        /**
         * @description Estimated annual USD savings relative to Pay-As-You-Go Flex Credits.
         */
        @AuraEnabled public Decimal estimatedAnnualSavingsUsd { get; set; }
    }

    /**
     * @description Production constructor targeting YYYY-MM billing period.
     * @param period Billing period in YYYY-MM format (defaults to current UTC month).
     */
    public CfoChargebackQueueable(String period) {
        this(period, DEFAULT_ESTIMATED_SEATS, new DigitalWalletTelemetryService());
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
        this.snapshotPeriod = normalizePeriod(period);
        this.licensedAgentSeats = (seatCount == null || seatCount <= 0) ? DEFAULT_ESTIMATED_SEATS : seatCount;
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
            Event_Type__c = 'DIGITAL_WALLET_SYNC',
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
            this.licensedAgentSeats,
            rollupCtx.rollups.values()
        );
        CfoChargebackModelHelper.upsertSnapshots(snapshotsToUpsert);
    }

    /**
     * @description Evaluates annual cost across Flex Credits PayGo, Flex Commit Pack,
     *              Profile Pricing (UE+ per-seat), and AELA Enterprise thresholds.
     * @param projectedAnnualCredits Projected annual Flex Credits volume.
     * @param activeSeats            Estimated active seats using Agentforce.
     * @return ContractComparison with lowest-cost contractual recommendation and savings.
     */
    public static ContractComparison evaluateContractModels(
        Decimal projectedAnnualCredits,
        Integer activeSeats
    ) {
        return CfoChargebackModelHelper.evaluateContractModels(projectedAnnualCredits, activeSeats);
    }

    /**
     * @description Generates a FinOps FOCUS 1.0 / NetSuite / SAP GL compatible CSV string
     *              with OWASP CSV Formula Injection neutralization.
     * @param snapshots List of FinOps_Chargeback_Snapshot__c records.
     * @return RFC 4180 compliant, formula-safe CSV text.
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

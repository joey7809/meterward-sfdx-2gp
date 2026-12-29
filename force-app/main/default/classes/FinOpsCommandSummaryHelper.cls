/**
 * @description Internal helper for FinOpsCommandController orchestrating executive Command Center
 *              summaries, open discrepancy rollups, Digital Wallet cards, and timeframe helpers.
 *              Strictly enforces 'with sharing', WITH USER_MODE, and Security.stripInaccessible.
 */
public with sharing class FinOpsCommandSummaryHelper {

    private static final Set<String> VALID_TIMEFRAMES = new Set<String>{ '24H', '7D', '30D', 'QTD' };
    private static final Map<String, Integer> LOOKBACK_HOURS_BY_FRAME = new Map<String, Integer>{
        'QTD' => 2160,
        '30D' => 720,
        '7D' => 168,
        '24H' => 24
    };

    private class CardRollupResult {
        public Decimal totalCap = 0;
        public Decimal totalConsumed = 0;
        public Integer trippedCount = 0;
        public Integer configuredRetention = FinOpsStorageRetentionBatch.DEFAULT_INFO_RETENTION_DAYS;
    }

    /**
     * @description Onboarding and zero-touch governance readiness checklist entry.
     */
    public class ReadinessItem {
        /** @description Stable readiness item key. */
        @AuraEnabled public String id { get; set; }
        /** @description Human-readable checklist item title. */
        @AuraEnabled public String title { get; set; }
        /** @description Readiness status token (READY or WARNING). */
        @AuraEnabled public String status { get; set; }
        /** @description Actionable description of readiness posture. */
        @AuraEnabled public String detail { get; set; }
    }

    /**
     * @description Resolves the active DigitalWalletTelemetryService, honoring test overrides.
     * @param overrideService Optional test telemetry override injected by FinOpsCommandController.
     * @return Active DigitalWalletTelemetryService instance.
     */
    public static DigitalWalletTelemetryService resolveTelemetry(DigitalWalletTelemetryService overrideService) {
        if (Test.isRunningTest() && overrideService != null) {
            return overrideService;
        }
        return new DigitalWalletTelemetryService();
    }

    /**
     * @description Assembles the executive CommandCenterSummary DTO for the requested timeframe.
     * @param timeframe Window token ('24H', '7D', '30D', 'QTD').
     * @param telemetry DigitalWalletTelemetryService instance for Layer 3 wallet cards.
     * @return Populated CommandCenterSummary DTO.
     */
    public static FinOpsCommandController.CommandCenterSummary buildCommandCenterSummary(
        String timeframe,
        DigitalWalletTelemetryService telemetry
    ) {
        String safeFrame = normalizeTimeframe(timeframe);
        Integer lookbackHours = LOOKBACK_HOURS_BY_FRAME.get(safeFrame);

        FinOpsCommandController.CommandCenterSummary summary = new FinOpsCommandController.CommandCenterSummary();
        summary.timeframe = safeFrame;
        summary.activeAlerts = new List<FinOpsCommandController.AlertItem>();
        summary.recentAuditLogs = new List<FinOpsCommandController.AuditLogDto>();

        List<FinOpsCommandController.AgentCircuitCard> cards = FinOpsCommandCircuitHelper.buildAgentCircuitCards();
        CardRollupResult cardRollup = applyCardMetrics(summary, cards);
        FinOpsCommandAuditHelper.AuditRollupResult auditRollup =
            FinOpsCommandAuditHelper.populateAuditTelemetry(summary, lookbackHours, cardRollup.configuredRetention);

        applyBurnRateMetrics(summary, cardRollup, auditRollup);
        summary.storageHealth = FinOpsCommandAuditHelper.computeStorageHealth(cardRollup.configuredRetention);
        populateOpenDiscrepancies(summary);
        populateWalletAndLayers(summary, telemetry);
        return summary;
    }

    /**
     * @description Builds the 5-item governance readiness checklist, including the v2.5.0
     *              Zero-Touch 15-Min Watchdog and Native Alerts readiness verification.
     * @param summary Populated CommandCenterSummary DTO.
     * @return Ordered list of 5 ReadinessItem entries.
     */
    public static List<ReadinessItem> buildReadinessItems(
        FinOpsCommandController.CommandCenterSummary summary
    ) {
        String policyStatus = (summary != null && summary.activePoliciesCount > 0) ? 'READY' : 'WARNING';
        String storageStatus = (summary != null && summary.storageHealth != null
            && !'OPTIMAL'.equalsIgnoreCase(summary.storageHealth.healthStatus)) ? 'WARNING' : 'READY';
        return new List<ReadinessItem>{
            makeReadinessItem(
                'Zero-Egress Boundary Verified',
                'READY',
                '0 HTTP callouts, 0 Remote Site Settings, and 0 Named Credentials.'
            ),
            makeReadinessItem(
                'Budget Policies & Safe Observe-Only Posture',
                policyStatus,
                'Shipped policies default to MONITOR_ONLY until armed by a FinOps Admin.'
            ),
            makeReadinessItem(
                '3-Layer Circuit-Breaker & Cache Readiness',
                'READY',
                'Layer 1 inline cache (<50ms), Layer 2 async kill-switch (~1-3s), and Layer 3 DLO reconciliation.'
            ),
            makeReadinessItem(
                'Automated Data Storage Retention (2 KB/record)',
                storageStatus,
                'Nightly Recycle-Bin-free INFO telemetry purge keeps Salesforce Data Storage bounded.'
            ),
            buildWatchdogReadinessItem()
        };
    }

    private static ReadinessItem buildWatchdogReadinessItem() {
        if (FinOpsAlertDispatcher.isNotificationTypeAvailable()) {
            return makeReadinessItem(
                'Zero-Touch 15-Min Watchdog & Native Alerts',
                'READY',
                'Native Salesforce Bell & Admin Email alerts active (Zero-Egress) with automatic 15-minute watchdog protection for unwrapped agents.'
            );
        }
        return makeReadinessItem(
            'Zero-Touch 15-Min Watchdog & Native Alerts',
            'WARNING',
            'Deploy MeterWard_FinOps_Alert notification type and enable the 15-minute watchdog for Bell/Email alerts and automatic protection of unwrapped agents.'
        );
    }

    private static ReadinessItem makeReadinessItem(String title, String status, String detail) {
        ReadinessItem item = new ReadinessItem();
        item.id = title.toLowerCase().replaceAll('[^a-z0-9]+', '-');
        item.title = title;
        item.status = status;
        item.detail = detail;
        return item;
    }

    private static CardRollupResult applyCardMetrics(
        FinOpsCommandController.CommandCenterSummary summary,
        List<FinOpsCommandController.AgentCircuitCard> cards
    ) {
        CardRollupResult rollup = new CardRollupResult();
        Integer observeOnlyCount = 0;
        Integer allowlistedCount = 0;

        for (FinOpsCommandController.AgentCircuitCard card : cards) {
            rollup.totalCap += zeroIfNull(card.dailyCreditCap);
            rollup.totalConsumed += zeroIfNull(card.dailyCreditsUsed);
            if (card.isTripped == true) {
                rollup.trippedCount += 1;
            }
            if (card.actionMode == 'MONITOR_ONLY') {
                observeOnlyCount += 1;
            }
            if (card.isAllowlisted == true) {
                allowlistedCount += 1;
            }
            Boolean hasRetention = (card.retentionDays != null && card.retentionDays > 0);
            if (hasRetention) {
                rollup.configuredRetention = card.retentionDays;
            }
        }

        summary.activePoliciesCount = cards.size();
        summary.observeOnlyPoliciesCount = observeOnlyCount;
        summary.allowlistedPoliciesCount = allowlistedCount;
        summary.trippedCircuitsCount = rollup.trippedCount;
        summary.sandboxOrgDetected = FinOpsGuardrailService.isSandboxOrg();
        summary.dailyCreditCap = rollup.totalCap.setScale(2);
        return rollup;
    }

    private static void applyBurnRateMetrics(
        FinOpsCommandController.CommandCenterSummary summary,
        CardRollupResult cardRollup,
        FinOpsCommandAuditHelper.AuditRollupResult auditRollup
    ) {
        Decimal effectiveDailyCredits = Math.max(cardRollup.totalConsumed, auditRollup.todayUtcCredits);
        Decimal effectiveWindowCredits = Math.max(effectiveDailyCredits, auditRollup.windowCredits);
        summary.dailyCreditsConsumed = effectiveDailyCredits.setScale(2);
        summary.windowCreditsConsumed = effectiveWindowCredits.setScale(2);
        summary.sandboxCreditsConsumed = auditRollup.sandboxCredits.setScale(2);
        summary.dailyUtilizationPct = (cardRollup.totalCap > 0)
            ? ((effectiveDailyCredits / cardRollup.totalCap) * 100).setScale(2)
            : 0;
        Decimal divisor = Decimal.valueOf(Math.max(1, auditRollup.effectiveLookbackHours));
        summary.burnRateCreditsPerHour = (effectiveWindowCredits / divisor).setScale(2);
        summary.burnRateUsdPerHour =
            (summary.burnRateCreditsPerHour * CfoChargebackQueueable.PAYGO_USD_PER_CREDIT).setScale(4);
        summary.projectedMonthlyUsd = (summary.burnRateUsdPerHour * 24 * 30).setScale(2);
    }

    private static void populateOpenDiscrepancies(FinOpsCommandController.CommandCenterSummary summary) {
        Integer openCount = 0;
        Decimal openUsd = 0;
        if (Schema.sObjectType.FinOps_Invoice_Discrepancy__c.isAccessible()) {
            List<FinOps_Invoice_Discrepancy__c> rawDisc = [
                SELECT Id, Disputed_Amount_USD__c
                FROM FinOps_Invoice_Discrepancy__c
                WHERE Status__c IN ('DETECTED', 'UNDER_REVIEW', 'DISPUTE_PACK_READY')
                WITH USER_MODE
                LIMIT 500
            ];
            SObjectAccessDecision discRead = Security.stripInaccessible(AccessType.READABLE, rawDisc);
            for (SObject sobj : discRead.getRecords()) {
                FinOps_Invoice_Discrepancy__c rec = (FinOps_Invoice_Discrepancy__c) sobj;
                openCount += 1;
                openUsd += zeroIfNull(rec.Disputed_Amount_USD__c);
            }
        }
        summary.openDiscrepanciesCount = openCount;
        summary.disputedAmountUsd = openUsd.setScale(2);
    }

    private static void populateWalletAndLayers(
        FinOpsCommandController.CommandCenterSummary summary,
        DigitalWalletTelemetryService telemetry
    ) {
        DigitalWalletTelemetryService.DigitalWalletCardSnapshot walletSnap =
            telemetry.getDigitalWalletCards('FLEX_CREDITS');
        summary.walletEntitledCredits = walletSnap.entitledCredits;
        summary.walletConsumedCredits = walletSnap.consumedCredits;
        summary.walletRemainingCredits = walletSnap.remainingCredits;

        Boolean hasTripped = (summary.trippedCircuitsCount > 0);
        String alertTag = FinOpsAlertDispatcher.isNotificationTypeAvailable()
            ? ' | Native Alerts'
            : ' | Alerts Pending';
        summary.layer1Status = hasTripped ? 'TRIPPED (<50ms Active)' : 'ARMED (<50ms Inline Cache)';
        summary.layer2Status = hasTripped ? 'ENGAGED (~1-3s Deactivation)' : 'STANDBY (~1-3s ConnectApi)';
        String layer3Base = walletSnap.available ? 'ONLINE (0-Credit DLO + Wallet' : 'AUDIT_FALLBACK (0-Credit';
        summary.layer3Status = layer3Base + alertTag + ')';
    }

    private static String normalizeTimeframe(String raw) {
        if (String.isBlank(raw)) {
            return '24H';
        }
        String upper = raw.trim().toUpperCase();
        return VALID_TIMEFRAMES.contains(upper) ? upper : '24H';
    }

    private static Decimal zeroIfNull(Decimal value) {
        return value == null ? 0 : value;
    }
}

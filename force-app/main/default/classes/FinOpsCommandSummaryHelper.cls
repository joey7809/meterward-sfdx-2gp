/**
 * @description Internal helper for FinOpsCommandController orchestrating executive Command Center
 *              summaries, truthful policy posture counts (separating Observe-Only vs Enforced
 *              Hard-Stop vs Allowlisted), server-verified Readiness Checklist delegation,
 *              Digital Wallet DTO mapping, and calendar-quarter QTD support (MW-22, MW-23, MW-25).
 */
public with sharing class FinOpsCommandSummaryHelper {

    private static final Set<String> VALID_TIMEFRAMES = new Set<String>{ '24H', '7D', '30D', 'QTD' };
    private static final Set<String> HARD_STOP_MODES = new Set<String>{ 'HARD_STOP', 'HARD_STOP_AND_KILL' };

    private class CardRollupResult {
        public Decimal totalCap = 0;
        public Decimal totalConsumed = 0;
        public Integer trippedCount = 0;
        public Integer configuredRetention = FinOpsStorageRetentionBatch.DEFAULT_INFO_RETENTION_DAYS;
        public String cachePosture = 'UNVERIFIED';
    }

    /**
     * @description Resolves the active DigitalWalletTelemetryService, honoring test overrides.
     * @param overrideService Optional test telemetry override injected by FinOpsCommandController.
     * @return Active DigitalWalletTelemetryService instance.
     */
    public static DigitalWalletTelemetryService resolveTelemetry(DigitalWalletTelemetryService overrideService) {
        return (Test.isRunningTest() && overrideService != null)
            ? overrideService
            : new DigitalWalletTelemetryService();
    }

    /**
     * @description Assembles the top-level FinOpsCommandSummaryDto for the requested timeframe.
     * @param timeframe Window token ('24H', '7D', '30D', 'QTD').
     * @param telemetry DigitalWalletTelemetryService instance for Layer 3 wallet cards.
     * @return Populated FinOpsCommandSummaryDto.
     */
    public static FinOpsCommandSummaryDto buildCommandCenterSummary(
        String timeframe,
        DigitalWalletTelemetryService telemetry
    ) {
        String safeFrame = normalizeTimeframe(timeframe);
        FinOpsCommandSummaryDto summary = new FinOpsCommandSummaryDto();
        summary.timeframe = safeFrame;
        summary.activeAlerts = new List<FinOpsAlertItemDto>();
        summary.recentAuditLogs = new List<FinOpsAuditLogDto>();

        List<FinOpsAgentCircuitCardDto> cards = FinOpsCommandCircuitHelper.buildAgentCircuitCards();
        CardRollupResult cardRollup = applyCardMetrics(summary, cards);
        FinOpsCommandAuditHelper.AuditRollupResult auditRollup =
            FinOpsCommandAuditHelper.populateAuditTelemetry(summary, safeFrame, cardRollup.configuredRetention);

        applyBurnRateMetrics(summary, cardRollup, auditRollup);
        summary.storageHealth = FinOpsCommandAuditHelper.computeStorageHealth(cardRollup.configuredRetention);
        populateOpenDiscrepancies(summary);
        populateWalletAndLayers(summary, telemetry);
        summary.readinessItems = FinOpsReadinessItemDto.evaluateChecklist(summary, cardRollup.cachePosture);
        return summary;
    }

    /**
     * @description Builds the 5-item governance readiness checklist from real live org checks.
     * @param summary Populated FinOpsCommandSummaryDto.
     * @return Ordered list of 5 top-level FinOpsReadinessItemDto entries.
     */
    public static List<FinOpsReadinessItemDto> buildReadinessItems(FinOpsCommandSummaryDto summary) {
        return FinOpsReadinessItemDto.evaluateChecklist(summary, 'UNVERIFIED');
    }

    private static CardRollupResult applyCardMetrics(
        FinOpsCommandSummaryDto summary,
        List<FinOpsAgentCircuitCardDto> cards
    ) {
        CardRollupResult rollup = new CardRollupResult();
        summary.observeOnlyPoliciesCount = 0;
        summary.enforcedHardStopCount = 0;
        summary.allowlistedPoliciesCount = 0;
        Boolean sawFallback = false;

        for (FinOpsAgentCircuitCardDto card : cards) {
            rollup.totalCap += zeroIfNull(card.dailyCreditCap);
            rollup.totalConsumed += zeroIfNull(card.dailyCreditsUsed);
            rollup.configuredRetention = Math.max(rollup.configuredRetention, zeroIfNull(card.retentionDays).intValue());
            sawFallback = sawFallback || !'PLATFORM_CACHE'.equalsIgnoreCase(card.cacheSource);
            tallyCardPosture(card, summary, rollup);
        }
        rollup.cachePosture = cards.isEmpty() ? 'UNVERIFIED' : (sawFallback ? 'FALLBACK' : 'HEALTHY');
        summary.activePoliciesCount = cards.size();
        summary.trippedCircuitsCount = rollup.trippedCount;
        summary.sandboxOrgDetected = FinOpsGuardrailService.isSandboxOrg();
        summary.dailyCreditCap = rollup.totalCap.setScale(2);
        return rollup;
    }

    private static void tallyCardPosture(
        FinOpsAgentCircuitCardDto card,
        FinOpsCommandSummaryDto summary,
        CardRollupResult rollup
    ) {
        if (card.isTripped == true) {
            rollup.trippedCount += 1;
        }
        if (card.isAllowlisted == true) {
            summary.allowlistedPoliciesCount += 1;
        } else if (HARD_STOP_MODES.contains(card.actionMode)) {
            summary.enforcedHardStopCount += 1;
        } else {
            summary.observeOnlyPoliciesCount += 1;
        }
    }

    private static void applyBurnRateMetrics(
        FinOpsCommandSummaryDto summary,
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

    private static void populateOpenDiscrepancies(FinOpsCommandSummaryDto summary) {
        Integer openCount = 0;
        Decimal openUsd = 0;
        if (Schema.sObjectType.FinOps_Invoice_Discrepancy__c.isAccessible()) {
            List<FinOps_Invoice_Discrepancy__c> rawDisc = [
                SELECT Id, Disputed_Amount_USD__c
                FROM FinOps_Invoice_Discrepancy__c
                WHERE Status__c IN ('DETECTED', 'UNDER_REVIEW', 'DISPUTE_PACK_READY', 'SUBMITTED_TO_VENDOR')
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
        FinOpsCommandSummaryDto summary,
        DigitalWalletTelemetryService telemetry
    ) {
        DigitalWalletTelemetryService.DigitalWalletCardSnapshot snap =
            telemetry.getDigitalWalletCards('FLEX_CREDITS');
        if (snap == null) {
            snap = new DigitalWalletTelemetryService.DigitalWalletCardSnapshot();
        }
        FinOpsWalletCardDto walletDto = new FinOpsWalletCardDto();
        walletDto.available = (snap.available == true);
        walletDto.cardType = String.isBlank(snap.cardType) ? 'FLEX_CREDITS' : snap.cardType;
        walletDto.status = walletDto.available ? 'VERIFIED' : 'UNVERIFIED';
        walletDto.entitledCredits = zeroIfNull(snap.entitledCredits);
        walletDto.consumedCredits = zeroIfNull(snap.consumedCredits);
        walletDto.remainingCredits = zeroIfNull(snap.remainingCredits);
        walletDto.burnPercentage = zeroIfNull(snap.burnPercentage);
        walletDto.statusNote = String.isBlank(snap.statusNote) ? 'Digital Wallet telemetry unverified.' : snap.statusNote;
        walletDto.retrievedAt = snap.retrievedAt;
        summary.wallet = walletDto;
        applyLayerStatuses(summary, walletDto);
    }

    private static void applyLayerStatuses(FinOpsCommandSummaryDto summary, FinOpsWalletCardDto walletDto) {
        Boolean hasTripped = (summary.trippedCircuitsCount > 0);
        Boolean hasEnforced = (summary.enforcedHardStopCount > 0);
        summary.layer1Status = hasTripped
            ? 'TRIPPED (Inline Guard Active)'
            : (hasEnforced ? 'ENFORCED (' + summary.enforcedHardStopCount + ' Hard-Stop)' : 'OBSERVE_ONLY');
        summary.layer2Status = hasTripped
            ? 'KILL_REQUESTED (Pending BotVersion Confirmation)'
            : (hasEnforced ? 'STANDBY (Async BotVersion Queue)' : 'OBSERVE_ONLY (Auto-Kill Inactive)');
        summary.layer3Status = walletDto.available
            ? 'ONLINE (DLO + Digital Wallet)'
            : 'AUDIT_FALLBACK (Wallet Unverified)';
    }

    private static String normalizeTimeframe(String raw) {
        String upper = String.isBlank(raw) ? '24H' : raw.trim().toUpperCase();
        return VALID_TIMEFRAMES.contains(upper) ? upper : '24H';
    }

    private static Decimal zeroIfNull(Decimal value) {
        return value == null ? 0 : value;
    }
}

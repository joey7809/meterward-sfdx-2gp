/**
 * @description Lightning Web Component (SLDS 2 / Cosmos) Apex Command Controller.
 *              Strictly enforces 'with sharing', WITH USER_MODE queries, Security.stripInaccessible,
 *              and custom/native permission checks for every LWC endpoint:
 *              - finOpsCommandCenter
 *              - agentCircuitBreakerCard
 *              - cfoChargebackMatrix
 *              - invoiceDisputeAuditor
 *              MW-22: All @AuraEnabled methods exclusively use top-level FinOps*Dto classes
 *              (zero inner DTO classes exposed to Lightning Web Components).
 */
public with sharing class FinOpsCommandController {

    @TestVisible
    private static DigitalWalletTelemetryService testTelemetryServiceOverride;

    /**
     * @description Executive Command Center summary feeding finOpsCommandCenter LWC.
     * @param timeframe Window token ('24H', '7D', '30D', 'QTD').
     * @return FinOpsCommandSummaryDto with KPIs, honest posture, readiness checks, wallet, and alerts.
     */
    @AuraEnabled(cacheable=true)
    public static FinOpsCommandSummaryDto getCommandCenterSummary(String timeframe) {
        try {
            return FinOpsCommandSummaryHelper.buildCommandCenterSummary(
                timeframe,
                FinOpsCommandSummaryHelper.resolveTelemetry(testTelemetryServiceOverride)
            );
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to load FinOps Command Center summary.');
        }
    }

    /**
     * @description Returns per-agent circuit breaker cards for agentCircuitBreakerCard LWC.
     * @return List of top-level FinOpsAgentCircuitCardDto records.
     */
    @AuraEnabled(cacheable=true)
    public static List<FinOpsAgentCircuitCardDto> getAgentCircuitCards() {
        try {
            return FinOpsCommandCircuitHelper.buildAgentCircuitCards();
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to load Agent Circuit Breaker cards.');
        }
    }

    /**
     * @description 1-click Emergency Kill Switch request from agentCircuitBreakerCard LWC.
     *              Flags Layer 1 inline block and enqueues Layer 2 async deactivation
     *              (returns REQUESTED pending BotVersion.Status confirmation).
     * @param botApiName   Target Bot API Name.
     * @param botVersionId Optional 18-char BotVersion Id.
     * @param reason       Operator incident reason.
     * @return FinOpsCircuitActionDto reporting REQUESTED status and correlation Id.
     */
    @AuraEnabled
    public static FinOpsCircuitActionDto triggerEmergencyKillSwitch(
        String botApiName,
        String botVersionId,
        String reason
    ) {
        try {
            return FinOpsCommandCircuitHelper.executeEmergencyKillSwitch(botApiName, botVersionId, reason);
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Failed to request Emergency Kill Switch.');
        }
    }

    /**
     * @description Resets Layer 1 cache and Custom Setting circuit breaker state.
     * @param botApiName    Target Bot API Name.
     * @param justification Required operator audit justification.
     * @return FinOpsCircuitActionDto confirming local Layer 1 circuit reset.
     */
    @AuraEnabled
    public static FinOpsCircuitActionDto resetCircuitBreaker(String botApiName, String justification) {
        try {
            return FinOpsCommandCircuitHelper.executeCircuitReset(botApiName, justification);
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Failed to reset circuit breaker.');
        }
    }

    /**
     * @description Loads monthly CFO Chargeback Matrix and illustrative contract comparison.
     * @param billingPeriod Target YYYY-MM period (defaults to current UTC month).
     * @return FinOpsChargebackMatrixDto with department rows, unattributed totals, and CSV.
     */
    @AuraEnabled(cacheable=true)
    public static FinOpsChargebackMatrixDto getChargebackMatrix(String billingPeriod) {
        try {
            return FinOpsCommandFinanceHelper.buildChargebackMatrix(billingPeriod);
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to load CFO Chargeback Matrix.');
        }
    }

    /**
     * @description Exports formula-safe Estimated Allocation CSV (FOCUS-Aligned) for a billing period.
     * @param billingPeriod Target YYYY-MM period.
     * @return Formula-safe CSV string with BillingPeriodStart and exclusive BillingPeriodEnd.
     */
    @AuraEnabled(cacheable=true)
    public static String exportChargebackCsv(String billingPeriod) {
        try {
            return FinOpsCommandFinanceHelper.exportChargebackCsv(billingPeriod);
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to export Estimated Allocation CSV.');
        }
    }

    /**
     * @description Enqueues an on-demand monthly chargeback calculation job (Admin only).
     * @param billingPeriod Target YYYY-MM period.
     * @return AsyncApexJob Id of the enqueued CfoChargebackQueueable.
     */
    @AuraEnabled
    public static Id runChargebackNow(String billingPeriod) {
        try {
            String safePeriod = FinOpsCommandFinanceHelper.validateAndNormalizeChargebackPeriod(billingPeriod);
            return System.enqueueJob(new CfoChargebackQueueable(safePeriod));
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to enqueue CFO Chargeback job.');
        }
    }

    /**
     * @description Enqueues an on-demand storage retention purge batch (Admin only, >= 35d floor).
     * @param retentionDays Number of days to retain INFO telemetry logs (clamped >= 35).
     * @return AsyncApexJob Id of the enqueued FinOpsStorageRetentionBatch.
     */
    @AuraEnabled
    public static Id runStoragePurgeNow(Integer retentionDays) {
        try {
            return FinOpsCommandAuditHelper.enqueueStoragePurge(retentionDays);
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to enqueue storage retention purge batch.');
        }
    }

    /**
     * @description Runs an on-demand anomaly watchdog scan across active agents (Admin only).
     * @return Count of anomalies evaluated by FinOpsAnomalyWatchdogScheduler.
     */
    @AuraEnabled
    public static Integer runWatchdogScanNow() {
        try {
            return FinOpsCommandAuditHelper.executeWatchdogScan();
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to run Watchdog anomaly scan.');
        }
    }

    /**
     * @description Idempotently schedules the 15-minute anomaly watchdog jobs (Admin only).
     * @return Number of 15-minute watchdog CronTrigger jobs scheduled.
     */
    @AuraEnabled
    public static Integer scheduleWatchdogNow() {
        try {
            return FinOpsCommandAuditHelper.scheduleWatchdog();
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to schedule 15-minute Watchdog.');
        }
    }

    /**
     * @description Queries invoice variance records for invoiceDisputeAuditor LWC under USER_MODE.
     * @param invoicePeriod Optional YYYY-MM period filter (blank returns latest 200 across periods).
     * @return List of top-level FinOpsInvoiceDiscrepancyDto records.
     */
    @AuraEnabled(cacheable=true)
    public static List<FinOpsInvoiceDiscrepancyDto> getInvoiceDiscrepancies(String invoicePeriod) {
        try {
            return FinOpsCommandFinanceHelper.fetchInvoiceDiscrepancies(invoicePeriod);
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to load invoice variance records.');
        }
    }

    /**
     * @description Production invoice reconciliation endpoint (MW-20) reconciling a billing period's
     *              DLO telemetry and optional invoice-level totals against Order Form parameters,
     *              propagating explicit telemetry status and completeness to LWC.
     * @param invoicePeriod     Target YYYY-MM billing period.
     * @param orderFormRef      Customer Order Form reference identifier.
     * @param contractedCredits Optional Order Form contracted credit baseline for the period.
     * @param billedCredits     Optional vendor invoice billed credit total for the period.
     * @param unitPriceUsd      Optional contracted USD unit price per Flex Credit.
     * @return FinOpsReconciliationResultDto carrying telemetryStatus, telemetryComplete, and findings.
     */
    @AuraEnabled
    public static FinOpsReconciliationResultDto runInvoiceReconciliation(
        String invoicePeriod,
        String orderFormRef,
        Decimal contractedCredits,
        Decimal billedCredits,
        Decimal unitPriceUsd
    ) {
        try {
            FinOpsCommandFinanceHelper.ReconciliationInput input =
                new FinOpsCommandFinanceHelper.ReconciliationInput();
            input.invoicePeriod = invoicePeriod;
            input.orderFormRef = orderFormRef;
            input.contractedCredits = contractedCredits;
            input.billedCredits = billedCredits;
            input.unitPriceUsd = unitPriceUsd;
            return FinOpsCommandFinanceHelper.runPeriodReconciliation(
                input,
                FinOpsCommandSummaryHelper.resolveTelemetry(testTelemetryServiceOverride)
            );
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to run period invoice reconciliation.');
        }
    }

    /**
     * @description Builds a canonical Invoice Review & Evidence Packet for selected discrepancies.
     * @param discrepancyIds List of FinOps_Invoice_Discrepancy__c record Ids.
     * @param orderFormRef   Order Form reference string.
     * @return FinOpsDisputePacketDto ready for display or LWS-safe export in invoiceDisputeAuditor LWC.
     */
    @AuraEnabled
    public static FinOpsDisputePacketDto generateDisputeEvidencePacket(
        List<Id> discrepancyIds,
        String orderFormRef
    ) {
        try {
            return FinOpsCommandFinanceHelper.buildDisputeEvidencePacket(
                discrepancyIds,
                orderFormRef,
                FinOpsCommandSummaryHelper.resolveTelemetry(testTelemetryServiceOverride)
            );
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to build Invoice Review Evidence Packet.');
        }
    }

    private static AuraHandledException toSafeAuraException(Exception ex, String fallbackMessage) {
        if (ex instanceof AuraHandledException) {
            return (AuraHandledException) ex;
        }
        return FinOpsCommandFinanceHelper.newAuraException(fallbackMessage);
    }
}

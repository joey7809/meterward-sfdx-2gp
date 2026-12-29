/**
 * @description Lightning Web Component (SLDS 2 / Cosmos) Apex Command Controller.
 *              Strictly enforces 'with sharing', WITH USER_MODE queries, Security.stripInaccessible,
 *              and custom/native permission checks for every LWC endpoint:
 *              - finOpsCommandCenter
 *              - agentCircuitBreakerCard
 *              - cfoChargebackMatrix
 *              - invoiceDisputeAuditor
 *              100% On-Platform Zero-Egress: zero external callouts, namespace-safe DTO contracts.
 */
public with sharing class FinOpsCommandController {

    @TestVisible
    private static DigitalWalletTelemetryService testTelemetryServiceOverride;

    /**
     * @description Active alert item displayed in the Command Center executive feed.
     */
    public class AlertItem {
        /** @description Record Id of the underlying FinOps_Audit_Log__c event. */
        @AuraEnabled public String id { get; set; }
        /** @description Alert severity level (CRITICAL or WARNING). */
        @AuraEnabled public String severity { get; set; }
        /** @description Target BotDefinition / Agentforce API name. */
        @AuraEnabled public String botApiName { get; set; }
        /** @description Human-readable action or incident summary. */
        @AuraEnabled public String message { get; set; }
        /** @description UTC timestamp when the alert event occurred. */
        @AuraEnabled public Datetime occurredAt { get; set; }
    }

    /**
     * @description Namespace-safe audit log row rendered in Command Center activity tables.
     */
    public class AuditLogDto {
        /** @description Record Id of the FinOps_Audit_Log__c row. */
        @AuraEnabled public String id { get; set; }
        /** @description Auto-number name of the audit log record. */
        @AuraEnabled public String name { get; set; }
        /** @description Target BotDefinition / Agentforce API name. */
        @AuraEnabled public String botApiName { get; set; }
        /** @description Event classification (e.g., GUARDRAIL_ALLOW, GUARDRAIL_BLOCK). */
        @AuraEnabled public String eventType { get; set; }
        /** @description Severity classification (INFO, WARNING, CRITICAL). */
        @AuraEnabled public String severity { get; set; }
        /** @description Enforcement or telemetry action taken by MeterWard. */
        @AuraEnabled public String actionTaken { get; set; }
        /** @description Execution layer identifier (Layer 1, Layer 2, Layer 3, UI). */
        @AuraEnabled public String executionLayer { get; set; }
        /** @description Flex Credits observed for the event. */
        @AuraEnabled public Decimal creditsObserved { get; set; }
        /** @description Estimated USD cost associated with observed credits. */
        @AuraEnabled public Decimal estimatedCostUsd { get; set; }
        /** @description Measured guardrail execution latency in milliseconds. */
        @AuraEnabled public Long latencyMs { get; set; }
        /** @description UTC timestamp when the audit event occurred. */
        @AuraEnabled public Datetime occurredAt { get; set; }
    }

    /**
     * @description Salesforce Data Storage health and retention metrics for MeterWard custom objects.
     */
    public class StorageHealthDto {
        /** @description Bounded count of FinOps_Audit_Log__c rows visible to the user. */
        @AuraEnabled public Integer auditLogCount { get; set; }
        /** @description Bounded count of FinOps_Chargeback_Snapshot__c rows. */
        @AuraEnabled public Integer chargebackRowCount { get; set; }
        /** @description Bounded count of FinOps_Invoice_Discrepancy__c rows. */
        @AuraEnabled public Integer discrepancyCount { get; set; }
        /** @description Combined count of tracked MeterWard custom object records. */
        @AuraEnabled public Integer totalRecordsCount { get; set; }
        /** @description Estimated Salesforce Data Storage usage in kilobytes (2 KB/record). */
        @AuraEnabled public Integer estimatedStorageKb { get; set; }
        /** @description Active INFO telemetry retention window in days. */
        @AuraEnabled public Integer retentionDays { get; set; }
        /** @description True when auditLogCount reached the bounded query cap of 10,000 rows. */
        @AuraEnabled public Boolean countCapped { get; set; }
        /** @description True when the running user has delete permission to run storage purge. */
        @AuraEnabled public Boolean canRunStoragePurge { get; set; }
        /** @description Storage health badge (OPTIMAL or PRUNE_RECOMMENDED). */
        @AuraEnabled public String healthStatus { get; set; }
    }

    /**
     * @description Executive Command Center KPI and telemetry summary payload for finOpsCommandCenter LWC.
     */
    public class CommandCenterSummary {
        /** @description Normalized lookback timeframe token (24H, 7D, 30D, QTD). */
        @AuraEnabled public String timeframe { get; set; }
        /** @description Average Flex Credit burn rate per hour over the effective window. */
        @AuraEnabled public Decimal burnRateCreditsPerHour { get; set; }
        /** @description Average USD burn rate per hour over the effective window. */
        @AuraEnabled public Decimal burnRateUsdPerHour { get; set; }
        /** @description Flex Credits consumed during the current UTC day. */
        @AuraEnabled public Decimal dailyCreditsConsumed { get; set; }
        /** @description Flex Credits consumed across the selected lookback window. */
        @AuraEnabled public Decimal windowCreditsConsumed { get; set; }
        /** @description Flex Credits attributed to Sandbox environments in the window. */
        @AuraEnabled public Decimal sandboxCreditsConsumed { get; set; }
        /** @description True when executing inside a Salesforce Sandbox org. */
        @AuraEnabled public Boolean sandboxOrgDetected { get; set; }
        /** @description Aggregate daily Flex Credit cap across active budget policies. */
        @AuraEnabled public Decimal dailyCreditCap { get; set; }
        /** @description Percentage utilization of the aggregate daily Flex Credit cap. */
        @AuraEnabled public Decimal dailyUtilizationPct { get; set; }
        /** @description Extrapolated 30-day monthly spend in USD at current burn rate. */
        @AuraEnabled public Decimal projectedMonthlyUsd { get; set; }
        /** @description Total count of active FinOps_Budget_Policy__mdt policies. */
        @AuraEnabled public Integer activePoliciesCount { get; set; }
        /** @description Count of active policies configured in MONITOR_ONLY mode. */
        @AuraEnabled public Integer observeOnlyPoliciesCount { get; set; }
        /** @description Count of active policies marked as allowlisted critical workflows. */
        @AuraEnabled public Integer allowlistedPoliciesCount { get; set; }
        /** @description Count of agents whose Layer 1 circuit breaker is currently tripped. */
        @AuraEnabled public Integer trippedCircuitsCount { get; set; }
        /** @description Count of open forensic invoice discrepancies awaiting resolution. */
        @AuraEnabled public Integer openDiscrepanciesCount { get; set; }
        /** @description Total USD value of open forensic billing discrepancies. */
        @AuraEnabled public Decimal disputedAmountUsd { get; set; }
        /** @description Status badge for Layer 1 inline Platform Cache guardrails. */
        @AuraEnabled public String layer1Status { get; set; }
        /** @description Status badge for Layer 2 asynchronous BotVersion kill switch. */
        @AuraEnabled public String layer2Status { get; set; }
        /** @description Status badge for Layer 3 zero-credit Digital Wallet & DLO telemetry. */
        @AuraEnabled public String layer3Status { get; set; }
        /** @description Total contracted Flex Credit entitlement from Digital Wallet. */
        @AuraEnabled public Decimal walletEntitledCredits { get; set; }
        /** @description Total consumed Flex Credits reported by Digital Wallet. */
        @AuraEnabled public Decimal walletConsumedCredits { get; set; }
        /** @description Remaining Flex Credits reported by Digital Wallet. */
        @AuraEnabled public Decimal walletRemainingCredits { get; set; }
        /** @description Salesforce Data Storage health summary for MeterWard tables. */
        @AuraEnabled public StorageHealthDto storageHealth { get; set; }
        /** @description Up to 10 most recent CRITICAL/WARNING alerts. */
        @AuraEnabled public List<AlertItem> activeAlerts { get; set; }
        /** @description Up to 25 most recent FinOps audit log entries. */
        @AuraEnabled public List<AuditLogDto> recentAuditLogs { get; set; }
    }

    /**
     * @description Per-agent circuit breaker card DTO feeding agentCircuitBreakerCard LWC.
     */
    public class AgentCircuitCard {
        /** @description DeveloperName of the governing FinOps_Budget_Policy__mdt record. */
        @AuraEnabled public String policyDeveloperName { get; set; }
        /** @description Target BotDefinition / Agentforce API name. */
        @AuraEnabled public String botApiName { get; set; }
        /** @description Resolved active 18-character BotVersion Id, if available. */
        @AuraEnabled public String botVersionId { get; set; }
        /** @description Department or cost-center code assigned to the agent. */
        @AuraEnabled public String departmentCostCenter { get; set; }
        /** @description Policy enforcement mode (MONITOR_ONLY, SOFT_THROTTLE, HARD_STOP, HARD_STOP_AND_KILL). */
        @AuraEnabled public String actionMode { get; set; }
        /** @description True when Layer 2 BotVersion auto-deactivation is enabled on policy breach. */
        @AuraEnabled public Boolean autoKillEnabled { get; set; }
        /** @description True when this workflow is allowlisted from hard circuit stops. */
        @AuraEnabled public Boolean isAllowlisted { get; set; }
        /** @description Configured INFO telemetry retention window in days. */
        @AuraEnabled public Integer retentionDays { get; set; }
        /** @description True when the Layer 1 circuit breaker is currently tripped. */
        @AuraEnabled public Boolean isTripped { get; set; }
        /** @description Reason recorded when the circuit breaker tripped. */
        @AuraEnabled public String trippedReason { get; set; }
        /** @description UTC timestamp when the circuit breaker tripped. */
        @AuraEnabled public Datetime trippedAt { get; set; }
        /** @description Actions observed for this agent in the current UTC hour bucket. */
        @AuraEnabled public Integer hourlyActionsUsed { get; set; }
        /** @description Configured maximum hourly actions allowed under policy. */
        @AuraEnabled public Integer hourlyActionCap { get; set; }
        /** @description Percentage utilization of the hourly action cap. */
        @AuraEnabled public Decimal hourlyUtilizationPct { get; set; }
        /** @description Flex Credits consumed by this agent in the current UTC day bucket. */
        @AuraEnabled public Decimal dailyCreditsUsed { get; set; }
        /** @description Configured maximum daily Flex Credits allowed under policy. */
        @AuraEnabled public Decimal dailyCreditCap { get; set; }
        /** @description Percentage utilization of the daily Flex Credit cap. */
        @AuraEnabled public Decimal dailyUtilizationPct { get; set; }
        /** @description Display badge for Layer 1 inline latency SLA. */
        @AuraEnabled public String inlineLatencyBadge { get; set; }
        /** @description Display badge for Layer 2 deactivation latency SLA. */
        @AuraEnabled public String deactivationLatencyBadge { get; set; }
        /** @description Active counter storage source (PLATFORM_CACHE or CUSTOM_SETTING_FALLBACK). */
        @AuraEnabled public String cacheSource { get; set; }
        /** @description True when the running user holds Emergency Kill Switch permission. */
        @AuraEnabled public Boolean canManageKillSwitch { get; set; }
    }

    /**
     * @description Response DTO returned after manual circuit trip or reset actions.
     */
    public class CircuitActionResult {
        /** @description True when the circuit breaker action completed successfully. */
        @AuraEnabled public Boolean success { get; set; }
        /** @description Target BotDefinition / Agentforce API name. */
        @AuraEnabled public String botApiName { get; set; }
        /** @description Target BotVersion Id, if provided. */
        @AuraEnabled public String botVersionId { get; set; }
        /** @description Resulting circuit status token (TRIPPED_AND_QUEUED or ARMED). */
        @AuraEnabled public String status { get; set; }
        /** @description Operator-facing confirmation message. */
        @AuraEnabled public String message { get; set; }
        /** @description Trace correlation identifier written to cache, events, and audit logs. */
        @AuraEnabled public String correlationId { get; set; }
        /** @description Elapsed controller execution time in milliseconds. */
        @AuraEnabled public Long latencyMs { get; set; }
    }

    /**
     * @description Per-cost-center monthly chargeback allocation row for cfoChargebackMatrix LWC.
     */
    public class ChargebackRow {
        /** @description Record Id of the FinOps_Chargeback_Snapshot__c snapshot. */
        @AuraEnabled public String id { get; set; }
        /** @description Billing period formatted as YYYY-MM. */
        @AuraEnabled public String snapshotPeriod { get; set; }
        /** @description Department cost-center code for GL allocation. */
        @AuraEnabled public String departmentCostCenter { get; set; }
        /** @description Business unit name mapped to the cost center. */
        @AuraEnabled public String businessUnit { get; set; }
        /** @description Target BotDefinition / Agentforce API name. */
        @AuraEnabled public String botApiName { get; set; }
        /** @description Total agent actions allocated to this row. */
        @AuraEnabled public Decimal totalActions { get; set; }
        /** @description Total Flex Credits allocated to this row. */
        @AuraEnabled public Decimal totalFlexCredits { get; set; }
        /** @description Allocated USD spend for the billing period. */
        @AuraEnabled public Decimal allocatedCostUsd { get; set; }
        /** @description Monthly department budget in USD. */
        @AuraEnabled public Decimal budgetUsd { get; set; }
        /** @description Budget variance in USD (allocated minus budget). */
        @AuraEnabled public Decimal varianceUsd { get; set; }
        /** @description Recommended Salesforce AI contract pricing model for this workload. */
        @AuraEnabled public String recommendedContractModel { get; set; }
        /** @description Deterministic FOCUS 1.0 export key. */
        @AuraEnabled public String focusExportKey { get; set; }
    }

    /**
     * @description Aggregate monthly CFO Chargeback Matrix and contract optimizer payload.
     */
    public class ChargebackMatrixSummary {
        /** @description Normalized YYYY-MM billing period. */
        @AuraEnabled public String billingPeriod { get; set; }
        /** @description Total agent actions across all chargeback rows. */
        @AuraEnabled public Decimal totalActions { get; set; }
        /** @description Total Flex Credits across all chargeback rows. */
        @AuraEnabled public Decimal totalFlexCredits { get; set; }
        /** @description Total allocated USD spend across all chargeback rows. */
        @AuraEnabled public Decimal totalAllocatedCostUsd { get; set; }
        /** @description Total monthly budget in USD across all chargeback rows. */
        @AuraEnabled public Decimal totalBudgetUsd { get; set; }
        /** @description Total budget variance in USD across all chargeback rows. */
        @AuraEnabled public Decimal totalVarianceUsd { get; set; }
        /** @description Projected annualized cost under Flex Credits Pay-As-You-Go. */
        @AuraEnabled public Decimal flexPayGoAnnualUsd { get; set; }
        /** @description Projected annualized cost under Flex Credits Commit Pack. */
        @AuraEnabled public Decimal flexCommitAnnualUsd { get; set; }
        /** @description Projected annualized cost under Profile Pricing / UE add-on. */
        @AuraEnabled public Decimal profilePricingAnnualUsd { get; set; }
        /** @description Annualized threshold cost for AELA Enterprise agreement. */
        @AuraEnabled public Decimal aelaThresholdAnnualUsd { get; set; }
        /** @description Lowest-cost recommended contract model for projected org volume. */
        @AuraEnabled public String recommendedContractModel { get; set; }
        /** @description Estimated annual savings in USD versus Pay-As-You-Go. */
        @AuraEnabled public Decimal estimatedAnnualSavingsUsd { get; set; }
        /** @description Formula-safe FOCUS 1.0 CSV export payload. */
        @AuraEnabled public String focusCsvContent { get; set; }
        /** @description Individual per-department chargeback allocation rows. */
        @AuraEnabled public List<ChargebackRow> rows { get; set; }
    }

    /**
     * @description Namespace-safe forensic invoice discrepancy row for invoiceDisputeAuditor LWC.
     */
    public class InvoiceDiscrepancyDto {
        /** @description Record Id of the FinOps_Invoice_Discrepancy__c record. */
        @AuraEnabled public String id { get; set; }
        /** @description Auto-number name of the invoice discrepancy record. */
        @AuraEnabled public String name { get; set; }
        /** @description Audited billing period formatted as YYYY-MM. */
        @AuraEnabled public String auditPeriod { get; set; }
        /** @description Forensic anomaly classification (e.g., CXI_DOUBLE_BILLING). */
        @AuraEnabled public String discrepancyType { get; set; }
        /** @description Discrepancy severity (CRITICAL, HIGH, MEDIUM, LOW). */
        @AuraEnabled public String severity { get; set; }
        /** @description Workflow status (DETECTED, UNDER_REVIEW, DISPUTE_PACK_READY, RESOLVED). */
        @AuraEnabled public String status { get; set; }
        /** @description API name of the affected agent or Data 360 resource. */
        @AuraEnabled public String resourceApiName { get; set; }
        /** @description Department cost-center code impacted by the billing discrepancy. */
        @AuraEnabled public String departmentCostCenter { get; set; }
        /** @description Expected Flex Credits calculated under Order Form contract terms. */
        @AuraEnabled public Decimal contractedCredits { get; set; }
        /** @description Actual Flex Credits observed in billing telemetry. */
        @AuraEnabled public Decimal billedCredits { get; set; }
        /** @description Overbilled credit variance (billed minus contracted). */
        @AuraEnabled public Decimal varianceCredits { get; set; }
        /** @description Disputed USD amount eligible for vendor credit memo. */
        @AuraEnabled public Decimal disputedAmountUsd { get; set; }
        /** @description Governing customer Order Form reference identifier. */
        @AuraEnabled public String orderFormReference { get; set; }
        /** @description Tamper-evident 64-character SHA-256 evidence digest. */
        @AuraEnabled public String evidenceHash { get; set; }
        /** @description Concise narrative summarizing forensic evidence for the anomaly. */
        @AuraEnabled public String evidenceSummary { get; set; }
        /** @description UTC timestamp when the discrepancy was detected. */
        @AuraEnabled public Datetime detectedAt { get; set; }
    }

    /**
     * @description Tamper-evident Forensic Dispute Evidence Packet payload for export in LWC.
     */
    public class DisputePacketResult {
        /** @description Unique identifier generated for the dispute evidence packet. */
        @AuraEnabled public String packetId { get; set; }
        /** @description Customer Order Form reference included in the packet. */
        @AuraEnabled public String orderFormRef { get; set; }
        /** @description UTC timestamp when the evidence packet was assembled. */
        @AuraEnabled public Datetime generatedAt { get; set; }
        /** @description Number of billing discrepancies bundled in the packet. */
        @AuraEnabled public Integer discrepancyCount { get; set; }
        /** @description Total disputed USD value across bundled discrepancies. */
        @AuraEnabled public Decimal totalDisputedUsd { get; set; }
        /** @description Combined SHA-256 digest over all included evidence hashes. */
        @AuraEnabled public String combinedEvidenceHash { get; set; }
        /** @description Formatted Markdown dispute report ready for vendor submission. */
        @AuraEnabled public String markdownReport { get; set; }
        /** @description Structured JSON payload for automated archival or ERP ingestion. */
        @AuraEnabled public String jsonPayload { get; set; }
    }

    /**
     * @description Executive Command Center summary feeding finOpsCommandCenter LWC.
     * @param timeframe Window token ('24H', '7D', '30D', 'QTD').
     * @return CommandCenterSummary with KPIs, 3-layer status, alerts, and wallet cards.
     */
    @AuraEnabled(cacheable=true)
    public static CommandCenterSummary getCommandCenterSummary(String timeframe) {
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
     * @return List of AgentCircuitCard DTOs.
     */
    @AuraEnabled(cacheable=true)
    public static List<AgentCircuitCard> getAgentCircuitCards() {
        try {
            return FinOpsCommandCircuitHelper.buildAgentCircuitCards();
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to load Agent Circuit Breaker cards.');
        }
    }

    /**
     * @description 1-click Emergency Kill Switch action from agentCircuitBreakerCard LWC.
     *              Immediately trips Layer 1 cache and publishes FinOps_Circuit_Trip__e for Layer 2.
     * @param botApiName   Target Bot API Name.
     * @param botVersionId Optional 18-char BotVersion Id.
     * @param reason       Operator incident reason.
     * @return CircuitActionResult confirming trip execution and correlation Id.
     */
    @AuraEnabled
    public static CircuitActionResult triggerEmergencyKillSwitch(
        String botApiName,
        String botVersionId,
        String reason
    ) {
        try {
            return FinOpsCommandCircuitHelper.executeEmergencyKillSwitch(botApiName, botVersionId, reason);
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Failed to engage Emergency Kill Switch.');
        }
    }

    /**
     * @description Resets Layer 1 cache and Custom Setting circuit breaker state.
     * @param botApiName    Target Bot API Name.
     * @param justification Required operator audit justification.
     * @return CircuitActionResult confirming circuit reset.
     */
    @AuraEnabled
    public static CircuitActionResult resetCircuitBreaker(String botApiName, String justification) {
        try {
            return FinOpsCommandCircuitHelper.executeCircuitReset(botApiName, justification);
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Failed to reset circuit breaker.');
        }
    }

    /**
     * @description Loads monthly CFO Chargeback Matrix + Contract Optimizer for cfoChargebackMatrix LWC.
     * @param billingPeriod Target YYYY-MM period (defaults to latest/current month).
     * @return ChargebackMatrixSummary with per-department rows, totals, contract comparison, and CSV.
     */
    @AuraEnabled(cacheable=true)
    public static ChargebackMatrixSummary getChargebackMatrix(String billingPeriod) {
        try {
            return FinOpsCommandFinanceHelper.buildChargebackMatrix(billingPeriod);
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to load CFO Chargeback Matrix.');
        }
    }

    /**
     * @description Exports sanitized FOCUS 1.0 / NetSuite / SAP GL CSV for a billing period.
     * @param billingPeriod Target YYYY-MM period.
     * @return Formula-safe CSV string.
     */
    @AuraEnabled(cacheable=true)
    public static String exportChargebackCsv(String billingPeriod) {
        try {
            return FinOpsCommandFinanceHelper.exportChargebackCsv(billingPeriod);
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to export Chargeback CSV.');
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
     * @description Enqueues an on-demand storage retention purge batch (Admin only, Recycle-Bin-free).
     * @param retentionDays Number of days to retain INFO telemetry logs (default 30).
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
     * @description Runs an on-demand 15-minute anomaly watchdog scan across all active agents (Admin only).
     * @return Count of anomalies evaluated by FinOpsAnomalyWatchdogScheduler.
     */
    @AuraEnabled
    public static Integer runWatchdogScanNow() {
        try {
            return FinOpsCommandAuditHelper.executeWatchdogScan();
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to run Zero-Touch Watchdog anomaly scan.');
        }
    }

    /**
     * @description Idempotently schedules the 15-minute Zero-Touch anomaly watchdog jobs (Admin only).
     * @return Number of 15-minute watchdog CronTrigger jobs scheduled.
     */
    @AuraEnabled
    public static Integer scheduleWatchdogNow() {
        try {
            return FinOpsCommandAuditHelper.scheduleWatchdog();
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to schedule 15-minute Zero-Touch Watchdog.');
        }
    }

    /**
     * @description Queries forensic billing discrepancies for invoiceDisputeAuditor LWC under USER_MODE.
     * @param invoicePeriod Optional YYYY-MM period filter (blank returns latest 200 across periods).
     * @return List of namespace-safe InvoiceDiscrepancyDto records.
     */
    @AuraEnabled(cacheable=true)
    public static List<InvoiceDiscrepancyDto> getInvoiceDiscrepancies(String invoicePeriod) {
        try {
            return FinOpsCommandFinanceHelper.fetchInvoiceDiscrepancies(invoicePeriod);
        } catch (Exception ex) {
            throw toSafeAuraException(ex, 'Unable to load forensic invoice discrepancies.');
        }
    }

    /**
     * @description Builds a tamper-evident Forensic Dispute Evidence Packet for selected discrepancies.
     * @param discrepancyIds List of FinOps_Invoice_Discrepancy__c record Ids.
     * @param orderFormRef   Order Form reference string.
     * @return DisputePacketResult ready for display or export in invoiceDisputeAuditor LWC.
     */
    @AuraEnabled
    public static DisputePacketResult generateDisputeEvidencePacket(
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
            throw toSafeAuraException(ex, 'Unable to build Forensic Dispute Evidence Packet.');
        }
    }

    private static AuraHandledException toSafeAuraException(Exception ex, String fallbackMessage) {
        if (ex instanceof AuraHandledException) {
            return (AuraHandledException) ex;
        }
        return FinOpsCommandFinanceHelper.newAuraException(fallbackMessage);
    }
}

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

    public class AlertItem {
        @AuraEnabled public String id { get; set; }
        @AuraEnabled public String severity { get; set; }
        @AuraEnabled public String botApiName { get; set; }
        @AuraEnabled public String message { get; set; }
        @AuraEnabled public Datetime occurredAt { get; set; }
    }

    public class AuditLogDto {
        @AuraEnabled public String id { get; set; }
        @AuraEnabled public String name { get; set; }
        @AuraEnabled public String botApiName { get; set; }
        @AuraEnabled public String eventType { get; set; }
        @AuraEnabled public String severity { get; set; }
        @AuraEnabled public String actionTaken { get; set; }
        @AuraEnabled public String executionLayer { get; set; }
        @AuraEnabled public Decimal creditsObserved { get; set; }
        @AuraEnabled public Decimal estimatedCostUsd { get; set; }
        @AuraEnabled public Long latencyMs { get; set; }
        @AuraEnabled public Datetime occurredAt { get; set; }
    }

    public class StorageHealthDto {
        @AuraEnabled public Integer auditLogCount { get; set; }
        @AuraEnabled public Integer chargebackRowCount { get; set; }
        @AuraEnabled public Integer discrepancyCount { get; set; }
        @AuraEnabled public Integer totalRecordsCount { get; set; }
        @AuraEnabled public Integer estimatedStorageKb { get; set; }
        @AuraEnabled public Integer retentionDays { get; set; }
        @AuraEnabled public Boolean countCapped { get; set; }
        @AuraEnabled public Boolean canRunStoragePurge { get; set; }
        @AuraEnabled public String healthStatus { get; set; }
    }

    public class CommandCenterSummary {
        @AuraEnabled public String timeframe { get; set; }
        @AuraEnabled public Decimal burnRateCreditsPerHour { get; set; }
        @AuraEnabled public Decimal burnRateUsdPerHour { get; set; }
        @AuraEnabled public Decimal dailyCreditsConsumed { get; set; }
        @AuraEnabled public Decimal windowCreditsConsumed { get; set; }
        @AuraEnabled public Decimal sandboxCreditsConsumed { get; set; }
        @AuraEnabled public Boolean sandboxOrgDetected { get; set; }
        @AuraEnabled public Decimal dailyCreditCap { get; set; }
        @AuraEnabled public Decimal dailyUtilizationPct { get; set; }
        @AuraEnabled public Decimal projectedMonthlyUsd { get; set; }
        @AuraEnabled public Integer activePoliciesCount { get; set; }
        @AuraEnabled public Integer observeOnlyPoliciesCount { get; set; }
        @AuraEnabled public Integer allowlistedPoliciesCount { get; set; }
        @AuraEnabled public Integer trippedCircuitsCount { get; set; }
        @AuraEnabled public Integer openDiscrepanciesCount { get; set; }
        @AuraEnabled public Decimal disputedAmountUsd { get; set; }
        @AuraEnabled public String layer1Status { get; set; }
        @AuraEnabled public String layer2Status { get; set; }
        @AuraEnabled public String layer3Status { get; set; }
        @AuraEnabled public Decimal walletEntitledCredits { get; set; }
        @AuraEnabled public Decimal walletConsumedCredits { get; set; }
        @AuraEnabled public Decimal walletRemainingCredits { get; set; }
        @AuraEnabled public StorageHealthDto storageHealth { get; set; }
        @AuraEnabled public List<AlertItem> activeAlerts { get; set; }
        @AuraEnabled public List<AuditLogDto> recentAuditLogs { get; set; }
    }

    public class AgentCircuitCard {
        @AuraEnabled public String policyDeveloperName { get; set; }
        @AuraEnabled public String botApiName { get; set; }
        @AuraEnabled public String botVersionId { get; set; }
        @AuraEnabled public String departmentCostCenter { get; set; }
        @AuraEnabled public String actionMode { get; set; }
        @AuraEnabled public Boolean autoKillEnabled { get; set; }
        @AuraEnabled public Boolean isAllowlisted { get; set; }
        @AuraEnabled public Integer retentionDays { get; set; }
        @AuraEnabled public Boolean isTripped { get; set; }
        @AuraEnabled public String trippedReason { get; set; }
        @AuraEnabled public Datetime trippedAt { get; set; }
        @AuraEnabled public Integer hourlyActionsUsed { get; set; }
        @AuraEnabled public Integer hourlyActionCap { get; set; }
        @AuraEnabled public Decimal hourlyUtilizationPct { get; set; }
        @AuraEnabled public Decimal dailyCreditsUsed { get; set; }
        @AuraEnabled public Decimal dailyCreditCap { get; set; }
        @AuraEnabled public Decimal dailyUtilizationPct { get; set; }
        @AuraEnabled public String inlineLatencyBadge { get; set; }
        @AuraEnabled public String deactivationLatencyBadge { get; set; }
        @AuraEnabled public String cacheSource { get; set; }
        @AuraEnabled public Boolean canManageKillSwitch { get; set; }
    }

    public class CircuitActionResult {
        @AuraEnabled public Boolean success { get; set; }
        @AuraEnabled public String botApiName { get; set; }
        @AuraEnabled public String botVersionId { get; set; }
        @AuraEnabled public String status { get; set; }
        @AuraEnabled public String message { get; set; }
        @AuraEnabled public String correlationId { get; set; }
        @AuraEnabled public Long latencyMs { get; set; }
    }

    public class ChargebackRow {
        @AuraEnabled public String id { get; set; }
        @AuraEnabled public String snapshotPeriod { get; set; }
        @AuraEnabled public String departmentCostCenter { get; set; }
        @AuraEnabled public String businessUnit { get; set; }
        @AuraEnabled public String botApiName { get; set; }
        @AuraEnabled public Decimal totalActions { get; set; }
        @AuraEnabled public Decimal totalFlexCredits { get; set; }
        @AuraEnabled public Decimal allocatedCostUsd { get; set; }
        @AuraEnabled public Decimal budgetUsd { get; set; }
        @AuraEnabled public Decimal varianceUsd { get; set; }
        @AuraEnabled public String recommendedContractModel { get; set; }
        @AuraEnabled public String focusExportKey { get; set; }
    }

    public class ChargebackMatrixSummary {
        @AuraEnabled public String billingPeriod { get; set; }
        @AuraEnabled public Decimal totalActions { get; set; }
        @AuraEnabled public Decimal totalFlexCredits { get; set; }
        @AuraEnabled public Decimal totalAllocatedCostUsd { get; set; }
        @AuraEnabled public Decimal totalBudgetUsd { get; set; }
        @AuraEnabled public Decimal totalVarianceUsd { get; set; }
        @AuraEnabled public Decimal flexPayGoAnnualUsd { get; set; }
        @AuraEnabled public Decimal flexCommitAnnualUsd { get; set; }
        @AuraEnabled public Decimal profilePricingAnnualUsd { get; set; }
        @AuraEnabled public Decimal aelaThresholdAnnualUsd { get; set; }
        @AuraEnabled public String recommendedContractModel { get; set; }
        @AuraEnabled public Decimal estimatedAnnualSavingsUsd { get; set; }
        @AuraEnabled public String focusCsvContent { get; set; }
        @AuraEnabled public List<ChargebackRow> rows { get; set; }
    }

    public class InvoiceDiscrepancyDto {
        @AuraEnabled public String id { get; set; }
        @AuraEnabled public String name { get; set; }
        @AuraEnabled public String auditPeriod { get; set; }
        @AuraEnabled public String discrepancyType { get; set; }
        @AuraEnabled public String severity { get; set; }
        @AuraEnabled public String status { get; set; }
        @AuraEnabled public String resourceApiName { get; set; }
        @AuraEnabled public String departmentCostCenter { get; set; }
        @AuraEnabled public Decimal contractedCredits { get; set; }
        @AuraEnabled public Decimal billedCredits { get; set; }
        @AuraEnabled public Decimal varianceCredits { get; set; }
        @AuraEnabled public Decimal disputedAmountUsd { get; set; }
        @AuraEnabled public String orderFormReference { get; set; }
        @AuraEnabled public String evidenceHash { get; set; }
        @AuraEnabled public String evidenceSummary { get; set; }
        @AuraEnabled public Datetime detectedAt { get; set; }
    }

    public class DisputePacketResult {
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
     * @description Executive Command Center summary feeding finOpsCommandCenter LWC.
     * @param timeframe Window token ('24H', '7D', '30D').
     * @return CommandCenterSummary with KPIs, 3-layer status, alerts, and wallet cards.
     */
    @AuraEnabled(cacheable=true)
    public static CommandCenterSummary getCommandCenterSummary(String timeframe) {
        try {
            String safeFrame = normalizeTimeframe(timeframe);
            Integer lookbackHours = resolveLookbackHours(safeFrame);
            Datetime cutoff = Datetime.now().addHours(-lookbackHours);

            CommandCenterSummary summary = new CommandCenterSummary();
            summary.timeframe = safeFrame;
            summary.activeAlerts = new List<AlertItem>();
            summary.recentAuditLogs = new List<AuditLogDto>();

            List<AgentCircuitCard> cards = buildAgentCircuitCards();
            Decimal totalCap = 0;
            Decimal totalConsumed = 0;
            Integer trippedCount = 0;
            Integer observeOnlyCount = 0;
            Integer allowlistedCount = 0;
            Integer configuredRetention = FinOpsStorageRetentionBatch.DEFAULT_INFO_RETENTION_DAYS;
            for (AgentCircuitCard card : cards) {
                totalCap += (card.dailyCreditCap == null ? 0 : card.dailyCreditCap);
                totalConsumed += (card.dailyCreditsUsed == null ? 0 : card.dailyCreditsUsed);
                if (card.isTripped == true) {
                    trippedCount += 1;
                }
                if (card.actionMode == 'MONITOR_ONLY') {
                    observeOnlyCount += 1;
                }
                if (card.isAllowlisted == true) {
                    allowlistedCount += 1;
                }
                if (card.retentionDays != null && card.retentionDays > 0) {
                    configuredRetention = card.retentionDays;
                }
            }

            summary.activePoliciesCount = cards.size();
            summary.observeOnlyPoliciesCount = observeOnlyCount;
            summary.allowlistedPoliciesCount = allowlistedCount;
            summary.trippedCircuitsCount = trippedCount;
            summary.sandboxOrgDetected = FinOpsGuardrailService.isSandboxOrg();
            summary.dailyCreditCap = totalCap.setScale(2);

            // Aggregate EXECUTED credits only (never phantom-count blocked/throttled or cumulative KillSwitch rows)
            Decimal windowCredits = 0;
            Decimal todayUtcCredits = 0;
            Decimal sandboxCredits = 0;
            Datetime nowUtc = Datetime.now();
            Datetime utcMidnight = Datetime.newInstanceGmt(nowUtc.dateGmt(), Time.newInstance(0, 0, 0, 0));
            Integer effectiveLookbackHours = Math.min(lookbackHours, configuredRetention * 24);
            Datetime boundedCutoff = nowUtc.addHours(-effectiveLookbackHours);

            if (Schema.sObjectType.FinOps_Audit_Log__c.isAccessible()) {
                for (AggregateResult ar : [
                    SELECT Environment_Type__c envType, SUM(Credits_Observed__c) totalCr
                    FROM FinOps_Audit_Log__c
                    WHERE Occurred_At__c >= :boundedCutoff
                      AND Event_Type__c IN ('GUARDRAIL_ALLOW', 'GUARDRAIL_ALLOWLIST_BYPASS')
                    WITH USER_MODE
                    GROUP BY Environment_Type__c
                ]) {
                    Decimal bucketCr = ar.get('totalCr') == null ? 0 : (Decimal) ar.get('totalCr');
                    windowCredits += bucketCr;
                    if ('SANDBOX'.equalsIgnoreCase(String.valueOf(ar.get('envType')))) {
                        sandboxCredits += bucketCr;
                    }
                }

                List<AggregateResult> dayAgg = [
                    SELECT SUM(Credits_Observed__c) dayCr
                    FROM FinOps_Audit_Log__c
                    WHERE Occurred_At__c >= :utcMidnight
                      AND Event_Type__c IN ('GUARDRAIL_ALLOW', 'GUARDRAIL_ALLOWLIST_BYPASS')
                    WITH USER_MODE
                ];
                if (!dayAgg.isEmpty() && dayAgg[0].get('dayCr') != null) {
                    todayUtcCredits = (Decimal) dayAgg[0].get('dayCr');
                }

                List<FinOps_Audit_Log__c> rawLogs = [
                    SELECT Id, Name, Bot_Api_Name__c, Event_Type__c, Severity__c, Action_Taken__c,
                           Execution_Layer__c, Credits_Observed__c, Estimated_Cost_USD__c,
                           Latency_Ms__c, Occurred_At__c
                    FROM FinOps_Audit_Log__c
                    WHERE Occurred_At__c >= :cutoff
                    WITH USER_MODE
                    ORDER BY Occurred_At__c DESC
                    LIMIT 50
                ];
                SObjectAccessDecision logRead = Security.stripInaccessible(AccessType.READABLE, rawLogs);
                Integer countAdded = 0;
                for (SObject sobj : logRead.getRecords()) {
                    FinOps_Audit_Log__c logRec = (FinOps_Audit_Log__c) sobj;
                    if (countAdded < 25) {
                        AuditLogDto dto = new AuditLogDto();
                        dto.id = logRec.Id;
                        dto.name = logRec.Name;
                        dto.botApiName = logRec.Bot_Api_Name__c;
                        dto.eventType = logRec.Event_Type__c;
                        dto.severity = logRec.Severity__c;
                        dto.actionTaken = logRec.Action_Taken__c;
                        dto.executionLayer = logRec.Execution_Layer__c;
                        dto.creditsObserved = logRec.Credits_Observed__c;
                        dto.estimatedCostUsd = logRec.Estimated_Cost_USD__c;
                        dto.latencyMs = logRec.Latency_Ms__c == null ? 0 : logRec.Latency_Ms__c.longValue();
                        dto.occurredAt = logRec.Occurred_At__c;
                        summary.recentAuditLogs.add(dto);
                        countAdded += 1;
                    }
                    if ((logRec.Severity__c == 'CRITICAL' || logRec.Severity__c == 'WARNING') && summary.activeAlerts.size() < 10) {
                        AlertItem alert = new AlertItem();
                        alert.id = logRec.Id;
                        alert.severity = logRec.Severity__c;
                        alert.botApiName = logRec.Bot_Api_Name__c;
                        alert.message = logRec.Action_Taken__c;
                        alert.occurredAt = logRec.Occurred_At__c;
                        summary.activeAlerts.add(alert);
                    }
                }
            }

            Decimal effectiveDailyCredits = Math.max(totalConsumed, todayUtcCredits);
            Decimal effectiveWindowCredits = Math.max(effectiveDailyCredits, windowCredits);
            summary.dailyCreditsConsumed = effectiveDailyCredits.setScale(2);
            summary.windowCreditsConsumed = effectiveWindowCredits.setScale(2);
            summary.sandboxCreditsConsumed = sandboxCredits.setScale(2);
            summary.dailyUtilizationPct = (totalCap > 0)
                ? ((effectiveDailyCredits / totalCap) * 100).setScale(2)
                : 0;
            summary.burnRateCreditsPerHour = (effectiveWindowCredits / Decimal.valueOf(Math.max(1, effectiveLookbackHours))).setScale(2);
            summary.burnRateUsdPerHour = (summary.burnRateCreditsPerHour * CfoChargebackQueueable.PAYGO_USD_PER_CREDIT).setScale(4);
            summary.projectedMonthlyUsd = (summary.burnRateUsdPerHour * 24 * 30).setScale(2);
            summary.storageHealth = computeStorageHealth(configuredRetention);

            // Open billing discrepancies (USER_MODE)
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
                    openUsd += (rec.Disputed_Amount_USD__c == null ? 0 : rec.Disputed_Amount_USD__c);
                }
            }
            summary.openDiscrepanciesCount = openCount;
            summary.disputedAmountUsd = openUsd.setScale(2);

            // Digital Wallet consumption cards (Layer 3 zero-credit)
            DigitalWalletTelemetryService telemetry = resolveTelemetryService();
            DigitalWalletTelemetryService.DigitalWalletCardSnapshot walletSnap =
                telemetry.getDigitalWalletCards('FLEX_CREDITS');
            summary.walletEntitledCredits = walletSnap.entitledCredits;
            summary.walletConsumedCredits = walletSnap.consumedCredits;
            summary.walletRemainingCredits = walletSnap.remainingCredits;

            summary.layer1Status = (trippedCount > 0) ? 'TRIPPED (<50ms Active)' : 'ARMED (<50ms Inline Cache)';
            summary.layer2Status = (trippedCount > 0) ? 'ENGAGED (~1-3s Deactivation)' : 'STANDBY (~1-3s ConnectApi)';
            summary.layer3Status = walletSnap.available ? 'ONLINE (0-Credit DLO + Wallet)' : 'AUDIT_FALLBACK (0-Credit)';

            return summary;
        } catch (Exception ex) {
            throw buildSafeAuraException('Unable to load FinOps Command Center summary.');
        }
    }

    /**
     * @description Returns per-agent circuit breaker cards for agentCircuitBreakerCard LWC.
     * @return List of AgentCircuitCard DTOs.
     */
    @AuraEnabled(cacheable=true)
    public static List<AgentCircuitCard> getAgentCircuitCards() {
        try {
            return buildAgentCircuitCards();
        } catch (Exception ex) {
            throw buildSafeAuraException('Unable to load Agent Circuit Breaker cards.');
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
        Long startedAt = System.currentTimeMillis();
        try {
            if (!FinOpsGuardrailService.hasEmergencyKillPermission()) {
                throw buildSafeAuraException('Access denied: FinOps Guard Emergency Kill Switch permission required.');
            }
            if (String.isBlank(botApiName)) {
                throw buildSafeAuraException('Bot API Name is required to engage the Emergency Kill Switch.');
            }
            if (FinOpsGuardrailService.isBotAllowlisted(botApiName)) {
                throw buildSafeAuraException('Action blocked: ' + botApiName.trim() + ' is marked as an Allowlisted Critical Workflow. Remove Allowlist status in Custom Metadata before killing.');
            }

            String corrId = FinOpsGuardrailService.tripCircuitManually(botApiName, botVersionId, reason);
            CircuitActionResult res = new CircuitActionResult();
            res.success = true;
            res.botApiName = botApiName.trim();
            res.botVersionId = botVersionId;
            res.status = 'TRIPPED_AND_QUEUED';
            res.message = 'Layer 1 inline block active (<50ms); Layer 2 BotVersion deactivation queued (~1-3s).';
            res.correlationId = corrId;
            res.latencyMs = System.currentTimeMillis() - startedAt;
            return res;
        } catch (AuraHandledException ahe) {
            throw ahe;
        } catch (Exception ex) {
            throw buildSafeAuraException('Failed to engage Emergency Kill Switch.');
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
        Long startedAt = System.currentTimeMillis();
        try {
            if (!FinOpsGuardrailService.hasEmergencyKillPermission()) {
                throw buildSafeAuraException('Access denied: FinOps Guard Emergency Kill Switch permission required.');
            }
            if (String.isBlank(botApiName)) {
                throw buildSafeAuraException('Bot API Name is required to reset circuit breaker.');
            }

            String corrId = FinOpsGuardrailService.resetCircuit(botApiName, justification);
            CircuitActionResult res = new CircuitActionResult();
            res.success = true;
            res.botApiName = botApiName.trim();
            res.status = 'ARMED';
            res.message = 'Circuit breaker reset across Layer 1 Platform Cache and Custom Setting fallback.';
            res.correlationId = corrId;
            res.latencyMs = System.currentTimeMillis() - startedAt;
            return res;
        } catch (AuraHandledException ahe) {
            throw ahe;
        } catch (Exception ex) {
            throw buildSafeAuraException('Failed to reset circuit breaker.');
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
            String safePeriod = normalizePeriod(billingPeriod);
            ChargebackMatrixSummary summary = new ChargebackMatrixSummary();
            summary.billingPeriod = safePeriod;
            summary.totalActions = 0;
            summary.totalFlexCredits = 0;
            summary.totalAllocatedCostUsd = 0;
            summary.totalBudgetUsd = 0;
            summary.totalVarianceUsd = 0;
            summary.rows = new List<ChargebackRow>();

            List<FinOps_Chargeback_Snapshot__c> cleanSnapshots = queryChargebackSnapshots(safePeriod);
            for (FinOps_Chargeback_Snapshot__c snap : cleanSnapshots) {
                ChargebackRow row = new ChargebackRow();
                row.id = snap.Id;
                row.snapshotPeriod = snap.Snapshot_Period__c;
                row.departmentCostCenter = snap.Department_Cost_Center__c;
                row.businessUnit = snap.Business_Unit__c;
                row.botApiName = snap.Bot_Api_Name__c;
                row.totalActions = snap.Total_Actions__c == null ? 0 : snap.Total_Actions__c;
                row.totalFlexCredits = snap.Total_Flex_Credits__c == null ? 0 : snap.Total_Flex_Credits__c;
                row.allocatedCostUsd = snap.Allocated_Cost_USD__c == null ? 0 : snap.Allocated_Cost_USD__c;
                row.budgetUsd = snap.Budget_USD__c == null ? 0 : snap.Budget_USD__c;
                row.varianceUsd = snap.Variance_USD__c == null ? 0 : snap.Variance_USD__c;
                row.recommendedContractModel = snap.Recommended_Contract_Model__c;
                row.focusExportKey = snap.Focus_Export_Key__c;
                summary.rows.add(row);

                summary.totalActions += row.totalActions;
                summary.totalFlexCredits += row.totalFlexCredits;
                summary.totalAllocatedCostUsd += row.allocatedCostUsd;
                summary.totalBudgetUsd += row.budgetUsd;
                summary.totalVarianceUsd += row.varianceUsd;
            }

            CfoChargebackQueueable.ContractComparison orgComparison =
                CfoChargebackQueueable.evaluateContractModels(
                    summary.totalFlexCredits * 12,
                    CfoChargebackQueueable.DEFAULT_ESTIMATED_SEATS
                );

            summary.flexPayGoAnnualUsd = orgComparison.flexPayGoAnnualUsd;
            summary.flexCommitAnnualUsd = orgComparison.flexCommitAnnualUsd;
            summary.profilePricingAnnualUsd = orgComparison.profilePricingAnnualUsd;
            summary.aelaThresholdAnnualUsd = orgComparison.aelaThresholdAnnualUsd;
            summary.recommendedContractModel = orgComparison.recommendedModel;
            summary.estimatedAnnualSavingsUsd = orgComparison.estimatedAnnualSavingsUsd;
            summary.focusCsvContent = CfoChargebackQueueable.generateFocusCsv(cleanSnapshots);
            return summary;
        } catch (Exception ex) {
            throw buildSafeAuraException('Unable to load CFO Chargeback Matrix.');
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
            return CfoChargebackQueueable.generateFocusCsv(queryChargebackSnapshots(normalizePeriod(billingPeriod)));
        } catch (Exception ex) {
            throw buildSafeAuraException('Unable to export Chargeback CSV.');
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
            if (!Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isCreateable()
                || !Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isUpdateable()) {
                throw buildSafeAuraException('Access denied: FinOps Guard Admin permissions required to run chargeback allocation.');
            }
            return System.enqueueJob(new CfoChargebackQueueable(normalizePeriod(billingPeriod)));
        } catch (AuraHandledException ahe) {
            throw ahe;
        } catch (Exception ex) {
            throw buildSafeAuraException('Unable to enqueue CFO Chargeback job.');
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
            if (!Schema.sObjectType.FinOps_Audit_Log__c.isDeletable()) {
                throw buildSafeAuraException('Access denied: FinOps Guard Admin delete permission required to run storage purge.');
            }
            return Database.executeBatch(new FinOpsStorageRetentionBatch(retentionDays), 200);
        } catch (AuraHandledException ahe) {
            throw ahe;
        } catch (Exception ex) {
            throw buildSafeAuraException('Unable to enqueue storage retention purge batch.');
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
            List<InvoiceDiscrepancyDto> results = new List<InvoiceDiscrepancyDto>();
            if (!Schema.sObjectType.FinOps_Invoice_Discrepancy__c.isAccessible()) {
                return results;
            }

            List<FinOps_Invoice_Discrepancy__c> rawRows;
            Boolean hasValidPeriod = false;
            String safePeriod = '';
            if (invoicePeriod != null && String.isNotBlank(invoicePeriod)) {
                String candidate = invoicePeriod.trim();
                if (Pattern.matches('^\\d{4}-\\d{2}$', candidate)) {
                    safePeriod = candidate;
                    hasValidPeriod = true;
                }
            }
            if (hasValidPeriod && String.isNotBlank(safePeriod)) {
                rawRows = [
                    SELECT Id, Name, Audit_Period__c, Discrepancy_Type__c, Severity__c, Status__c,
                           Resource_Api_Name__c, Department_Cost_Center__c, Contracted_Credits__c,
                           Billed_Credits__c, Variance_Credits__c, Disputed_Amount_USD__c,
                           Order_Form_Reference__c, Evidence_Hash__c, Evidence_Summary__c, Detected_At__c
                    FROM FinOps_Invoice_Discrepancy__c
                    WHERE Audit_Period__c = :safePeriod
                    WITH USER_MODE
                    ORDER BY Disputed_Amount_USD__c DESC
                    LIMIT 200
                ];
            } else {
                rawRows = [
                    SELECT Id, Name, Audit_Period__c, Discrepancy_Type__c, Severity__c, Status__c,
                           Resource_Api_Name__c, Department_Cost_Center__c, Contracted_Credits__c,
                           Billed_Credits__c, Variance_Credits__c, Disputed_Amount_USD__c,
                           Order_Form_Reference__c, Evidence_Hash__c, Evidence_Summary__c, Detected_At__c
                    FROM FinOps_Invoice_Discrepancy__c
                    WITH USER_MODE
                    ORDER BY Detected_At__c DESC
                    LIMIT 200
                ];
            }

            SObjectAccessDecision readDecision = Security.stripInaccessible(AccessType.READABLE, rawRows);
            for (SObject sobj : readDecision.getRecords()) {
                FinOps_Invoice_Discrepancy__c rec = (FinOps_Invoice_Discrepancy__c) sobj;
                InvoiceDiscrepancyDto dto = new InvoiceDiscrepancyDto();
                dto.id = rec.Id;
                dto.name = rec.Name;
                dto.auditPeriod = rec.Audit_Period__c;
                dto.discrepancyType = rec.Discrepancy_Type__c;
                dto.severity = rec.Severity__c;
                dto.status = rec.Status__c;
                dto.resourceApiName = rec.Resource_Api_Name__c;
                dto.departmentCostCenter = rec.Department_Cost_Center__c;
                dto.contractedCredits = rec.Contracted_Credits__c;
                dto.billedCredits = rec.Billed_Credits__c;
                dto.varianceCredits = rec.Variance_Credits__c;
                dto.disputedAmountUsd = rec.Disputed_Amount_USD__c;
                dto.orderFormReference = rec.Order_Form_Reference__c;
                dto.evidenceHash = rec.Evidence_Hash__c;
                dto.evidenceSummary = rec.Evidence_Summary__c;
                dto.detectedAt = rec.Detected_At__c;
                results.add(dto);
            }
            return results;
        } catch (Exception ex) {
            throw buildSafeAuraException('Unable to load forensic invoice discrepancies.');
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
            if (discrepancyIds == null || discrepancyIds.isEmpty()) {
                throw buildSafeAuraException('Select at least one billing discrepancy to generate a Dispute Packet.');
            }

            InvoiceDisputeAuditService auditSvc = new InvoiceDisputeAuditService(resolveTelemetryService());
            InvoiceDisputeAuditService.DisputeEvidencePacket packet =
                auditSvc.generateDisputeEvidencePacket(discrepancyIds, orderFormRef);

            DisputePacketResult result = new DisputePacketResult();
            result.packetId = packet.packetId;
            result.orderFormRef = packet.orderFormRef;
            result.generatedAt = packet.generatedAt;
            result.discrepancyCount = packet.discrepancyCount;
            result.totalDisputedUsd = packet.totalDisputedUsd;
            result.combinedEvidenceHash = packet.combinedEvidenceHash;
            result.markdownReport = packet.markdownReport;
            result.jsonPayload = packet.jsonPayload;
            return result;
        } catch (AuraHandledException ahe) {
            throw ahe;
        } catch (Exception ex) {
            throw buildSafeAuraException('Unable to build Forensic Dispute Evidence Packet.');
        }
    }

    private static List<AgentCircuitCard> buildAgentCircuitCards() {
        List<AgentCircuitCard> cards = new List<AgentCircuitCard>();
        Boolean canManage = FinOpsGuardrailService.hasEmergencyKillPermission();
        FinOps_Circuit_State__c orgState = FinOps_Circuit_State__c.getOrgDefaults();
        List<FinOps_Budget_Policy__mdt> allPolicies = FinOpsGuardrailService.getAllPolicies();

        Set<String> activeBotNames = new Set<String>();
        for (FinOps_Budget_Policy__mdt p : allPolicies) {
            if (p.Is_Active__c != false && String.isNotBlank(p.Target_Bot_Api_Name__c)) {
                activeBotNames.add(p.Target_Bot_Api_Name__c.trim());
            }
        }
        Map<String, Id> liveBotVersionIds = FinOpsGuardrailService.resolveActiveBotVersions(activeBotNames);

        for (FinOps_Budget_Policy__mdt policy : allPolicies) {
            if (policy.Is_Active__c == false) {
                continue;
            }
            FinOpsGuardrailService.CacheReadResult stateRead =
                FinOpsGuardrailService.inspectCounterState(policy.Target_Bot_Api_Name__c);

            AgentCircuitCard card = new AgentCircuitCard();
            card.policyDeveloperName = policy.DeveloperName;
            card.botApiName = policy.Target_Bot_Api_Name__c;
            String lowerBot = String.isBlank(policy.Target_Bot_Api_Name__c) ? '' : policy.Target_Bot_Api_Name__c.trim().toLowerCase();
            if (liveBotVersionIds.containsKey(lowerBot)) {
                card.botVersionId = String.valueOf(liveBotVersionIds.get(lowerBot));
            } else {
                card.botVersionId = (orgState != null
                    && orgState.Active_Bot_Api_Name__c != null
                    && orgState.Active_Bot_Api_Name__c.equalsIgnoreCase(policy.Target_Bot_Api_Name__c))
                    ? orgState.Last_Bot_Version_Id__c
                    : null;
            }
            card.departmentCostCenter = policy.Department_Cost_Center__c;
            card.actionMode = String.isBlank(policy.Action_Mode__c) ? 'MONITOR_ONLY' : policy.Action_Mode__c;
            card.autoKillEnabled = policy.Auto_Kill_Enabled__c == true;
            card.isAllowlisted = policy.Is_Allowlisted__c == true;
            card.retentionDays = policy.Retention_Days__c == null
                ? FinOpsStorageRetentionBatch.DEFAULT_INFO_RETENTION_DAYS
                : policy.Retention_Days__c.intValue();
            card.isTripped = (stateRead != null && stateRead.state != null && stateRead.state.isTripped == true);
            card.trippedReason = (stateRead != null && stateRead.state != null) ? stateRead.state.trippedReason : null;
            card.trippedAt = (stateRead != null && stateRead.state != null) ? stateRead.state.trippedAt : null;
            card.hourlyActionsUsed = (stateRead != null && stateRead.state != null && stateRead.state.hourlyActions != null)
                ? stateRead.state.hourlyActions
                : 0;
            card.hourlyActionCap = policy.Hourly_Action_Cap__c == null ? 0 : policy.Hourly_Action_Cap__c.intValue();
            card.hourlyUtilizationPct = (card.hourlyActionCap > 0)
                ? ((Decimal.valueOf(card.hourlyActionsUsed) / Decimal.valueOf(card.hourlyActionCap)) * 100).setScale(2)
                : 0;
            card.dailyCreditsUsed = (stateRead != null && stateRead.state != null && stateRead.state.dailyCredits != null)
                ? stateRead.state.dailyCredits.setScale(2)
                : 0;
            card.dailyCreditCap = policy.Daily_Credit_Cap__c == null ? 0 : policy.Daily_Credit_Cap__c.setScale(2);
            card.dailyUtilizationPct = (card.dailyCreditCap > 0)
                ? ((card.dailyCreditsUsed / card.dailyCreditCap) * 100).setScale(2)
                : 0;
            card.inlineLatencyBadge = '<50ms inline';
            card.deactivationLatencyBadge = '~1-3s bot deactivation';
            card.cacheSource = stateRead == null ? 'CUSTOM_SETTING_FALLBACK' : stateRead.source;
            card.canManageKillSwitch = canManage;
            cards.add(card);
        }

        return cards;
    }

    private static List<FinOps_Chargeback_Snapshot__c> queryChargebackSnapshots(String safePeriod) {
        List<FinOps_Chargeback_Snapshot__c> clean = new List<FinOps_Chargeback_Snapshot__c>();
        if (safePeriod == null || String.isBlank(safePeriod)
            || !Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isAccessible()) {
            return clean;
        }
        List<FinOps_Chargeback_Snapshot__c> raw = [
            SELECT Id, Snapshot_Period__c, Department_Cost_Center__c, Business_Unit__c,
                   Bot_Api_Name__c, Total_Actions__c, Total_Flex_Credits__c,
                   Allocated_Cost_USD__c, Budget_USD__c, Variance_USD__c,
                   Flex_Model_Projected_Annual_USD__c, Profile_Pricing_Annual_USD__c,
                   AELA_Threshold_Annual_USD__c, Recommended_Contract_Model__c, Focus_Export_Key__c
            FROM FinOps_Chargeback_Snapshot__c
            WHERE Snapshot_Period__c = :safePeriod
            WITH USER_MODE
            ORDER BY Allocated_Cost_USD__c DESC
            LIMIT 500
        ];
        SObjectAccessDecision readDecision = Security.stripInaccessible(AccessType.READABLE, raw);
        for (SObject sobj : readDecision.getRecords()) {
            clean.add((FinOps_Chargeback_Snapshot__c) sobj);
        }
        return clean;
    }

    private static DigitalWalletTelemetryService resolveTelemetryService() {
        if (Test.isRunningTest() && testTelemetryServiceOverride != null) {
            return testTelemetryServiceOverride;
        }
        return new DigitalWalletTelemetryService();
    }

    private static StorageHealthDto computeStorageHealth(Integer retentionDays) {
        StorageHealthDto dto = new StorageHealthDto();
        dto.retentionDays = (retentionDays == null || retentionDays <= 0)
            ? FinOpsStorageRetentionBatch.DEFAULT_INFO_RETENTION_DAYS
            : retentionDays;
        dto.canRunStoragePurge = Schema.sObjectType.FinOps_Audit_Log__c.isDeletable();

        // Bounded COUNT queries prevent uncatchable 50,000 Query Rows LimitException on large orgs
        Integer auditCap = 10000;
        dto.auditLogCount = Schema.sObjectType.FinOps_Audit_Log__c.isAccessible()
            ? [SELECT COUNT() FROM FinOps_Audit_Log__c WITH USER_MODE LIMIT 10000]
            : 0;
        dto.chargebackRowCount = Schema.sObjectType.FinOps_Chargeback_Snapshot__c.isAccessible()
            ? [SELECT COUNT() FROM FinOps_Chargeback_Snapshot__c WITH USER_MODE LIMIT 2000]
            : 0;
        dto.discrepancyCount = Schema.sObjectType.FinOps_Invoice_Discrepancy__c.isAccessible()
            ? [SELECT COUNT() FROM FinOps_Invoice_Discrepancy__c WITH USER_MODE LIMIT 2000]
            : 0;
        dto.countCapped = (dto.auditLogCount >= auditCap);
        dto.totalRecordsCount = dto.auditLogCount + dto.chargebackRowCount + dto.discrepancyCount;
        dto.estimatedStorageKb = dto.totalRecordsCount * FinOpsStorageRetentionBatch.ESTIMATED_KB_PER_RECORD;
        dto.healthStatus = (dto.countCapped || dto.estimatedStorageKb > 15360) ? 'PRUNE_RECOMMENDED' : 'OPTIMAL';
        return dto;
    }

    private static String normalizeTimeframe(String raw) {
        if (String.isBlank(raw)) {
            return '24H';
        }
        String upper = raw.trim().toUpperCase();
        if (upper == '7D' || upper == '30D' || upper == '24H' || upper == 'QTD') {
            return upper;
        }
        return '24H';
    }

    private static Integer resolveLookbackHours(String timeframe) {
        if (timeframe == 'QTD') {
            return 2160;
        }
        if (timeframe == '7D') {
            return 168;
        }
        if (timeframe == '30D') {
            return 720;
        }
        return 24;
    }

    private static String normalizePeriod(String rawPeriod) {
        if (String.isNotBlank(rawPeriod) && Pattern.matches('^\\d{4}-\\d{2}$', rawPeriod.trim())) {
            return rawPeriod.trim();
        }
        return Datetime.now().formatGmt('yyyy-MM');
    }

    private static AuraHandledException buildSafeAuraException(String userFriendlyMessage) {
        AuraHandledException ex = new AuraHandledException(userFriendlyMessage);
        ex.setMessage(userFriendlyMessage);
        return ex;
    }
}

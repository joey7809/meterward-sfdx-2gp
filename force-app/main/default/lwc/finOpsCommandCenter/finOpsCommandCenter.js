import { LightningElement, api, wire } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getCommandCenterSummary from '@salesforce/apex/FinOpsCommandController.getCommandCenterSummary';
import getAgentCircuitCards from '@salesforce/apex/FinOpsCommandController.getAgentCircuitCards';
import runStoragePurgeNow from '@salesforce/apex/FinOpsCommandController.runStoragePurgeNow';
import runWatchdogScanNow from '@salesforce/apex/FinOpsCommandController.runWatchdogScanNow';
import scheduleWatchdogNow from '@salesforce/apex/FinOpsCommandController.scheduleWatchdogNow';

const DEFAULT_POLICY_TARGET_BOT = 'Agentforce_Service_Agent';
const MIN_RETENTION_FLOOR_DAYS = 35;

const TIMEFRAME_OPTIONS = [
    { label: 'Last 24 Hours', value: '24H' },
    { label: 'Last 7 Days', value: '7D' },
    { label: 'Last 30 Days', value: '30D' },
    { label: 'Quarter to Date (UTC)', value: 'QTD' }
];

const GROWTH_SCENARIO_OPTIONS = [
    { label: '1.0x Current Baseline', value: '1.0' },
    { label: '1.5x Seasonal Peak (+50%)', value: '1.5' },
    { label: '2.0x New Agentforce Rollout (2x)', value: '2.0' },
    { label: '3.0x Uncapped Spike Stress Test (3x)', value: '3.0' }
];

function formatNumber(val, decimals = 0) {
    const num = Number(val);
    if (!Number.isFinite(num)) {
        return '0';
    }
    return num.toLocaleString('en-US', {
        minimumFractionDigits: decimals,
        maximumFractionDigits: decimals
    });
}

function formatUsd(val) {
    return `USD ${formatNumber(val, 2)}`;
}

function extractErrorMessage(error) {
    if (!error) {
        return 'Unknown error loading FinOps Command Center telemetry.';
    }
    if (Array.isArray(error.body)) {
        return error.body.map((item) => item.message).join('; ');
    }
    if (error.body && typeof error.body.message === 'string') {
        return error.body.message;
    }
    if (typeof error.message === 'string') {
        return error.message;
    }
    return 'Unable to retrieve FinOps telemetry. Verify FinOps_Guard_Auditor permission set.';
}

export default class FinOpsCommandCenter extends LightningElement {
    @api defaultTimeframe = '24H';

    selectedTimeframe = '24H';
    summary;
    agentCards = [];
    errorMessage = '';
    isLoading = true;
    isPurging = false;
    isScanningWatchdog = false;
    isSchedulingWatchdog = false;
    isChecklistOpen = false;
    isGuideOpen = false;
    selectedGrowthScenario = '1.5';

    wiredSummaryResult;
    wiredAgentsResult;

    connectedCallback() {
        if (this.defaultTimeframe) {
            this.selectedTimeframe = this.defaultTimeframe;
        }
    }

    @wire(getCommandCenterSummary, { timeframe: '$selectedTimeframe' })
    wiredSummary(result) {
        this.wiredSummaryResult = result;
        const { data, error } = result;
        if (data) {
            this.summary = data;
            this.errorMessage = '';
            this.isLoading = false;
        } else if (error) {
            this.summary = undefined;
            this.errorMessage = extractErrorMessage(error);
            this.isLoading = false;
        }
    }

    @wire(getAgentCircuitCards)
    wiredAgents(result) {
        this.wiredAgentsResult = result;
        const { data, error } = result;
        if (data) {
            this.agentCards = Array.isArray(data) ? data : [];
        } else if (error && !this.errorMessage) {
            this.errorMessage = extractErrorMessage(error);
        }
    }

    get timeframeOptions() {
        return TIMEFRAME_OPTIONS;
    }

    get growthScenarioOptions() {
        return GROWTH_SCENARIO_OPTIONS;
    }

    get resolvedSnippetBotName() {
        const activeCard = this.agentCards.find((card) => card && card.botApiName && card.botApiName.trim());
        return activeCard ? activeCard.botApiName.trim() : DEFAULT_POLICY_TARGET_BOT;
    }

    get hasMatchingSnippetPolicy() {
        const targetLower = this.resolvedSnippetBotName.toLowerCase();
        return this.agentCards.some(
            (card) => card && card.botApiName && card.botApiName.trim().toLowerCase() === targetLower
        );
    }

    get snippetPolicyWarningText() {
        return `Warning: No active FinOps_Budget_Policy__mdt matches "${this.resolvedSnippetBotName}" in this org yet. Verify Target_Bot_Api_Name__c in Custom Metadata before deploying this snippet.`;
    }

    get sdkQuickSnippet() {
        return [
            'FinOpsGuardrailService.GuardrailRequest req = new FinOpsGuardrailService.GuardrailRequest();',
            `req.botApiName = '${this.resolvedSnippetBotName}';`,
            'req.actionUnits = requests.size();',
            'FinOpsGuardrailService.GuardrailDecision decision = FinOpsGuardrailService.checkBudget(req);',
            'if (!decision.allowed) { return fallbackResponses; }'
        ].join('\n');
    }

    get forecastMultiplier() {
        const parsed = Number(this.selectedGrowthScenario);
        return Number.isFinite(parsed) && parsed > 0 ? parsed : 1.0;
    }

    get forecastMonthlyUsd() {
        return Number(this.summary?.projectedMonthlyUsd || 0) * this.forecastMultiplier;
    }

    get formattedForecastMonthlyUsd() {
        return formatUsd(this.forecastMonthlyUsd);
    }

    get walletRemainingCredits() {
        return this.summary?.wallet?.remainingCredits ?? this.summary?.walletRemainingCredits ?? 0;
    }

    get walletEntitledCredits() {
        return this.summary?.wallet?.entitledCredits ?? this.summary?.walletEntitledCredits ?? 0;
    }

    get walletVerified() {
        if (this.summary?.wallet && typeof this.summary.wallet.available === 'boolean') {
            return this.summary.wallet.available;
        }
        return Number(this.walletEntitledCredits) > 0;
    }

    get forecastWalletRunwayText() {
        if (!this.walletVerified) {
            return 'Unverified (Digital Wallet Unavailable)';
        }
        const remaining = Number(this.walletRemainingCredits || 0);
        const dailyBurn = Number(this.summary?.dailyCreditsConsumed || 0) * this.forecastMultiplier;
        if (remaining <= 0) {
            return 'Wallet Exhausted (Overages Active)';
        }
        if (dailyBurn <= 0) {
            return '365+ days (Low Modeled Burn)';
        }
        const days = Math.max(1, Math.round(remaining / dailyBurn));
        return `${formatNumber(days, 0)} days remaining (modeled)`;
    }

    get formattedForecastProtectedUsd() {
        const dailyCapUsd = Number(this.summary?.dailyCreditCap || 0) * 0.005;
        const monthlyCapUsd = dailyCapUsd * 30;
        const prevented = Math.max(0, this.forecastMonthlyUsd - monthlyCapUsd);
        return `${formatUsd(prevented)} / mo`;
    }

    get formattedBurnUsdPerHour() {
        return `${formatUsd(this.summary?.burnRateUsdPerHour)} / hr`;
    }

    get formattedBurnCreditsPerHour() {
        return formatNumber(this.summary?.burnRateCreditsPerHour, 0);
    }

    get formattedDailyCreditsConsumed() {
        return `${formatNumber(this.summary?.dailyCreditsConsumed, 0)} cr`;
    }

    get formattedDailyCreditCap() {
        return formatNumber(this.summary?.dailyCreditCap, 0);
    }

    get clampedDailyUtilizationPct() {
        const pct = Number(this.summary?.dailyUtilizationPct || 0);
        return Math.min(100, Math.max(0, Math.round(pct)));
    }

    get formattedDailyUtilizationPct() {
        return `${formatNumber(this.summary?.dailyUtilizationPct, 1)}%`;
    }

    get dailyUtilizationToneClass() {
        const pct = Number(this.summary?.dailyUtilizationPct || 0);
        if (pct >= 90) {
            return 'fgd-tone-danger';
        }
        if (pct >= 75) {
            return 'fgd-tone-warning';
        }
        return 'fgd-tone-healthy';
    }

    get formattedProjectedMonthlyUsd() {
        return formatUsd(this.summary?.projectedMonthlyUsd);
    }

    get formattedWalletSummary() {
        if (!this.walletVerified) {
            return 'Digital Wallet: Unverified (configure computeConsumption)';
        }
        return `Wallet Remaining: ${formatNumber(this.walletRemainingCredits, 0)} / ${formatNumber(this.walletEntitledCredits, 0)} credits`;
    }

    get enforcedHardStopCount() {
        if (this.summary?.enforcedHardStopCount !== undefined && this.summary?.enforcedHardStopCount !== null) {
            return Number(this.summary.enforcedHardStopCount);
        }
        const total = Number(this.summary?.activePoliciesCount || 0);
        const observe = Number(this.summary?.observeOnlyPoliciesCount || 0);
        const allowlisted = Number(this.summary?.allowlistedPoliciesCount || 0);
        return Math.max(0, total - observe - allowlisted);
    }

    get trippedSummaryText() {
        const tripped = Number(this.summary?.trippedCircuitsCount || 0);
        const enforced = this.enforcedHardStopCount;
        const observe = Number(this.summary?.observeOnlyPoliciesCount || 0);
        return `${tripped} Tripped / ${enforced} Enforced (${observe} Observe-Only)`;
    }

    get openDiscrepanciesCount() {
        return Number(this.summary?.openDiscrepanciesCount || 0);
    }

    get formattedDisputedUsd() {
        return formatUsd(this.summary?.disputedAmountUsd);
    }

    get postureSummaryText() {
        const enforced = this.enforcedHardStopCount;
        const observe = Number(this.summary?.observeOnlyPoliciesCount || 0);
        const allowlisted = Number(this.summary?.allowlistedPoliciesCount || 0);
        return `Enforced: ${enforced} | Observe-Only: ${observe} | Allowlisted: ${allowlisted}`;
    }

    get isPartialWindow() {
        return this.summary?.isPartialWindow === true;
    }

    get windowCoverageNote() {
        return (
            this.summary?.windowCoverageNote ||
            `Partial window: INFO telemetry retention covers fewer days than the selected ${this.selectedTimeframe} period.`
        );
    }

    get hasSandboxLeak() {
        return Boolean(
            this.summary?.sandboxOrgDetected || Number(this.summary?.sandboxCreditsConsumed || 0) > 0
        );
    }

    get sandboxLeakMessage() {
        const cr = formatNumber(this.summary?.sandboxCreditsConsumed, 0);
        return this.summary?.sandboxOrgDetected
            ? `Sandbox org detected via DomainParser. ${cr} Flex Credits logged against shared pool in ${this.selectedTimeframe}.`
            : `${cr} Sandbox Flex Credits observed in ${this.selectedTimeframe} (verify shared production pool allocation).`;
    }

    get formattedSandboxLeakUsd() {
        const credits = Number(this.summary?.sandboxCreditsConsumed || 0);
        return formatUsd(credits * 0.005);
    }

    get hasStorageHealth() {
        return Boolean(this.summary?.storageHealth);
    }

    get storageStatusLabel() {
        return this.summary?.storageHealth?.healthStatus || 'OPTIMAL';
    }

    get canRunStoragePurge() {
        return this.summary?.storageHealth?.canRunStoragePurge !== false;
    }

    get canManageWatchdog() {
        if (this.summary?.storageHealth?.canRunStoragePurge === false) {
            return false;
        }
        if (this.hasAgentCards && this.agentCards.every((card) => card.canManageKillSwitch === false)) {
            return false;
        }
        return true;
    }

    get isWatchdogBusy() {
        return this.isLoading || this.isScanningWatchdog || this.isSchedulingWatchdog;
    }

    get watchdogScanLabel() {
        return this.isScanningWatchdog ? 'Scanning Watchdog...' : 'Run Watchdog Scan';
    }

    get watchdogScheduleLabel() {
        return this.isSchedulingWatchdog ? 'Scheduling 15m Watchdog...' : 'Enable 15m Watchdog';
    }

    get effectiveRetentionDays() {
        const configured = Number(this.summary?.storageHealth?.retentionDays || MIN_RETENTION_FLOOR_DAYS);
        return Math.max(MIN_RETENTION_FLOOR_DAYS, configured);
    }

    get storageSummaryText() {
        const sh = this.summary?.storageHealth;
        if (!sh) return '';
        const kb = formatNumber(sh.estimatedStorageKb, 0);
        const rows = formatNumber(sh.totalRecordsCount, 0);
        const suffix = sh.countCapped ? '+' : '';
        return `Footprint: ~${kb} KB across ${rows}${suffix} records | INFO retention: ${this.effectiveRetentionDays}d floor (close & dispute holds active) | Governance logs: 365d`;
    }

    get circuitLayers() {
        const l1 = this.summary?.layer1Status || 'UNVERIFIED';
        const l2 = this.summary?.layer2Status || 'UNVERIFIED';
        const l3 = this.summary?.layer3Status || 'UNVERIFIED';
        return [
            {
                id: 'layer1',
                testId: 'layer-1-card',
                title: 'Layer 1 — Inline Guardrail',
                statusLabel: l1,
                latencyText: 'Inline evaluation (measure live p50/p95 in subscriber org)',
                mechanism: 'Org Cache partition (local.FinOpsGuard) + durable counter fallback',
                cardClass: this.computeLayerCardClass(l1)
            },
            {
                id: 'layer2',
                testId: 'layer-2-card',
                title: 'Layer 2 — Async BotVersion Queue',
                statusLabel: l2,
                latencyText: 'Asynchronous deactivation (confirm BotVersion.Status in audit log)',
                mechanism: 'FinOps_Circuit_Trip__e -> AgentKillSwitchQueueable -> ConnectApi.BotVersionActivation',
                cardClass: this.computeLayerCardClass(l2)
            },
            {
                id: 'layer3',
                testId: 'layer-3-card',
                title: 'Layer 3 — Reconciliation & Polling',
                statusLabel: l3,
                latencyText: '15-minute polling cadence (subject to Digital Wallet telemetry lag)',
                mechanism: 'TenantEnrichedUsageEvent__dll + Digital Wallet computeConsumption',
                cardClass: this.computeLayerCardClass(l3)
            }
        ];
    }

    computeLayerCardClass(status) {
        const upper = String(status || '').toUpperCase();
        if (upper.includes('TRIP') || upper.includes('ERROR') || upper.includes('BLOCK') || upper.includes('KILL_REQUESTED')) {
            return 'fgd-layer-card fgd-layer-card-danger slds-p-around_small';
        }
        if (
            upper.includes('WARN') ||
            upper.includes('DEGRAD') ||
            upper.includes('UNVERIF') ||
            upper.includes('OBSERVE') ||
            upper.includes('FALLBACK')
        ) {
            return 'fgd-layer-card fgd-layer-card-warning slds-p-around_small';
        }
        return 'fgd-layer-card fgd-layer-card-healthy slds-p-around_small';
    }

    get normalizedAlerts() {
        const raw = this.summary?.activeAlerts;
        if (!Array.isArray(raw)) {
            return [];
        }
        return raw.map((item, idx) => {
            if (typeof item === 'string') {
                return {
                    key: `alert-${idx}`,
                    severity: 'HIGH',
                    title: item,
                    detail: 'Active FinOps budget guardrail notification.',
                    resourceLabel: this.selectedTimeframe,
                    rowClass: 'fgd-alert-item fgd-alert-warning slds-p-around_small slds-m-bottom_x-small'
                };
            }
            const sev = String(item.severity || 'WARN').toUpperCase();
            const isCritical = sev === 'CRITICAL' || sev === 'HIGH' || sev === 'BLOCK';
            return {
                key: item.id || `alert-${idx}`,
                severity: sev,
                title: item.title || item.message || 'FinOps Budget Alert',
                detail: item.detail || item.description || '',
                resourceLabel: item.botApiName || item.resourceApiName || item.layer || '',
                rowClass: isCritical
                    ? 'fgd-alert-item fgd-alert-critical slds-p-around_small slds-m-bottom_x-small'
                    : 'fgd-alert-item fgd-alert-warning slds-p-around_small slds-m-bottom_x-small'
            };
        });
    }

    get alertCount() {
        return this.normalizedAlerts.length;
    }

    get hasActiveAlerts() {
        return this.normalizedAlerts.length > 0;
    }

    get hasAgentCards() {
        return Array.isArray(this.agentCards) && this.agentCards.length > 0;
    }

    get briefCopyDisabled() {
        return this.isLoading || !this.summary;
    }

    get checklistToggleLabel() {
        return this.isChecklistOpen ? 'Hide Checklist' : 'Inspect Checklist';
    }

    get readinessItems() {
        const serverItems = this.summary?.readinessItems;
        const rawItems =
            Array.isArray(serverItems) && serverItems.length > 0 ? serverItems : this.buildFallbackReadinessItems();

        return rawItems.map((item, idx) => {
            const normalizedStatus = String(item.status || 'UNVERIFIED').toUpperCase();
            const isReady = normalizedStatus === 'READY';
            const nextRunNote = item.nextScheduledRun ? ` Next scheduled run: ${item.nextScheduledRun}.` : '';
            return {
                id: item.id || `readiness-${idx}`,
                title: item.title || `Readiness Check ${idx + 1}`,
                detail: `${item.detail || 'Verification pending.'}${nextRunNote}`,
                statusLabel: normalizedStatus,
                passed: isReady,
                rowClass: isReady
                    ? 'fgd-alert-item fgd-alert-healthy slds-p-around_small slds-m-bottom_x-small'
                    : 'fgd-alert-item fgd-alert-warning slds-p-around_small slds-m-bottom_x-small'
            };
        });
    }

    buildFallbackReadinessItems() {
        const policies = Number(this.summary?.activePoliciesCount || 0);
        const enforced = this.enforcedHardStopCount;
        const observe = Number(this.summary?.observeOnlyPoliciesCount || 0);
        const allowlisted = Number(this.summary?.allowlistedPoliciesCount || 0);
        return [
            {
                id: 'zero-egress-security',
                title: '1. Zero-Egress Core & AppExchange Review',
                status: 'UNVERIFIED',
                detail: 'Core Apex/LWC contains 0 outbound HTTP callouts; AppExchange Security Review and subscriber org egress perimeter require external confirmation.'
            },
            {
                id: 'budget-policies',
                title: '2. Budget Policies & Enforcement Posture',
                status: policies > 0 && enforced > 0 ? 'READY' : 'WARNING',
                detail:
                    policies > 0
                        ? `${policies} active policy(ies): ${enforced} Enforced Hard-Stop, ${observe} Observe-Only, ${allowlisted} Allowlisted.`
                        : '0 active FinOps_Budget_Policy__mdt records detected.'
            },
            {
                id: 'cache-health',
                title: '3. Platform Cache & Guardrail Counter Health',
                status: 'UNVERIFIED',
                detail: 'Live Platform Cache verification data was not returned; inspect active policies in org.'
            },
            {
                id: 'storage-retention',
                title: '4. Nightly Storage Retention (>=35d Floor)',
                status: 'NOT_SCHEDULED',
                detail: 'CronTrigger verification unavailable; confirm MeterWard_Nightly_Storage_Retention is scheduled.'
            },
            {
                id: 'watchdog-alerts',
                title: '5. 15-Minute Watchdog & Native Alerts',
                status: 'NOT_SCHEDULED',
                detail: 'CronTrigger and MeterWard_FinOps_Alert status not verified; enable 15m Watchdog and test delivery.'
            }
        ];
    }

    get readinessScoreBadge() {
        const items = this.readinessItems;
        const readyCount = items.filter((item) => item.passed).length;
        return `${readyCount}/${items.length} VERIFIED`;
    }

    buildExecutiveBriefMarkdown() {
        return [
            `# MeterWard FinOps Executive Brief (${this.selectedTimeframe})`,
            `- **Modeled Burn Rate:** ${this.formattedBurnUsdPerHour} (${this.formattedBurnCreditsPerHour} Flex Credits/hr)`,
            `- **Daily Utilization:** ${this.formattedDailyUtilizationPct} (${this.formattedDailyCreditsConsumed} / ${this.formattedDailyCreditCap} cap)`,
            `- **Projected Monthly Run-Rate (Illustrative):** ${this.formattedProjectedMonthlyUsd}`,
            `- **${this.formattedWalletSummary}**`,
            `- **Circuit Posture:** ${this.trippedSummaryText} (${this.postureSummaryText})`,
            `- **Sandbox Pool Activity:** ${this.formattedSandboxLeakUsd}`,
            `- **Open Invoice Variances Pending Review:** ${this.openDiscrepanciesCount} (${this.formattedDisputedUsd})`,
            `- **Readiness Checks:** ${this.readinessScoreBadge} | Zero-Egress Core (0 HTTP Callouts)`
        ].join('\n');
    }

    handleToggleChecklist() {
        this.isChecklistOpen = !this.isChecklistOpen;
    }

    handleGrowthScenarioChange(event) {
        if (event.detail && event.detail.value) {
            this.selectedGrowthScenario = event.detail.value;
        }
    }

    handleOpenGuide() {
        this.isGuideOpen = true;
        Promise.resolve().then(() => {
            const closeBtn = this.template.querySelector('[data-testid="close-guide-btn"]');
            if (closeBtn && typeof closeBtn.focus === 'function') {
                closeBtn.focus();
            }
        });
    }

    handleCloseGuide() {
        this.isGuideOpen = false;
        Promise.resolve().then(() => {
            const trigger = this.template.querySelector('[data-testid="setup-guide-btn"]');
            if (trigger && typeof trigger.focus === 'function') {
                trigger.focus();
            }
        });
    }

    handleGuideKeyDown(event) {
        if (event.key === 'Escape') {
            this.handleCloseGuide();
        }
    }

    async handleCopySdkSnippet() {
        try {
            if (typeof navigator !== 'undefined' && navigator.clipboard && navigator.clipboard.writeText) {
                await navigator.clipboard.writeText(this.sdkQuickSnippet);
            }
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Apex SDK Snippet Copied',
                    message: `Copied FinOpsGuardrailService.checkBudget() snippet targeting ${this.resolvedSnippetBotName}.`,
                    variant: 'success'
                })
            );
        } catch (err) {
            this.errorMessage = extractErrorMessage(err);
        }
    }

    async handleCopyExecutiveBrief() {
        if (!this.summary) {
            return;
        }
        const brief = this.buildExecutiveBriefMarkdown();
        try {
            if (typeof navigator !== 'undefined' && navigator.clipboard && navigator.clipboard.writeText) {
                await navigator.clipboard.writeText(brief);
            }
            this.dispatchEvent(
                new CustomEvent('briefcopied', {
                    detail: { timeframe: this.selectedTimeframe, markdown: brief }
                })
            );
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Executive Brief Copied',
                    message: `Copied ${this.selectedTimeframe} FinOps Markdown summary.`,
                    variant: 'success'
                })
            );
        } catch (err) {
            this.errorMessage = extractErrorMessage(err);
        }
    }

    handleTimeframeChange(event) {
        const nextFrame = event.detail.value;
        if (!nextFrame || nextFrame === this.selectedTimeframe) {
            return;
        }
        this.selectedTimeframe = nextFrame;
        this.isLoading = true;
    }

    async handleRefresh() {
        this.isLoading = true;
        try {
            const tasks = [];
            if (this.wiredSummaryResult) {
                tasks.push(refreshApex(this.wiredSummaryResult));
            }
            if (this.wiredAgentsResult) {
                tasks.push(refreshApex(this.wiredAgentsResult));
            }
            await Promise.all(tasks);
        } catch (err) {
            this.errorMessage = extractErrorMessage(err);
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Telemetry Refresh Failed',
                    message: this.errorMessage,
                    variant: 'error'
                })
            );
        } finally {
            this.isLoading = false;
        }
    }

    async handleChildCircuitAction() {
        await this.handleRefresh();
    }

    async handleRunStoragePurge() {
        this.isPurging = true;
        try {
            const days = this.effectiveRetentionDays;
            await runStoragePurgeNow({ retentionDays: days });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Storage Retention Purge Queued',
                    message: `Pruning closed, non-disputed INFO telemetry older than ${days} days (35-day minimum floor enforced).`,
                    variant: 'success'
                })
            );
            await this.handleRefresh();
        } catch (err) {
            this.errorMessage = extractErrorMessage(err);
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Storage Purge Failed',
                    message: this.errorMessage,
                    variant: 'error'
                })
            );
        } finally {
            this.isPurging = false;
        }
    }

    async handleRunWatchdogScan() {
        this.isScanningWatchdog = true;
        try {
            const evaluated = Number((await runWatchdogScanNow()) || 0);
            const message =
                evaluated > 0
                    ? `Evaluated ${formatNumber(evaluated, 0)} burn-rate anomaly signal(s) across active agents.`
                    : 'Watchdog scan complete: 0 burn-rate anomalies detected across active agents.';
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Watchdog Scan Complete',
                    message,
                    variant: 'success'
                })
            );
            await this.handleRefresh();
        } catch (err) {
            this.errorMessage = extractErrorMessage(err);
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Watchdog Scan Failed',
                    message: this.errorMessage,
                    variant: 'error'
                })
            );
        } finally {
            this.isScanningWatchdog = false;
        }
    }

    async handleScheduleWatchdog() {
        this.isSchedulingWatchdog = true;
        try {
            const jobCount = Number((await scheduleWatchdogNow()) || 0);
            this.dispatchEvent(
                new ShowToastEvent({
                    title: '15-Minute Watchdog Scheduled',
                    message: `${formatNumber(jobCount, 0)} quarterly Watchdog polling job(s) scheduled (00/15/30/45).`,
                    variant: 'success'
                })
            );
            await this.handleRefresh();
        } catch (err) {
            this.errorMessage = extractErrorMessage(err);
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Watchdog Schedule Failed',
                    message: this.errorMessage,
                    variant: 'error'
                })
            );
        } finally {
            this.isSchedulingWatchdog = false;
        }
    }
}

import { LightningElement, api, wire } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getCommandCenterSummary from '@salesforce/apex/FinOpsCommandController.getCommandCenterSummary';
import getAgentCircuitCards from '@salesforce/apex/FinOpsCommandController.getAgentCircuitCards';
import runStoragePurgeNow from '@salesforce/apex/FinOpsCommandController.runStoragePurgeNow';
import runWatchdogScanNow from '@salesforce/apex/FinOpsCommandController.runWatchdogScanNow';
import scheduleWatchdogNow from '@salesforce/apex/FinOpsCommandController.scheduleWatchdogNow';

const TIMEFRAME_OPTIONS = [
    { label: 'Last 24 Hours', value: '24H' },
    { label: 'Last 7 Days', value: '7D' },
    { label: 'Last 30 Days', value: '30D' },
    { label: 'Quarter to Date', value: 'QTD' }
];

const GROWTH_SCENARIO_OPTIONS = [
    { label: '1.0x Current Baseline', value: '1.0' },
    { label: '1.5x Seasonal Peak (+50%)', value: '1.5' },
    { label: '2.0x New Agentforce Rollout (2x)', value: '2.0' },
    { label: '3.0x Uncapped Spike Stress Test (3x)', value: '3.0' }
];

const SDK_QUICK_SNIPPET = [
    'FinOpsGuardrailService.GuardrailRequest req = new FinOpsGuardrailService.GuardrailRequest();',
    "req.botApiName = 'Service_Agent_Production';",
    'req.actionUnits = requests.size();',
    'FinOpsGuardrailService.GuardrailDecision decision = FinOpsGuardrailService.checkBudget(req);',
    'if (!decision.allowed) { return fallbackResponses; }'
].join('\n');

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

    get sdkQuickSnippet() {
        return SDK_QUICK_SNIPPET;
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

    get forecastWalletRunwayText() {
        const remaining = Number(this.summary?.walletRemainingCredits || 0);
        const dailyBurn = Number(this.summary?.dailyCreditsConsumed || 0) * this.forecastMultiplier;
        if (remaining <= 0) {
            return 'Wallet Exhausted (Overages Active)';
        }
        if (dailyBurn <= 0) {
            return '365+ days (Low Burn)';
        }
        const days = Math.max(1, Math.round(remaining / dailyBurn));
        return `${formatNumber(days, 0)} days remaining`;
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

    get formattedWalletRemaining() {
        return formatNumber(this.summary?.walletRemainingCredits, 0);
    }

    get formattedWalletEntitled() {
        return formatNumber(this.summary?.walletEntitledCredits, 0);
    }

    get trippedSummaryText() {
        const tripped = Number(this.summary?.trippedCircuitsCount || 0);
        const total = Number(this.summary?.activePoliciesCount || 0);
        return `${tripped} Tripped / ${total} Armed`;
    }

    get openDiscrepanciesCount() {
        return Number(this.summary?.openDiscrepanciesCount || 0);
    }

    get formattedDisputedUsd() {
        return formatUsd(this.summary?.disputedAmountUsd);
    }

    get postureSummaryText() {
        const observe = Number(this.summary?.observeOnlyPoliciesCount || 0);
        const allowlisted = Number(this.summary?.allowlistedPoliciesCount || 0);
        return `Observe-Only: ${observe} | Allowlisted: ${allowlisted}`;
    }

    get hasSandboxLeak() {
        return Boolean(
            this.summary?.sandboxOrgDetected || Number(this.summary?.sandboxCreditsConsumed || 0) > 0
        );
    }

    get sandboxLeakMessage() {
        const cr = formatNumber(this.summary?.sandboxCreditsConsumed, 0);
        return this.summary?.sandboxOrgDetected
            ? `Sandbox org auto-detected via zero-SOQL DomainParser. ${cr} Flex Credits drawn from production pool in ${this.selectedTimeframe}.`
            : `${cr} Sandbox Flex Credits drained production pool in ${this.selectedTimeframe} (blind in native Digital Wallet).`;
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

    get storageSummaryText() {
        const sh = this.summary?.storageHealth;
        if (!sh) return '';
        const kb = formatNumber(sh.estimatedStorageKb, 0);
        const rows = formatNumber(sh.totalRecordsCount, 0);
        const suffix = sh.countCapped ? '+' : '';
        const days = Number(sh.retentionDays || 30);
        return `Footprint: ~${kb} KB across ${rows}${suffix} records | INFO retention: ${days}d (Recycle-Bin-free purge) | Governance logs: 365d`;
    }

    get circuitLayers() {
        const l1 = this.summary?.layer1Status || 'ACTIVE';
        const l2 = this.summary?.layer2Status || 'ARMED';
        const l3 = this.summary?.layer3Status || 'ACTIVE';
        return [
            {
                id: 'layer1',
                testId: 'layer-1-card',
                title: 'Layer 1 — Inline Guardrail',
                statusLabel: l1,
                latencyText: '<50ms inline interception • 0 extra Flex Credits',
                mechanism: 'Provider Free Platform Cache (local.FinOpsGuard) + Hierarchy Custom Setting fallback',
                cardClass: this.computeLayerCardClass(l1)
            },
            {
                id: 'layer2',
                testId: 'layer-2-card',
                title: 'Layer 2 — Autonomous Bot Kill-Switch',
                statusLabel: l2,
                latencyText: '~1-3s async bot deactivation',
                mechanism: 'FinOps_Circuit_Trip__e -> AgentKillSwitchQueueable -> ConnectApi.BotVersionActivation',
                cardClass: this.computeLayerCardClass(l2)
            },
            {
                id: 'layer3',
                testId: 'layer-3-card',
                title: 'Layer 3 — Forensic Reconciliation',
                statusLabel: l3,
                latencyText: 'Daily 0-credit telemetry reconciliation',
                mechanism: 'TenantEnrichedUsageEvent__dll + Digital Wallet computeConsumption vs Order Form',
                cardClass: this.computeLayerCardClass(l3)
            }
        ];
    }

    computeLayerCardClass(status) {
        const upper = String(status || '').toUpperCase();
        if (upper.includes('TRIP') || upper.includes('ERROR') || upper.includes('BLOCK')) {
            return 'fgd-layer-card fgd-layer-card-danger slds-p-around_small';
        }
        if (upper.includes('WARN') || upper.includes('DEGRAD') || upper.includes('UNMAP')) {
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
        const policies = Number(this.summary?.activePoliciesCount || 0);
        const observe = Number(this.summary?.observeOnlyPoliciesCount || 0);
        const allowlisted = Number(this.summary?.allowlistedPoliciesCount || 0);
        const l1 = String(this.summary?.layer1Status || 'ACTIVE').toUpperCase();
        const l2 = String(this.summary?.layer2Status || 'ARMED').toUpperCase();
        const l3 = String(this.summary?.layer3Status || 'ACTIVE').toUpperCase();
        const layersReady =
            !l1.includes('ERROR') && !l1.includes('DEGRAD') && !l2.includes('ERROR') && !l2.includes('DEGRAD');
        const sh = this.summary?.storageHealth;
        const storageStatus = String(sh?.healthStatus || 'OPTIMAL').toUpperCase();
        const storageReady = !sh || (storageStatus !== 'WARNING' && storageStatus !== 'PRUNE_RECOMMENDED');
        const watchdogAlertsReady = !l3.includes('ALERTS PENDING') && !l3.includes('ALERT_WARN');

        const items = [
            {
                id: 'zero-egress',
                passed: true,
                title: '1. Zero-Egress Boundary Verified',
                detail: '0 external callouts, 0 Remote Site Settings, 0 Named Credentials — inherits your Salesforce SOC 2 / Shield controls.'
            },
            {
                id: 'policies',
                passed: policies > 0,
                title: '2. Budget Policies & Safe Observe-Only Posture',
                detail:
                    policies > 0
                        ? `${policies} policies configured (${observe} Observe-Only, ${allowlisted} Allowlisted critical flows).`
                        : 'Add at least one FinOps_Budget_Policy__mdt record in Setup -> Custom Metadata Types.'
            },
            {
                id: 'circuit-layers',
                passed: layersReady,
                title: '3. 3-Layer Circuit-Breaker & Cache Readiness',
                detail: layersReady
                    ? `Layer 1 (${l1}) + Layer 2 (${l2}) armed (<50ms inline wrapper + ~1-3s autonomous deactivation).`
                    : `Review degraded layer state (L1: ${l1}, L2: ${l2}) and verify PlatformEventSubscriberConfig user permissions.`
            },
            {
                id: 'storage-retention',
                passed: storageReady,
                title: '4. Automated Data Storage Retention (2 KB/record)',
                detail: sh
                    ? `Current footprint ~${formatNumber(sh.estimatedStorageKb, 0)} KB with ${Number(sh.retentionDays || 30)}-day Recycle-Bin-free INFO purge.`
                    : 'Schedule FinOpsStorageRetentionScheduler.scheduleNightly(30) to bound long-term Salesforce Data Storage.'
            },
            {
                id: 'watchdog-native-alerts',
                passed: watchdogAlertsReady,
                failStatusLabel: 'WARNING',
                title: '5. Zero-Touch 15-Min Watchdog & Native Alerts',
                detail: watchdogAlertsReady
                    ? 'Native Salesforce Bell & Admin Email alerts active (Zero-Egress) with automatic 15-minute watchdog protection for unwrapped agents.'
                    : 'Deploy MeterWard_FinOps_Alert notification type and enable the 15-minute watchdog for Bell/Email alerts and unwrapped-agent protection.'
            }
        ];

        return items.map((item) => ({
            ...item,
            statusLabel: item.passed ? 'READY' : item.failStatusLabel || 'ACTION NEEDED',
            rowClass: item.passed
                ? 'fgd-alert-item fgd-alert-healthy slds-p-around_small slds-m-bottom_x-small'
                : 'fgd-alert-item fgd-alert-warning slds-p-around_small slds-m-bottom_x-small'
        }));
    }

    get readinessScoreBadge() {
        const items = this.readinessItems;
        const readyCount = items.filter((item) => item.passed).length;
        return `${readyCount}/${items.length} READY`;
    }

    buildExecutiveBriefMarkdown() {
        return [
            `# MeterWard FinOps Executive Brief (${this.selectedTimeframe})`,
            `- **Live Burn Rate:** ${this.formattedBurnUsdPerHour} (${this.formattedBurnCreditsPerHour} Flex Credits/hr)`,
            `- **Daily Utilization:** ${this.formattedDailyUtilizationPct} (${this.formattedDailyCreditsConsumed} / ${this.formattedDailyCreditCap} cap)`,
            `- **Projected Monthly Spend:** ${this.formattedProjectedMonthlyUsd}`,
            `- **Wallet Remaining:** ${this.formattedWalletRemaining} / ${this.formattedWalletEntitled} Flex Credits`,
            `- **Circuit State:** ${this.trippedSummaryText} (${this.postureSummaryText})`,
            `- **Sandbox Leak Exposure (16 cr/action):** ${this.formattedSandboxLeakUsd}`,
            `- **Open Billing Disputes:** ${this.openDiscrepanciesCount} (${this.formattedDisputedUsd})`,
            `- **Readiness Score:** ${this.readinessScoreBadge} | Zero-Egress 2GP Verified`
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
    }

    handleCloseGuide() {
        this.isGuideOpen = false;
    }

    handleGuideKeyDown(event) {
        if (event.key === 'Escape') {
            this.isGuideOpen = false;
        }
    }

    async handleCopySdkSnippet() {
        try {
            if (typeof navigator !== 'undefined' && navigator.clipboard && navigator.clipboard.writeText) {
                await navigator.clipboard.writeText(SDK_QUICK_SNIPPET);
            }
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Apex SDK Snippet Copied',
                    message: 'Copied 0-credit FinOpsGuardrailService.checkBudget() wrapper snippet.',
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
                    message: `Copied ${this.selectedTimeframe} FinOps Markdown summary for Slack, Teams, or CFO email.`,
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
            const days = Number(this.summary?.storageHealth?.retentionDays || 30);
            await runStoragePurgeNow({ retentionDays: days });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Storage Retention Purge Queued',
                    message: `Pruning INFO telemetry older than ${days} days (Recycle Bin emptied automatically).`,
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
                    ? `Evaluated ${formatNumber(evaluated, 0)} burn-rate anomaly signal(s) across active agents; native Bell/Email alerts updated.`
                    : 'Watchdog scan complete: 0 burn-rate anomalies detected across active agents.';
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Zero-Touch Watchdog Scan Complete',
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
                    title: '15-Minute Watchdog Enabled',
                    message: `${formatNumber(jobCount, 0)} quarterly Zero-Touch Watchdog job(s) scheduled (00/15/30/45) with native Bell & Email alerts.`,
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

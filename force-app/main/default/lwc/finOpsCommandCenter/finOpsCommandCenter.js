import { LightningElement, api, wire } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getCommandCenterSummary from '@salesforce/apex/FinOpsCommandController.getCommandCenterSummary';
import getAgentCircuitCards from '@salesforce/apex/FinOpsCommandController.getAgentCircuitCards';
import runStoragePurgeNow from '@salesforce/apex/FinOpsCommandController.runStoragePurgeNow';

const TIMEFRAME_OPTIONS = [
    { label: 'Last 24 Hours', value: '24H' },
    { label: 'Last 7 Days', value: '7D' },
    { label: 'Last 30 Days', value: '30D' },
    { label: 'Quarter to Date', value: 'QTD' }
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
}

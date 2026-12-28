import { LightningElement, api, wire } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getCommandCenterSummary from '@salesforce/apex/FinOpsCommandController.getCommandCenterSummary';
import getAgentCircuitCards from '@salesforce/apex/FinOpsCommandController.getAgentCircuitCards';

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
        this.selectedTimeframe = event.detail.value;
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
}

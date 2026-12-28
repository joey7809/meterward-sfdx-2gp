import { createElement } from 'lwc';
import FinOpsCommandCenter from 'c/finOpsCommandCenter';
import getCommandCenterSummary from '@salesforce/apex/FinOpsCommandController.getCommandCenterSummary';
import getAgentCircuitCards from '@salesforce/apex/FinOpsCommandController.getAgentCircuitCards';
import { refreshApex } from '@salesforce/apex';

jest.mock(
    '@salesforce/apex',
    () => ({
        refreshApex: jest.fn(() => Promise.resolve())
    }),
    { virtual: true }
);

jest.mock(
    '@salesforce/apex/FinOpsCommandController.getCommandCenterSummary',
    () => {
        const { createApexTestWireAdapter } = require('@salesforce/sfdx-lwc-jest');
        return { default: createApexTestWireAdapter(jest.fn()) };
    },
    { virtual: true }
);

jest.mock(
    '@salesforce/apex/FinOpsCommandController.getAgentCircuitCards',
    () => {
        const { createApexTestWireAdapter } = require('@salesforce/sfdx-lwc-jest');
        return { default: createApexTestWireAdapter(jest.fn()) };
    },
    { virtual: true }
);

const MOCK_SUMMARY = {
    timeframe: '24H',
    burnRateCreditsPerHour: 1850,
    burnRateUsdPerHour: 9.25,
    dailyCreditsConsumed: 36400,
    dailyCreditCap: 50000,
    dailyUtilizationPct: 72.8,
    projectedMonthlyUsd: 6660.0,
    activePoliciesCount: 4,
    trippedCircuitsCount: 1,
    openDiscrepanciesCount: 2,
    disputedAmountUsd: 1420.5,
    layer1Status: 'ACTIVE',
    layer2Status: 'ARMED',
    layer3Status: 'ACTIVE',
    walletEntitledCredits: 1000000,
    walletConsumedCredits: 420000,
    walletRemainingCredits: 580000,
    activeAlerts: [
        {
            id: 'alt-1',
            severity: 'CRITICAL',
            title: 'Case_Escalation_Bot approaching hourly cap',
            detail: 'Layer 1 inline guardrail throttled 14 excess actions.',
            botApiName: 'Case_Escalation_Bot'
        }
    ],
    recentAuditLogs: []
};

const MOCK_AGENTS = [
    {
        policyDeveloperName: 'Support_Triage_Policy',
        botApiName: 'Support_Triage_Agent',
        botVersionId: '0X9000000000001AAA',
        departmentCostCenter: 'Customer Support',
        actionMode: 'HARD_BLOCK',
        autoKillEnabled: true,
        isTripped: false,
        hourlyActionsUsed: 120,
        hourlyActionCap: 500,
        hourlyUtilizationPct: 24,
        dailyCreditsUsed: 4200,
        dailyCreditCap: 15000,
        dailyUtilizationPct: 28,
        inlineLatencyBadge: '<50ms inline guardrail',
        deactivationLatencyBadge: '~1-3s bot deactivation',
        cacheSource: 'Platform Cache',
        canManageKillSwitch: true
    }
];

async function flushPromises() {
    await Promise.resolve();
    await Promise.resolve();
}

describe('c-fin-ops-command-center', () => {
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        jest.clearAllMocks();
    });

    it('renders executive KPIs, 3 circuit-breaker layers, alerts, and child agent cards', async () => {
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        document.body.appendChild(element);

        getCommandCenterSummary.emit(MOCK_SUMMARY);
        getAgentCircuitCards.emit(MOCK_AGENTS);
        await flushPromises();

        const burnKpi = element.shadowRoot.querySelector('[data-testid="kpi-burn-usd"]');
        expect(burnKpi.textContent).toContain('USD 9.25 / hr');

        const dailyPct = element.shadowRoot.querySelector('[data-testid="kpi-daily-pct"]');
        expect(dailyPct.textContent).toContain('72.8%');

        const projectedUsd = element.shadowRoot.querySelector('[data-testid="kpi-projected-usd"]');
        expect(projectedUsd.textContent).toContain('USD 6,660.00');

        const layer1 = element.shadowRoot.querySelector('[data-testid="layer-1-card"]');
        const layer2 = element.shadowRoot.querySelector('[data-testid="layer-2-card"]');
        const layer3 = element.shadowRoot.querySelector('[data-testid="layer-3-card"]');
        expect(layer1.textContent).toContain('<50ms');
        expect(layer2.textContent).toContain('~1-3s');
        expect(layer3.textContent).toContain('Daily 0-credit');

        const alertRows = element.shadowRoot.querySelectorAll('[data-testid="alert-row"]');
        expect(alertRows.length).toBe(1);
        expect(alertRows[0].textContent).toContain('Case_Escalation_Bot');

        const childCards = element.shadowRoot.querySelectorAll('c-agent-circuit-breaker-card');
        expect(childCards.length).toBe(1);
    });

    it('updates wired timeframe parameter when timeframe combobox changes', async () => {
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        document.body.appendChild(element);

        getCommandCenterSummary.emit(MOCK_SUMMARY);
        await flushPromises();

        const combo = element.shadowRoot.querySelector('[data-testid="timeframe-select"]');
        combo.dispatchEvent(new CustomEvent('change', { detail: { value: '7D' } }));
        await flushPromises();

        expect(getCommandCenterSummary.getLastConfig()).toEqual({ timeframe: '7D' });
    });

    it('refreshes wired telemetry on refresh button click and child circuitaction event', async () => {
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        document.body.appendChild(element);

        getCommandCenterSummary.emit(MOCK_SUMMARY);
        getAgentCircuitCards.emit(MOCK_AGENTS);
        await flushPromises();

        const refreshBtn = element.shadowRoot.querySelector('[data-testid="refresh-button"]');
        refreshBtn.click();
        await flushPromises();
        expect(refreshApex).toHaveBeenCalledTimes(2);

        const childCard = element.shadowRoot.querySelector('c-agent-circuit-breaker-card');
        childCard.dispatchEvent(new CustomEvent('circuitaction', { detail: { mode: 'KILL' } }));
        await flushPromises();
        expect(refreshApex).toHaveBeenCalledTimes(4);
    });

    it('displays empty healthy state when there are no active alerts', async () => {
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        document.body.appendChild(element);

        getCommandCenterSummary.emit({ ...MOCK_SUMMARY, activeAlerts: [] });
        await flushPromises();

        const emptyState = element.shadowRoot.querySelector('[data-testid="no-alerts-state"]');
        expect(emptyState).not.toBeNull();
    });

    it('renders accessible error banner when Apex wire returns an error', async () => {
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        document.body.appendChild(element);

        getCommandCenterSummary.error({ body: { message: 'Insufficient FLS on FinOps_Audit_Log__c' } });
        await flushPromises();

        const errorBanner = element.shadowRoot.querySelector('[data-testid="error-banner"]');
        expect(errorBanner).not.toBeNull();
        expect(errorBanner.textContent).toContain('Insufficient FLS on FinOps_Audit_Log__c');
    });
});

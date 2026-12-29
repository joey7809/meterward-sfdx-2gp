import { createElement } from 'lwc';
import FinOpsCommandCenter from 'c/finOpsCommandCenter';
import getCommandCenterSummary from '@salesforce/apex/FinOpsCommandController.getCommandCenterSummary';
import getAgentCircuitCards from '@salesforce/apex/FinOpsCommandController.getAgentCircuitCards';
import runStoragePurgeNow from '@salesforce/apex/FinOpsCommandController.runStoragePurgeNow';
import runWatchdogScanNow from '@salesforce/apex/FinOpsCommandController.runWatchdogScanNow';
import scheduleWatchdogNow from '@salesforce/apex/FinOpsCommandController.scheduleWatchdogNow';
import { refreshApex } from '@salesforce/apex';

const SHOW_TOAST_EVENT = 'lightning__showtoast';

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

jest.mock(
    '@salesforce/apex/FinOpsCommandController.runStoragePurgeNow',
    () => ({ default: jest.fn() }),
    { virtual: true }
);

jest.mock(
    '@salesforce/apex/FinOpsCommandController.runWatchdogScanNow',
    () => ({ default: jest.fn() }),
    { virtual: true }
);

jest.mock(
    '@salesforce/apex/FinOpsCommandController.scheduleWatchdogNow',
    () => ({ default: jest.fn() }),
    { virtual: true }
);

const MOCK_SUMMARY = {
    timeframe: '24H',
    burnRateCreditsPerHour: 1850,
    burnRateUsdPerHour: 9.25,
    dailyCreditsConsumed: 36400,
    windowCreditsConsumed: 36400,
    sandboxCreditsConsumed: 3200,
    sandboxOrgDetected: false,
    dailyCreditCap: 50000,
    dailyUtilizationPct: 72.8,
    projectedMonthlyUsd: 6660.0,
    activePoliciesCount: 4,
    observeOnlyPoliciesCount: 2,
    enforcedHardStopCount: 1,
    allowlistedPoliciesCount: 1,
    trippedCircuitsCount: 1,
    openDiscrepanciesCount: 2,
    disputedAmountUsd: 1420.5,
    layer1Status: 'ENFORCED (1 Hard-Stop)',
    layer2Status: 'STANDBY (Async BotVersion Queue)',
    layer3Status: 'ONLINE (DLO + Digital Wallet)',
    isPartialWindow: false,
    windowCoverageNote: 'Full 24H window starting 2026-12-28 UTC.',
    wallet: {
        available: true,
        cardType: 'FLEX_CREDITS',
        status: 'VERIFIED',
        entitledCredits: 1000000,
        consumedCredits: 420000,
        remainingCredits: 580000
    },
    storageHealth: {
        auditLogCount: 120,
        chargebackRowCount: 12,
        discrepancyCount: 2,
        totalRecordsCount: 134,
        estimatedStorageKb: 268,
        retentionDays: 35,
        healthStatus: 'OPTIMAL'
    },
    readinessItems: [
        {
            id: 'zero-egress-security',
            title: '1. Zero-Egress Core & AppExchange Review',
            status: 'UNVERIFIED',
            detail: 'External AppExchange Security Review pending.'
        },
        {
            id: 'budget-policies',
            title: '2. Budget Policies & Enforcement Posture',
            status: 'READY',
            detail: '4 active policies: 1 Enforced Hard-Stop, 2 Observe-Only, 1 Allowlisted.'
        },
        {
            id: 'cache-health',
            title: '3. Platform Cache & Guardrail Counter Health',
            status: 'READY',
            detail: 'Platform Cache partition responded cleanly.'
        },
        {
            id: 'storage-retention',
            title: '4. Nightly Storage Retention (>=35d Floor)',
            status: 'READY',
            detail: 'Nightly retention scheduled.',
            nextScheduledRun: '2026-12-30T02:15:00Z'
        },
        {
            id: 'watchdog-alerts',
            title: '5. 15-Minute Watchdog & Native Alerts',
            status: 'NOT_SCHEDULED',
            detail: '0 active Watchdog CronTrigger jobs scheduled.'
        }
    ],
    activeAlerts: [
        {
            id: 'alt-1',
            severity: 'CRITICAL',
            title: 'Case_Escalation_Bot approaching hourly cap',
            detail: 'Layer 1 inline guardrail throttled 14 excess actions.',
            botApiName: 'Case_Escalation_Bot'
        },
        {
            id: 'alt-2',
            severity: 'WARNING',
            message: 'Sandbox QA pool consumption rising',
            description: '16 credits/action Sandbox traffic observed.',
            resourceApiName: 'QA_Agent'
        },
        'Raw string guardrail alert notification'
    ],
    recentAuditLogs: []
};

const MOCK_AGENTS = [
    {
        policyDeveloperName: 'Service_Agent_Production',
        botApiName: 'Agentforce_Service_Agent',
        botVersionId: '0X9000000000001AAA',
        departmentCostCenter: 'CC-2100-SERVICE',
        actionMode: 'MONITOR_ONLY',
        autoKillEnabled: false,
        isAllowlisted: false,
        isTripped: false,
        hourlyActionsUsed: 120,
        hourlyActionCap: 500,
        hourlyUtilizationPct: 24,
        dailyCreditsUsed: 4200,
        dailyCreditCap: 15000,
        dailyUtilizationPct: 28,
        inlineLatencyBadge: 'Inline Guardrail (Measure in Org)',
        deactivationLatencyBadge: 'Async BotVersion Queue (Pending Confirmation)',
        cacheSource: 'PLATFORM_CACHE',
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

    it('renders truthful KPIs, posture separation, server readiness items, wallet card, alerts, and child cards', async () => {
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        document.body.appendChild(element);

        getCommandCenterSummary.emit(MOCK_SUMMARY);
        getAgentCircuitCards.emit(MOCK_AGENTS);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="kpi-burn-usd"]').textContent).toContain('USD 9.25 / hr');
        expect(element.shadowRoot.querySelector('[data-testid="kpi-daily-pct"]').textContent).toContain('72.8%');
        expect(element.shadowRoot.querySelector('[data-testid="kpi-projected-usd"]').textContent).toContain('USD 6,660.00');
        // MW-23: Must NEVER label MONITOR_ONLY policies as Armed
        const postureText = element.shadowRoot.querySelector('[data-testid="kpi-tripped-count"]').textContent;
        expect(postureText).toContain('1 Tripped / 1 Enforced (2 Observe-Only)');
        expect(postureText).not.toContain('Armed');
        expect(element.shadowRoot.querySelector('[data-testid="wallet-summary-text"]').textContent).toContain('580,000');
        expect(element.shadowRoot.querySelector('[data-testid="sandbox-leak-banner"]')).not.toBeNull();
        expect(element.shadowRoot.querySelector('[data-testid="sandbox-leak-usd"]').textContent).toContain('USD 16.00');
        expect(element.shadowRoot.querySelector('[data-testid="storage-summary-text"]').textContent).toContain('35d floor');
        // MW-23: Honest readiness count (3/5 VERIFIED, not fake 5/5 READY)
        expect(element.shadowRoot.querySelector('[data-testid="readiness-badge"]').label).toBe('3/5 VERIFIED');

        const alertRows = element.shadowRoot.querySelectorAll('[data-testid="alert-row"]');
        expect(alertRows.length).toBe(3);
        expect(element.shadowRoot.querySelectorAll('c-agent-circuit-breaker-card').length).toBe(1);
    });

    it('renders partial QTD window banner, warning/danger tones, unverified wallet, and dynamic SDK warning when no policy matches', async () => {
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        element.defaultTimeframe = 'QTD';
        document.body.appendChild(element);

        getCommandCenterSummary.emit({
            ...MOCK_SUMMARY,
            burnRateUsdPerHour: Number.NaN,
            dailyUtilizationPct: 95.5,
            sandboxOrgDetected: true,
            isPartialWindow: true,
            windowCoverageNote: 'Partial window: QTD starts 2026-10-01 UTC, but INFO retention covers 35 days.',
            layer1Status: 'TRIPPED (Inline Guard Active)',
            layer2Status: 'OBSERVE_ONLY (Auto-Kill Inactive)',
            layer3Status: '',
            wallet: { available: false, entitledCredits: 0, remainingCredits: 0 },
            readinessItems: [],
            activeAlerts: [{ severity: '', layer: 'L1' }],
            storageHealth: { totalRecordsCount: 10, estimatedStorageKb: 20 }
        });
        getAgentCircuitCards.emit([]);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="partial-window-banner"]').textContent).toContain('2026-10-01 UTC');
        expect(element.shadowRoot.querySelector('[data-testid="kpi-daily-pct"]').className).toContain('fgd-tone-danger');
        expect(element.shadowRoot.querySelector('[data-testid="sandbox-leak-banner"]').textContent).toContain('DomainParser');
        expect(element.shadowRoot.querySelector('[data-testid="layer-1-card"]').className).toContain('fgd-layer-card-danger');
        expect(element.shadowRoot.querySelector('[data-testid="layer-2-card"]').className).toContain('fgd-layer-card-warning');
        expect(element.shadowRoot.querySelector('[data-testid="wallet-summary-text"]').textContent).toContain('Unverified');
        expect(element.shadowRoot.querySelector('[data-testid="forecast-runway-days"]').textContent).toContain('Unverified');

        // MW-23: Setup guide defaults to Agentforce_Service_Agent (NEVER Service_Agent_Production) and warns when no active policy matches
        element.shadowRoot.querySelector('[data-testid="setup-guide-btn"]').click();
        await flushPromises();
        const snippet = element.shadowRoot.querySelector('[data-testid="sdk-code-snippet"]').textContent;
        expect(snippet).toContain("req.botApiName = 'Agentforce_Service_Agent';");
        expect(snippet).not.toContain('Service_Agent_Production');
        expect(element.shadowRoot.querySelector('[data-testid="sdk-policy-warning"]').textContent).toContain(
            'No active FinOps_Budget_Policy__mdt matches'
        );

        // Warning utilization tone + partial window default note fallback
        getCommandCenterSummary.emit({
            ...MOCK_SUMMARY,
            dailyUtilizationPct: 80,
            isPartialWindow: true,
            windowCoverageNote: ''
        });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="kpi-daily-pct"]').className).toContain('fgd-tone-warning');
        expect(element.shadowRoot.querySelector('[data-testid="partial-window-banner"]').textContent).toContain('Partial window');
    });

    it('updates timeframe, refreshes telemetry, enforces 35d purge floor, copies dynamic SDK snippet and brief', async () => {
        runStoragePurgeNow.mockResolvedValue('707000000000099AAA');
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        document.body.appendChild(element);

        getCommandCenterSummary.emit(MOCK_SUMMARY);
        getAgentCircuitCards.emit(MOCK_AGENTS);
        await flushPromises();

        const combo = element.shadowRoot.querySelector('[data-testid="timeframe-select"]');
        combo.dispatchEvent(new CustomEvent('change', { detail: { value: '7D' } }));
        await flushPromises();
        expect(getCommandCenterSummary.getLastConfig()).toEqual({ timeframe: '7D' });

        element.shadowRoot.querySelector('[data-testid="refresh-button"]').click();
        await flushPromises();
        expect(refreshApex).toHaveBeenCalledTimes(2);

        element.shadowRoot.querySelector('c-agent-circuit-breaker-card').dispatchEvent(new CustomEvent('circuitaction'));
        await flushPromises();
        expect(refreshApex).toHaveBeenCalledTimes(4);

        element.shadowRoot.querySelector('[data-testid="storage-purge-btn"]').click();
        await flushPromises();
        expect(runStoragePurgeNow).toHaveBeenCalledWith({ retentionDays: 35 });

        element.shadowRoot.querySelector('[data-testid="toggle-checklist-btn"]').click();
        await flushPromises();
        const items = element.shadowRoot.querySelectorAll('[data-testid="readiness-item"]');
        expect(items.length).toBe(5);
        expect(items[0].querySelector('lightning-badge').label).toBe('UNVERIFIED');
        expect(items[3].textContent).toContain('Next scheduled run');
        expect(items[4].querySelector('lightning-badge').label).toBe('NOT_SCHEDULED');

        const briefSpy = jest.fn();
        element.addEventListener('briefcopied', briefSpy);
        const origClipboard = navigator.clipboard;
        const writeMock = jest.fn(() => Promise.resolve());
        Object.defineProperty(navigator, 'clipboard', {
            value: { writeText: writeMock },
            configurable: true
        });
        try {
            element.shadowRoot.querySelector('[data-testid="copy-brief-btn"]').click();
            await flushPromises();
            expect(briefSpy).toHaveBeenCalledTimes(1);
            expect(briefSpy.mock.calls[0][0].detail.markdown).toContain('MeterWard FinOps Executive Brief');

            const growthCombo = element.shadowRoot.querySelector('[data-testid="growth-scenario-select"]');
            growthCombo.dispatchEvent(new CustomEvent('change', { detail: { value: '3.0' } }));
            await flushPromises();
            expect(element.shadowRoot.querySelector('[data-testid="forecast-monthly-usd"]').textContent).toContain('USD 19,980.00');
            expect(element.shadowRoot.querySelector('[data-testid="forecast-protected-usd"]').textContent).toContain('USD 12,480.00');

            // Setup Guide modal with matched active policy
            element.shadowRoot.querySelector('[data-testid="setup-guide-btn"]').click();
            await flushPromises();
            const guideModal = element.shadowRoot.querySelector('[data-testid="setup-guide-modal"]');
            expect(guideModal).not.toBeNull();
            expect(element.shadowRoot.querySelector('[data-testid="sdk-policy-match"]').textContent).toContain('Agentforce_Service_Agent');
            element.shadowRoot.querySelector('[data-testid="copy-sdk-btn"]').click();
            await flushPromises();
            expect(writeMock).toHaveBeenCalledWith(expect.stringContaining("req.botApiName = 'Agentforce_Service_Agent';"));
            guideModal.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }));
            await flushPromises();
            expect(element.shadowRoot.querySelector('[data-testid="setup-guide-modal"]')).toBeNull();
        } finally {
            Object.defineProperty(navigator, 'clipboard', { value: origClipboard, configurable: true });
        }
    });

    it('handles storage purge error, refresh error, and wire errors cleanly', async () => {
        runStoragePurgeNow.mockRejectedValue({ body: [{ message: 'Delete denied' }] });
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        element.defaultTimeframe = '';
        document.body.appendChild(element);

        getAgentCircuitCards.error({ message: 'Agent wire error' });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="error-banner"]').textContent).toContain('Agent wire error');

        getAgentCircuitCards.error({ message: 'Secondary error ignored' });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="error-banner"]').textContent).toContain('Agent wire error');

        getCommandCenterSummary.error({});
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="error-banner"]').textContent).toContain('FinOps_Guard_Auditor');

        getCommandCenterSummary.emit({
            ...MOCK_SUMMARY,
            activeAlerts: null,
            storageHealth: { estimatedStorageKb: 100, totalRecordsCount: 50, retentionDays: 20 }
        });
        getAgentCircuitCards.emit(MOCK_AGENTS);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="no-alerts-state"]')).not.toBeNull();
        element.shadowRoot.querySelector('[data-testid="storage-purge-btn"]').click();
        await flushPromises();
        // Even if server reported 20d, LWC enforces >= 35d floor
        expect(runStoragePurgeNow).toHaveBeenCalledWith({ retentionDays: 35 });
        expect(element.shadowRoot.querySelector('[data-testid="error-banner"]').textContent).toContain('Delete denied');

        refreshApex.mockRejectedValueOnce(new Error('Network refresh timeout'));
        element.shadowRoot.querySelector('[data-testid="refresh-button"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="error-banner"]').textContent).toContain('Network refresh timeout');
    });

    it('covers wallet exhausted, zero-burn runways, fallback readiness, sparse DTOs, and disabled purge', async () => {
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        document.body.appendChild(element);

        // Wallet exhausted + countCapped + canRunStoragePurge=false + 0 policies + fallback readiness
        getCommandCenterSummary.emit({
            wallet: { available: true, entitledCredits: 100000, remainingCredits: 0 },
            dailyCreditsConsumed: 5000,
            activePoliciesCount: 0,
            layer1Status: 'ERROR',
            layer2Status: 'DEGRADED',
            layer3Status: 'AUDIT_FALLBACK',
            storageHealth: {
                estimatedStorageKb: 4200,
                totalRecordsCount: 50000,
                countCapped: true,
                healthStatus: 'PRUNE_RECOMMENDED',
                canRunStoragePurge: false
            },
            activeAlerts: [{ title: 'Generic alert without resource fields' }]
        });
        getAgentCircuitCards.emit({});
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="forecast-runway-days"]').textContent).toContain(
            'Wallet Exhausted'
        );
        expect(element.shadowRoot.querySelector('[data-testid="storage-purge-btn"]')).toBeNull();
        expect(element.shadowRoot.querySelector('[data-testid="run-watchdog-scan-btn"]')).toBeNull();
        expect(element.shadowRoot.querySelector('[data-testid="schedule-watchdog-btn"]')).toBeNull();
        expect(element.shadowRoot.querySelector('[data-testid="storage-summary-text"]').textContent).toContain('50,000+');
        expect(element.shadowRoot.querySelector('[data-testid="readiness-badge"]').label).toBe('0/5 VERIFIED');

        element.shadowRoot.querySelector('[data-testid="toggle-checklist-btn"]').click();
        await flushPromises();
        const fallbackItems = element.shadowRoot.querySelectorAll('[data-testid="readiness-item"]');
        expect(fallbackItems.length).toBe(5);
        expect(fallbackItems[0].querySelector('lightning-badge').label).toBe('UNVERIFIED');
        expect(fallbackItems[4].querySelector('lightning-badge').label).toBe('NOT_SCHEDULED');

        // Zero daily burn runway + legacy flat wallet fallback + sparse summary + sparse readiness item
        getCommandCenterSummary.emit({
            walletEntitledCredits: 250000,
            walletRemainingCredits: 250000,
            dailyCreditsConsumed: 0,
            projectedMonthlyUsd: 0,
            activePoliciesCount: 2,
            observeOnlyPoliciesCount: 1,
            allowlistedPoliciesCount: 0,
            readinessItems: [{}]
        });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="forecast-runway-days"]').textContent).toContain(
            '365+ days'
        );
        expect(element.shadowRoot.querySelector('[data-testid="storage-health-section"]')).toBeNull();

        const growthCombo = element.shadowRoot.querySelector('[data-testid="growth-scenario-select"]');
        growthCombo.dispatchEvent(new CustomEvent('change', { detail: { value: '0' } }));
        growthCombo.dispatchEvent(new CustomEvent('change', { detail: {} }));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="forecast-monthly-usd"]').textContent).toContain('USD 0.00');

        const tfCombo = element.shadowRoot.querySelector('[data-testid="timeframe-select"]');
        tfCombo.dispatchEvent(new CustomEvent('change', { detail: { value: '24H' } }));
        tfCombo.dispatchEvent(new CustomEvent('change', { detail: { value: '' } }));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="loading-spinner"]')).toBeNull();
    });

    it('covers Close Guide button, non-Escape modal keys, clipboard failure catches, and null purge error', async () => {
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        document.body.appendChild(element);

        getCommandCenterSummary.emit({
            ...MOCK_SUMMARY,
            storageHealth: { estimatedStorageKb: 120, totalRecordsCount: 60, canRunStoragePurge: true }
        });
        getAgentCircuitCards.emit(MOCK_AGENTS);
        await flushPromises();

        element.shadowRoot.querySelector('[data-testid="setup-guide-btn"]').click();
        await flushPromises();
        const modal = element.shadowRoot.querySelector('[data-testid="setup-guide-modal"]');
        modal.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter' }));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="setup-guide-modal"]')).not.toBeNull();

        const origClipboard = navigator.clipboard;
        Object.defineProperty(navigator, 'clipboard', {
            value: {
                writeText: jest.fn(() => Promise.reject({ body: { message: 'Clipboard access blocked' } }))
            },
            configurable: true
        });
        try {
            element.shadowRoot.querySelector('[data-testid="copy-sdk-btn"]').click();
            await flushPromises();
            expect(element.shadowRoot.querySelector('[data-testid="error-banner"]').textContent).toContain(
                'Clipboard access blocked'
            );

            element.shadowRoot.querySelector('[data-testid="close-guide-btn"]').click();
            await flushPromises();
            expect(element.shadowRoot.querySelector('[data-testid="setup-guide-modal"]')).toBeNull();

            navigator.clipboard.writeText.mockRejectedValueOnce(new Error('Brief copy rejected'));
            element.shadowRoot.querySelector('[data-testid="copy-brief-btn"]').click();
            await flushPromises();
            expect(element.shadowRoot.querySelector('[data-testid="error-banner"]').textContent).toContain(
                'Brief copy rejected'
            );
        } finally {
            Object.defineProperty(navigator, 'clipboard', { value: origClipboard, configurable: true });
        }

        runStoragePurgeNow.mockRejectedValueOnce(null);
        element.shadowRoot.querySelector('[data-testid="storage-purge-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="error-banner"]').textContent).toContain(
            'Unknown error loading FinOps Command Center telemetry.'
        );
    });

    it('runs Watchdog scan/schedule with loading states, error handling, and auditor hiding', async () => {
        let resolveScan;
        let resolveSchedule;
        runWatchdogScanNow.mockImplementationOnce(() => new Promise((resolve) => { resolveScan = resolve; }));
        scheduleWatchdogNow.mockImplementationOnce(() => new Promise((resolve) => { resolveSchedule = resolve; }));

        const toasts = [];
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        element.addEventListener(SHOW_TOAST_EVENT, (evt) => toasts.push(evt.detail));
        document.body.appendChild(element);

        getCommandCenterSummary.emit(MOCK_SUMMARY);
        getAgentCircuitCards.emit(MOCK_AGENTS);
        await flushPromises();

        const scanBtn = element.shadowRoot.querySelector('[data-testid="run-watchdog-scan-btn"]');
        const scheduleBtn = element.shadowRoot.querySelector('[data-testid="schedule-watchdog-btn"]');

        scanBtn.click();
        await flushPromises();
        expect(scanBtn.disabled).toBe(true);
        expect(scanBtn.label).toBe('Scanning Watchdog...');

        resolveScan(3);
        await flushPromises();
        await flushPromises();
        expect(toasts[0].message).toContain('3 burn-rate anomaly signal(s)');

        runWatchdogScanNow.mockResolvedValueOnce(0);
        scanBtn.click();
        await flushPromises();
        await flushPromises();
        expect(toasts[1].message).toContain('0 burn-rate anomalies detected');

        scheduleBtn.click();
        await flushPromises();
        expect(scheduleBtn.label).toBe('Scheduling 15m Watchdog...');

        resolveSchedule(4);
        await flushPromises();
        await flushPromises();
        expect(toasts[2].message).toContain('4 quarterly Watchdog polling job(s)');

        runWatchdogScanNow.mockRejectedValueOnce({ body: { message: 'Watchdog scan denied' } });
        scanBtn.click();
        await flushPromises();
        expect(toasts[3].variant).toBe('error');

        scheduleWatchdogNow.mockRejectedValueOnce({ body: { message: 'Watchdog schedule denied' } });
        scheduleBtn.click();
        await flushPromises();
        expect(toasts[4].variant).toBe('error');

        scheduleWatchdogNow.mockResolvedValueOnce(null);
        scheduleBtn.click();
        await flushPromises();
        await flushPromises();
        expect(toasts[5].message).toContain('0 quarterly Watchdog polling job(s)');

        getAgentCircuitCards.emit([{ ...MOCK_AGENTS[0], canManageKillSwitch: false }]);
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="run-watchdog-scan-btn"]')).toBeNull();
    });
});

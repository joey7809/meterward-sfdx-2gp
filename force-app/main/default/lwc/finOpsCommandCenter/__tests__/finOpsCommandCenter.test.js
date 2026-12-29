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
    allowlistedPoliciesCount: 1,
    trippedCircuitsCount: 1,
    openDiscrepanciesCount: 2,
    disputedAmountUsd: 1420.5,
    layer1Status: 'ACTIVE',
    layer2Status: 'ARMED',
    layer3Status: 'ACTIVE',
    walletEntitledCredits: 1000000,
    walletConsumedCredits: 420000,
    walletRemainingCredits: 580000,
    storageHealth: {
        auditLogCount: 120,
        chargebackRowCount: 12,
        discrepancyCount: 2,
        totalRecordsCount: 134,
        estimatedStorageKb: 268,
        retentionDays: 30,
        healthStatus: 'OPTIMAL'
    },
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
        policyDeveloperName: 'Support_Triage_Policy',
        botApiName: 'Support_Triage_Agent',
        botVersionId: '0X9000000000001AAA',
        departmentCostCenter: 'Customer Support',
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

    it('renders executive KPIs, sandbox leak banner, storage health, 3 layers, alerts, and child agent cards', async () => {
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
        expect(element.shadowRoot.querySelector('[data-testid="sandbox-leak-banner"]')).not.toBeNull();
        expect(element.shadowRoot.querySelector('[data-testid="sandbox-leak-usd"]').textContent).toContain('USD 16.00');
        expect(element.shadowRoot.querySelector('[data-testid="storage-health-section"]')).not.toBeNull();
        expect(element.shadowRoot.querySelector('[data-testid="storage-summary-text"]').textContent).toContain('268 KB');

        const alertRows = element.shadowRoot.querySelectorAll('[data-testid="alert-row"]');
        expect(alertRows.length).toBe(3);
        expect(element.shadowRoot.querySelectorAll('c-agent-circuit-breaker-card').length).toBe(1);
    });

    it('covers warning/danger utilization tones, sandbox org auto-detection, and degraded/tripped layers', async () => {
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
            layer1Status: 'TRIPPED',
            layer2Status: 'DEGRADED',
            layer3Status: '',
            activeAlerts: [{ severity: '', layer: 'L1' }],
            storageHealth: { totalRecordsCount: 10, estimatedStorageKb: 20 }
        });
        getAgentCircuitCards.emit([]);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="kpi-daily-pct"]').className).toContain('fgd-tone-danger');
        expect(element.shadowRoot.querySelector('[data-testid="sandbox-leak-banner"]').textContent).toContain('DomainParser');
        expect(element.shadowRoot.querySelector('[data-testid="layer-1-card"]').className).toContain('fgd-layer-card-danger');
        expect(element.shadowRoot.querySelector('[data-testid="layer-2-card"]').className).toContain('fgd-layer-card-warning');

        getCommandCenterSummary.emit({ ...MOCK_SUMMARY, dailyUtilizationPct: 80 });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="kpi-daily-pct"]').className).toContain('fgd-tone-warning');
    });

    it('updates wired timeframe parameter, refreshes telemetry, and executes storage purge', async () => {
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
        expect(runStoragePurgeNow).toHaveBeenCalledWith({ retentionDays: 30 });

        // Ease-of-Use Readiness Checklist toggle & 1-click Executive Brief copy
        expect(element.shadowRoot.querySelector('[data-testid="readiness-badge"]').label).toBe('5/5 READY');
        element.shadowRoot.querySelector('[data-testid="toggle-checklist-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelectorAll('[data-testid="readiness-item"]').length).toBe(5);

        const briefSpy = jest.fn();
        element.addEventListener('briefcopied', briefSpy);
        const origClipboard = navigator.clipboard;
        Object.defineProperty(navigator, 'clipboard', {
            value: { writeText: jest.fn(() => Promise.resolve()) },
            configurable: true
        });
        try {
            element.shadowRoot.querySelector('[data-testid="copy-brief-btn"]').click();
            await flushPromises();
            expect(briefSpy).toHaveBeenCalledTimes(1);
            expect(briefSpy.mock.calls[0][0].detail.markdown).toContain('MeterWard FinOps Executive Brief');

            // What-If Budget Forecaster scenario update
            const growthCombo = element.shadowRoot.querySelector('[data-testid="growth-scenario-select"]');
            growthCombo.dispatchEvent(new CustomEvent('change', { detail: { value: '3.0' } }));
            await flushPromises();
            expect(element.shadowRoot.querySelector('[data-testid="forecast-monthly-usd"]').textContent).toContain('USD 19,980.00');
            expect(element.shadowRoot.querySelector('[data-testid="forecast-protected-usd"]').textContent).toContain('USD 12,480.00');

            // Built-in 4-step 3-Minute Zero-Touch Setup Guide modal & SDK snippet copy
            element.shadowRoot.querySelector('[data-testid="setup-guide-btn"]').click();
            await flushPromises();
            const guideModal = element.shadowRoot.querySelector('[data-testid="setup-guide-modal"]');
            expect(guideModal).not.toBeNull();
            expect(guideModal.textContent).toContain('3-Minute Zero-Touch Setup');
            expect(guideModal.textContent).toContain('MeterWard_Budget_Check_Subflow');
            expect(guideModal.textContent).toContain('FinOpsPostInstallHandler');
            expect(guideModal.textContent).toContain('MeterWard_FinOps_Alert');
            element.shadowRoot.querySelector('[data-testid="copy-sdk-btn"]').click();
            await flushPromises();
            guideModal.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }));
            await flushPromises();
            expect(element.shadowRoot.querySelector('[data-testid="setup-guide-modal"]')).toBeNull();
        } finally {
            Object.defineProperty(navigator, 'clipboard', { value: origClipboard, configurable: true });
        }
    });

    it('handles storage purge error, refresh error, and all error payload shapes cleanly', async () => {
        runStoragePurgeNow.mockRejectedValue({ body: [{ message: 'Delete denied' }] });
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        document.body.appendChild(element);

        getCommandCenterSummary.emit({ ...MOCK_SUMMARY, activeAlerts: null, storageHealth: { estimatedStorageKb: 100, totalRecordsCount: 50, retentionDays: 30 } });
        getAgentCircuitCards.emit(MOCK_AGENTS);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="no-alerts-state"]')).not.toBeNull();

        element.shadowRoot.querySelector('[data-testid="storage-purge-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="error-banner"]').textContent).toContain('Delete denied');

        refreshApex.mockRejectedValueOnce(new Error('Network refresh timeout'));
        element.shadowRoot.querySelector('[data-testid="refresh-button"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="error-banner"]').textContent).toContain('Network refresh timeout');
    });

    it('displays error banner for wire errors including fallback and agents wire error', async () => {
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        element.defaultTimeframe = '';
        document.body.appendChild(element);

        getAgentCircuitCards.error({ message: 'Agent wire error' });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="error-banner"]').textContent).toContain('Agent wire error');

        // Second agents wire error when errorMessage is already set keeps existing message
        getAgentCircuitCards.error({ message: 'Secondary error ignored' });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="error-banner"]').textContent).toContain('Agent wire error');

        getCommandCenterSummary.error({});
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="error-banner"]').textContent).toContain('FinOps_Guard_Auditor');
    });

    it('covers wallet exhausted & zero-burn runways, What-If extremes, sparse DTOs, and disabled purge permission', async () => {
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        document.body.appendChild(element);

        // 1. Wallet exhausted + countCapped + canRunStoragePurge=false + WARNING storage + 0 policies + ERROR layer + Alerts Pending
        getCommandCenterSummary.emit({
            walletRemainingCredits: 0,
            dailyCreditsConsumed: 5000,
            activePoliciesCount: 0,
            layer1Status: 'ERROR',
            layer2Status: 'DEGRADED',
            layer3Status: 'ONLINE (0-Credit DLO + Wallet | Alerts Pending)',
            storageHealth: {
                estimatedStorageKb: 4200,
                totalRecordsCount: 50000,
                countCapped: true,
                healthStatus: 'WARNING',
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
        expect(element.shadowRoot.querySelector('[data-testid="readiness-badge"]').label).toBe('1/5 READY');

        // Open checklist to render ACTION NEEDED / WARNING items for policies, layers, storage, and watchdog alerts
        element.shadowRoot.querySelector('[data-testid="toggle-checklist-btn"]').click();
        await flushPromises();
        const warningItems = element.shadowRoot.querySelectorAll('[data-testid="readiness-item"]');
        expect(warningItems.length).toBe(5);
        expect(warningItems[4].textContent).toContain('Zero-Touch 15-Min Watchdog');
        expect(warningItems[4].querySelector('lightning-badge').label).toBe('WARNING');

        // 2. Zero daily burn runway + sparse summary without storageHealth + invalid/missing growth multiplier
        getCommandCenterSummary.emit({
            walletRemainingCredits: 250000,
            dailyCreditsConsumed: 0,
            projectedMonthlyUsd: 0
        });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="forecast-runway-days"]').textContent).toContain(
            '365+ days (Low Burn)'
        );
        expect(element.shadowRoot.querySelector('[data-testid="storage-health-section"]')).toBeNull();

        const growthCombo = element.shadowRoot.querySelector('[data-testid="growth-scenario-select"]');
        growthCombo.dispatchEvent(new CustomEvent('change', { detail: { value: '0' } }));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="forecast-monthly-usd"]').textContent).toContain('USD 0.00');

        growthCombo.dispatchEvent(new CustomEvent('change', { detail: {} }));
        await flushPromises();

        // Same timeframe and empty timeframe are no-ops
        const tfCombo = element.shadowRoot.querySelector('[data-testid="timeframe-select"]');
        tfCombo.dispatchEvent(new CustomEvent('change', { detail: { value: '24H' } }));
        tfCombo.dispatchEvent(new CustomEvent('change', { detail: { value: '' } }));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="loading-spinner"]')).toBeNull();
    });

    it('covers Close Guide button, non-Escape modal keys, clipboard failure catches, and null purge errors', async () => {
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        document.body.appendChild(element);

        getCommandCenterSummary.emit({
            ...MOCK_SUMMARY,
            storageHealth: {
                estimatedStorageKb: 120,
                totalRecordsCount: 60,
                canRunStoragePurge: true
            }
        });
        getAgentCircuitCards.emit(MOCK_AGENTS);
        await flushPromises();

        // Open guide, press non-Escape key (stays open), then click Close Guide button
        element.shadowRoot.querySelector('[data-testid="setup-guide-btn"]').click();
        await flushPromises();
        const modal = element.shadowRoot.querySelector('[data-testid="setup-guide-modal"]');
        modal.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter' }));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="setup-guide-modal"]')).not.toBeNull();

        // Clipboard failure catch paths for SDK snippet & Executive Brief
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

        // Storage purge with missing retentionDays defaults to 30 and handles null rejection
        runStoragePurgeNow.mockRejectedValueOnce(null);
        element.shadowRoot.querySelector('[data-testid="storage-purge-btn"]').click();
        await flushPromises();
        expect(runStoragePurgeNow).toHaveBeenCalledWith({ retentionDays: 30 });
        expect(element.shadowRoot.querySelector('[data-testid="error-banner"]').textContent).toContain(
            'Unknown error loading FinOps Command Center telemetry.'
        );
    });

    it('runs on-demand Watchdog scan and schedules 15m Watchdog with loading states and success toasts', async () => {
        let resolveScan;
        let resolveSchedule;
        runWatchdogScanNow.mockImplementationOnce(
            () =>
                new Promise((resolve) => {
                    resolveScan = resolve;
                })
        );
        scheduleWatchdogNow.mockImplementationOnce(
            () =>
                new Promise((resolve) => {
                    resolveSchedule = resolve;
                })
        );

        const toasts = [];
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        element.addEventListener(SHOW_TOAST_EVENT, (evt) => toasts.push(evt.detail));
        document.body.appendChild(element);

        getCommandCenterSummary.emit({
            ...MOCK_SUMMARY,
            layer3Status: 'ONLINE (0-Credit DLO + Wallet | Native Alerts)'
        });
        getAgentCircuitCards.emit(MOCK_AGENTS);
        await flushPromises();

        const scanBtn = element.shadowRoot.querySelector('[data-testid="run-watchdog-scan-btn"]');
        const scheduleBtn = element.shadowRoot.querySelector('[data-testid="schedule-watchdog-btn"]');
        expect(scanBtn).not.toBeNull();
        expect(scheduleBtn).not.toBeNull();
        expect(scanBtn.disabled).toBe(false);
        expect(scheduleBtn.disabled).toBe(false);

        // Click Run Watchdog Scan -> verify loading / disabled state while in flight
        scanBtn.click();
        await flushPromises();
        expect(scanBtn.disabled).toBe(true);
        expect(scheduleBtn.disabled).toBe(true);
        expect(scanBtn.label).toBe('Scanning Watchdog...');

        resolveScan(3);
        await flushPromises();
        await flushPromises();
        expect(runWatchdogScanNow).toHaveBeenCalledTimes(1);
        expect(scanBtn.disabled).toBe(false);
        expect(scanBtn.label).toBe('Run Watchdog Scan');
        expect(toasts[0].variant).toBe('success');
        expect(toasts[0].message).toContain('3 burn-rate anomaly signal(s)');

        // Zero-anomaly scan result branch
        runWatchdogScanNow.mockResolvedValueOnce(0);
        scanBtn.click();
        await flushPromises();
        await flushPromises();
        expect(toasts[1].variant).toBe('success');
        expect(toasts[1].message).toContain('0 burn-rate anomalies detected');

        // Click Enable 15m Watchdog -> verify loading / disabled state while in flight
        scheduleBtn.click();
        await flushPromises();
        expect(scheduleBtn.disabled).toBe(true);
        expect(scanBtn.disabled).toBe(true);
        expect(scheduleBtn.label).toBe('Scheduling 15m Watchdog...');

        resolveSchedule(4);
        await flushPromises();
        await flushPromises();
        expect(scheduleWatchdogNow).toHaveBeenCalledTimes(1);
        expect(scheduleBtn.disabled).toBe(false);
        expect(scheduleBtn.label).toBe('Enable 15m Watchdog');
        expect(toasts[2].variant).toBe('success');
        expect(toasts[2].message).toContain('4 quarterly Zero-Touch Watchdog job(s) scheduled');
    });

    it('handles Watchdog scan/schedule errors and hides Watchdog controls for non-admin Auditor users', async () => {
        runWatchdogScanNow.mockRejectedValueOnce({ body: { message: 'Watchdog scan denied' } });
        scheduleWatchdogNow.mockRejectedValueOnce({ body: { message: 'Watchdog schedule denied' } });

        const toasts = [];
        const element = createElement('c-fin-ops-command-center', {
            is: FinOpsCommandCenter
        });
        element.addEventListener(SHOW_TOAST_EVENT, (evt) => toasts.push(evt.detail));
        document.body.appendChild(element);

        getCommandCenterSummary.emit(MOCK_SUMMARY);
        getAgentCircuitCards.emit(MOCK_AGENTS);
        await flushPromises();

        element.shadowRoot.querySelector('[data-testid="run-watchdog-scan-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="error-banner"]').textContent).toContain(
            'Watchdog scan denied'
        );
        expect(toasts[0].variant).toBe('error');
        expect(toasts[0].title).toBe('Watchdog Scan Failed');

        element.shadowRoot.querySelector('[data-testid="schedule-watchdog-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="error-banner"]').textContent).toContain(
            'Watchdog schedule denied'
        );
        expect(toasts[1].variant).toBe('error');
        expect(toasts[1].title).toBe('Watchdog Schedule Failed');

        // Null/empty schedule return falls back cleanly to 0 jobs
        scheduleWatchdogNow.mockResolvedValueOnce(null);
        element.shadowRoot.querySelector('[data-testid="schedule-watchdog-btn"]').click();
        await flushPromises();
        await flushPromises();
        expect(toasts[2].variant).toBe('success');
        expect(toasts[2].message).toContain('0 quarterly Zero-Touch Watchdog job(s)');

        // Non-admin user indicated via Agent Cards canManageKillSwitch=false hides Watchdog controls
        getAgentCircuitCards.emit([
            {
                ...MOCK_AGENTS[0],
                canManageKillSwitch: false
            }
        ]);
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="run-watchdog-scan-btn"]')).toBeNull();
        expect(element.shadowRoot.querySelector('[data-testid="schedule-watchdog-btn"]')).toBeNull();
    });
});

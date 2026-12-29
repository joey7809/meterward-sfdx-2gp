import { createElement } from 'lwc';
import AgentCircuitBreakerCard from 'c/agentCircuitBreakerCard';
import triggerEmergencyKillSwitch from '@salesforce/apex/FinOpsCommandController.triggerEmergencyKillSwitch';
import resetCircuitBreaker from '@salesforce/apex/FinOpsCommandController.resetCircuitBreaker';
import getAgentCircuitCards from '@salesforce/apex/FinOpsCommandController.getAgentCircuitCards';

jest.mock(
    '@salesforce/apex',
    () => ({
        refreshApex: jest.fn(() => Promise.resolve())
    }),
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
    '@salesforce/apex/FinOpsCommandController.triggerEmergencyKillSwitch',
    () => ({ default: jest.fn() }),
    { virtual: true }
);

jest.mock(
    '@salesforce/apex/FinOpsCommandController.resetCircuitBreaker',
    () => ({ default: jest.fn() }),
    { virtual: true }
);

const ARMED_AGENT = {
    policyDeveloperName: 'Sales_SDR_Policy',
    botApiName: 'Sales_SDR_Agent',
    botVersionId: '0X9000000000099AAA',
    departmentCostCenter: 'Revenue Operations',
    actionMode: 'HARD_STOP',
    autoKillEnabled: true,
    isAllowlisted: false,
    isTripped: false,
    hourlyActionsUsed: 410,
    hourlyActionCap: 500,
    hourlyUtilizationPct: 82,
    dailyCreditsUsed: 8200,
    dailyCreditCap: 10000,
    dailyUtilizationPct: 82,
    inlineLatencyBadge: '<50ms inline guardrail',
    deactivationLatencyBadge: '~1-3s bot deactivation',
    cacheSource: 'Platform Cache',
    canManageKillSwitch: true
};

async function flushPromises() {
    await Promise.resolve();
    await Promise.resolve();
}

describe('c-agent-circuit-breaker-card', () => {
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        jest.clearAllMocks();
    });

    it('renders bot quotas, safe Observe-Only default badge, and honest latency badges', async () => {
        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.agent = {
            ...ARMED_AGENT,
            actionMode: '',
            departmentCostCenter: '',
            inlineLatencyBadge: '',
            deactivationLatencyBadge: '',
            cacheSource: '',
            autoKillEnabled: false
        };
        document.body.appendChild(element);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="bot-api-name"]').textContent).toBe('Sales_SDR_Agent');
        expect(element.shadowRoot.querySelector('[data-testid="status-badge"]').label).toBe('OBSERVE-ONLY');
        expect(element.shadowRoot.querySelector('[data-testid="inline-latency-badge"]').textContent).toContain('<50ms');
        expect(element.shadowRoot.querySelector('[data-testid="deactivation-latency-badge"]').textContent).toContain('~1-3s');
    });

    it('protects Allowlisted critical workflows by displaying ALLOWLISTED badge and disabling kill button', async () => {
        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.agent = { ...ARMED_AGENT, isAllowlisted: true };
        document.body.appendChild(element);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="status-badge"]').label).toBe('ALLOWLISTED (PROTECTED)');
        expect(element.shadowRoot.querySelector('[data-testid="open-kill-btn"]').disabled).toBe(true);
    });

    it('executes 1-click kill-switch, handles Escape/Cancel modal controls, and validates empty reason', async () => {
        triggerEmergencyKillSwitch.mockResolvedValue({
            success: true,
            botApiName: 'Sales_SDR_Agent',
            botVersionId: '0X9000000000099AAA',
            status: 'TRIPPED',
            message: 'Circuit tripped in 18ms; BotVersion deactivation queued.',
            latencyMs: 18
        });

        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.agent = ARMED_AGENT;
        const actionSpy = jest.fn();
        element.addEventListener('circuitaction', actionSpy);
        document.body.appendChild(element);
        await flushPromises();

        // Open and close via Escape key
        element.shadowRoot.querySelector('[data-testid="open-kill-btn"]').click();
        await flushPromises();
        element.shadowRoot.querySelector('[data-testid="confirmation-modal"]').dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="confirmation-modal"]')).toBeNull();

        // Open, clear reason -> validation error, then cancel
        element.shadowRoot.querySelector('[data-testid="open-kill-btn"]').click();
        await flushPromises();
        element.shadowRoot.querySelector('[data-testid="reason-input"]').dispatchEvent(new CustomEvent('change', { detail: { value: '   ' } }));
        element.shadowRoot.querySelector('[data-testid="modal-confirm-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="card-error"]').textContent).toContain('audit reason');
        element.shadowRoot.querySelector('[data-testid="modal-cancel-btn"]').click();
        await flushPromises();

        // Execute valid kill-switch
        element.shadowRoot.querySelector('[data-testid="open-kill-btn"]').click();
        await flushPromises();
        element.shadowRoot.querySelector('[data-testid="reason-input"]').dispatchEvent(new CustomEvent('change', { detail: { value: 'Runaway prompt loop INC-4012' } }));
        element.shadowRoot.querySelector('[data-testid="modal-confirm-btn"]').click();
        await flushPromises();

        expect(triggerEmergencyKillSwitch).toHaveBeenCalledWith({
            botApiName: 'Sales_SDR_Agent',
            botVersionId: '0X9000000000099AAA',
            reason: 'Runaway prompt loop INC-4012'
        });
        expect(actionSpy).toHaveBeenCalledTimes(1);
    });

    it('renders tripped state, handles reset via modal, and renders error variants', async () => {
        resetCircuitBreaker.mockResolvedValue({ success: true });
        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.agent = {
            ...ARMED_AGENT,
            isTripped: true,
            trippedReason: '',
            trippedAt: '2026-12-28T14:22:00Z'
        };
        document.body.appendChild(element);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="status-badge"]').label).toBe('CIRCUIT TRIPPED');
        element.shadowRoot.querySelector('[data-testid="open-reset-btn"]').click();
        await flushPromises();
        element.shadowRoot.querySelector('[data-testid="reason-input"]').dispatchEvent(new CustomEvent('change', { detail: { value: 'Hotfix verified' } }));
        element.shadowRoot.querySelector('[data-testid="modal-confirm-btn"]').click();
        await flushPromises();
        expect(resetCircuitBreaker).toHaveBeenCalledTimes(1);

        // Plain Error rejection + fallback rejection
        resetCircuitBreaker.mockRejectedValueOnce(new Error('Reset rejected'));
        element.shadowRoot.querySelector('[data-testid="open-reset-btn"]').click();
        await flushPromises();
        element.shadowRoot.querySelector('[data-testid="reason-input"]').dispatchEvent(new CustomEvent('change', { detail: { value: 'Retry' } }));
        element.shadowRoot.querySelector('[data-testid="modal-confirm-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="card-error"]').textContent).toContain('Reset rejected');

        resetCircuitBreaker.mockRejectedValueOnce({});
        element.shadowRoot.querySelector('[data-testid="open-reset-btn"]').click();
        await flushPromises();
        element.shadowRoot.querySelector('[data-testid="reason-input"]').dispatchEvent(new CustomEvent('change', { detail: { value: 'Retry 2' } }));
        element.shadowRoot.querySelector('[data-testid="modal-confirm-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="card-error"]').textContent).toContain('Manage Bots');
    });

    it('loads standalone card via wire and handles empty/permission-disabled states', async () => {
        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.botApiName = 'Sales_SDR_Agent';
        document.body.appendChild(element);
        await flushPromises();

        getAgentCircuitCards.emit([{ ...ARMED_AGENT, canManageKillSwitch: false, hourlyActionsUsed: Number.NaN }]);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="bot-api-name"]').textContent).toBe('Sales_SDR_Agent');
        expect(element.shadowRoot.querySelector('[data-testid="open-kill-btn"]').disabled).toBe(true);

        // Read-only Auditor must also have Re-Arm button disabled on tripped circuits
        element.agent = { ...ARMED_AGENT, isTripped: true, canManageKillSwitch: false };
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="open-reset-btn"]').disabled).toBe(true);
    });

    it('covers standalone wired refreshApex, ARMED badge, body.message/null errors, and edge-case modal guards', async () => {
        const { refreshApex } = require('@salesforce/apex');
        triggerEmergencyKillSwitch.mockResolvedValueOnce({});

        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.botApiName = 'Sales_SDR_Agent';
        document.body.appendChild(element);
        await flushPromises();

        // Standalone wired load with HARD_STOP -> ARMED & PROTECTED badge and missing pcts
        getAgentCircuitCards.emit([
            {
                ...ARMED_AGENT,
                hourlyUtilizationPct: undefined,
                dailyUtilizationPct: undefined
            }
        ]);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="status-badge"]').label).toBe('ARMED & PROTECTED');

        // Execute kill-switch in standalone wired mode -> triggers refreshApex(wiredCardsResult)
        element.shadowRoot.querySelector('[data-testid="open-kill-btn"]').click();
        await flushPromises();

        // Non-Escape key keeps modal open
        element.shadowRoot
            .querySelector('[data-testid="confirmation-modal"]')
            .dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter' }));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="confirmation-modal"]')).not.toBeNull();

        element.shadowRoot.querySelector('[data-testid="modal-confirm-btn"]').click();
        await flushPromises();
        expect(refreshApex).toHaveBeenCalledTimes(1);

        // Cover error.body.message and null error in extractError, plus null reason validation
        triggerEmergencyKillSwitch.mockRejectedValueOnce({ body: { message: 'BotVersion activation forbidden' } });
        element.shadowRoot.querySelector('[data-testid="open-kill-btn"]').click();
        await flushPromises();
        element.shadowRoot
            .querySelector('[data-testid="reason-input"]')
            .dispatchEvent(new CustomEvent('change', { detail: { value: null } }));
        element.shadowRoot.querySelector('[data-testid="modal-confirm-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="card-error"]').textContent).toContain('audit reason');

        element.shadowRoot
            .querySelector('[data-testid="reason-input"]')
            .dispatchEvent(new CustomEvent('change', { detail: { value: 'Emergency stop' } }));
        element.shadowRoot.querySelector('[data-testid="modal-confirm-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="card-error"]').textContent).toContain(
            'BotVersion activation forbidden'
        );

        triggerEmergencyKillSwitch.mockRejectedValueOnce(null);
        element.shadowRoot.querySelector('[data-testid="open-kill-btn"]').click();
        await flushPromises();
        element.shadowRoot.querySelector('[data-testid="modal-confirm-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="card-error"]').textContent).toContain('Operation failed.');

        // Cover empty botApiName in modalTitle and missing effectiveAgent guard on confirm
        element.agent = { ...ARMED_AGENT, botApiName: '' };
        await flushPromises();
        element.shadowRoot.querySelector('[data-testid="open-kill-btn"]').click();
        await flushPromises();
        element.agent = null;
        getAgentCircuitCards.emit([]);
        await flushPromises();
        element.shadowRoot.querySelector('[data-testid="modal-confirm-btn"]').click();
        await flushPromises();
    });
});

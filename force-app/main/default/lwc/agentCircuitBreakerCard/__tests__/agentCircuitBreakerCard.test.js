import { createElement } from 'lwc';
import AgentCircuitBreakerCard from 'c/agentCircuitBreakerCard';
import triggerEmergencyKillSwitch from '@salesforce/apex/FinOpsCommandController.triggerEmergencyKillSwitch';
import resetCircuitBreaker from '@salesforce/apex/FinOpsCommandController.resetCircuitBreaker';
import getAgentCircuitCards from '@salesforce/apex/FinOpsCommandController.getAgentCircuitCards';

const SHOW_TOAST_EVENT = 'lightning__showtoast';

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

const ENFORCED_AGENT = {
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
    inlineLatencyBadge: 'Inline Guardrail (Measure in Org)',
    deactivationLatencyBadge: 'Async BotVersion Queue (Pending Confirmation)',
    cacheSource: 'PLATFORM_CACHE',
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

    it('renders OBSERVE-ONLY, SOFT THROTTLE, and honest non-hype execution badges', async () => {
        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.agent = {
            ...ENFORCED_AGENT,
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
        expect(element.shadowRoot.querySelector('[data-testid="inline-latency-badge"]').textContent).toContain('Inline Guardrail');
        expect(element.shadowRoot.querySelector('[data-testid="deactivation-latency-badge"]').textContent).toContain('Pending Confirmation');

        element.agent = { ...ENFORCED_AGENT, actionMode: 'SOFT_THROTTLE' };
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="status-badge"]').label).toBe('SOFT THROTTLE');
    });

    it('protects Allowlisted workflows by displaying ALLOWLISTED badge and disabling kill button', async () => {
        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.agent = { ...ENFORCED_AGENT, isAllowlisted: true };
        document.body.appendChild(element);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="status-badge"]').label).toBe('ALLOWLISTED (PROTECTED)');
        expect(element.shadowRoot.querySelector('[data-testid="open-kill-btn"]').disabled).toBe(true);
    });

    it('requests kill-switch reporting REQUESTED async status (never synchronous Executed), handles Escape/Cancel/validation', async () => {
        triggerEmergencyKillSwitch.mockResolvedValue({
            success: true,
            botApiName: 'Sales_SDR_Agent',
            botVersionId: '0X9000000000099AAA',
            status: 'REQUESTED',
            confirmationState: 'PENDING_BOTVERSION_CONFIRMATION',
            message: 'REQUESTED (Async Queued — Pending BotVersion Confirmation).',
            latencyMs: 18
        });

        const toasts = [];
        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.agent = ENFORCED_AGENT;
        const actionSpy = jest.fn();
        element.addEventListener('circuitaction', actionSpy);
        element.addEventListener(SHOW_TOAST_EVENT, (evt) => toasts.push(evt.detail));
        document.body.appendChild(element);
        await flushPromises();

        element.shadowRoot.querySelector('[data-testid="open-kill-btn"]').click();
        await flushPromises();
        element.shadowRoot.querySelector('[data-testid="confirmation-modal"]').dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="confirmation-modal"]')).toBeNull();

        element.shadowRoot.querySelector('[data-testid="open-kill-btn"]').click();
        await flushPromises();
        element.shadowRoot.querySelector('[data-testid="reason-input"]').dispatchEvent(new CustomEvent('change', { detail: { value: '   ' } }));
        element.shadowRoot.querySelector('[data-testid="modal-confirm-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="card-error"]').textContent).toContain('audit reason');
        element.shadowRoot.querySelector('[data-testid="modal-cancel-btn"]').click();
        await flushPromises();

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
        // MW-23: Toast must report REQUESTED, NEVER Kill-Switch Executed
        expect(toasts[0].title).toBe('Kill-Switch Requested (Async Queued)');
        expect(toasts[0].title).not.toContain('Executed');
        expect(toasts[0].message).toContain('REQUESTED (Async Queued');
    });

    it('renders tripped state, handles local reset via modal, and renders error variants', async () => {
        resetCircuitBreaker.mockResolvedValue({ success: true });
        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.agent = {
            ...ENFORCED_AGENT,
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

    it('loads standalone card via wire and handles read-only permission states', async () => {
        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.botApiName = 'Sales_SDR_Agent';
        document.body.appendChild(element);
        await flushPromises();

        getAgentCircuitCards.emit([{ ...ENFORCED_AGENT, canManageKillSwitch: false, hourlyActionsUsed: Number.NaN }]);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="bot-api-name"]').textContent).toBe('Sales_SDR_Agent');
        expect(element.shadowRoot.querySelector('[data-testid="open-kill-btn"]').disabled).toBe(true);

        element.agent = { ...ENFORCED_AGENT, isTripped: true, canManageKillSwitch: false };
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="open-reset-btn"]').disabled).toBe(true);
    });

    it('covers standalone wired refreshApex, ENFORCED HARD-STOP badge, body.message/null errors, and modal edge guards', async () => {
        const { refreshApex } = require('@salesforce/apex');
        triggerEmergencyKillSwitch.mockResolvedValueOnce({});

        const toasts = [];
        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.botApiName = 'Sales_SDR_Agent';
        element.addEventListener(SHOW_TOAST_EVENT, (evt) => toasts.push(evt.detail));
        document.body.appendChild(element);
        await flushPromises();

        getAgentCircuitCards.emit([
            {
                ...ENFORCED_AGENT,
                hourlyUtilizationPct: undefined,
                dailyUtilizationPct: undefined
            }
        ]);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="status-badge"]').label).toBe('ENFORCED HARD-STOP');

        element.shadowRoot.querySelector('[data-testid="open-kill-btn"]').click();
        await flushPromises();
        element.shadowRoot
            .querySelector('[data-testid="confirmation-modal"]')
            .dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter' }));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="confirmation-modal"]')).not.toBeNull();

        element.shadowRoot.querySelector('[data-testid="modal-confirm-btn"]').click();
        await flushPromises();
        expect(refreshApex).toHaveBeenCalledTimes(1);
        expect(toasts[0].message).toContain('REQUESTED (Async Queued — Pending BotVersion Confirmation)');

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

        element.agent = { ...ENFORCED_AGENT, botApiName: '' };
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

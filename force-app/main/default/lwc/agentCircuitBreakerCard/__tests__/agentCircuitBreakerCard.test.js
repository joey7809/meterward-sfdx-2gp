import { createElement } from 'lwc';
import AgentCircuitBreakerCard from 'c/agentCircuitBreakerCard';
import triggerEmergencyKillSwitch from '@salesforce/apex/FinOpsCommandController.triggerEmergencyKillSwitch';
import resetCircuitBreaker from '@salesforce/apex/FinOpsCommandController.resetCircuitBreaker';
import getAgentCircuitCards from '@salesforce/apex/FinOpsCommandController.getAgentCircuitCards';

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
    actionMode: 'HARD_BLOCK',
    autoKillEnabled: true,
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

    it('renders bot quotas and honest latency badges (<50ms inline and ~1-3s deactivation)', async () => {
        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.agent = ARMED_AGENT;
        document.body.appendChild(element);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="bot-api-name"]').textContent).toBe('Sales_SDR_Agent');
        expect(element.shadowRoot.querySelector('[data-testid="inline-latency-badge"]').textContent).toContain('<50ms');
        expect(element.shadowRoot.querySelector('[data-testid="deactivation-latency-badge"]').textContent).toContain(
            '~1-3s'
        );
        expect(element.shadowRoot.querySelector('[data-testid="hourly-quota-text"]').textContent).toContain(
            '410 / 500 actions (82%)'
        );
        expect(element.shadowRoot.querySelector('[data-testid="daily-quota-text"]').textContent).toContain(
            '8,200 / 10,000 credits (82%)'
        );
    });

    it('executes 1-click kill-switch after modal confirmation and dispatches circuitaction event', async () => {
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

        element.shadowRoot.querySelector('[data-testid="open-kill-btn"]').click();
        await flushPromises();

        const modal = element.shadowRoot.querySelector('[data-testid="confirmation-modal"]');
        expect(modal).not.toBeNull();

        const reasonInput = element.shadowRoot.querySelector('[data-testid="reason-input"]');
        reasonInput.dispatchEvent(new CustomEvent('change', { detail: { value: 'Runaway prompt loop INC-4012' } }));
        await flushPromises();

        element.shadowRoot.querySelector('[data-testid="modal-confirm-btn"]').click();
        await flushPromises();

        expect(triggerEmergencyKillSwitch).toHaveBeenCalledWith({
            botApiName: 'Sales_SDR_Agent',
            botVersionId: '0X9000000000099AAA',
            reason: 'Runaway prompt loop INC-4012'
        });
        expect(actionSpy).toHaveBeenCalledTimes(1);
        expect(actionSpy.mock.calls[0][0].detail.mode).toBe('KILL');
    });

    it('renders tripped state and executes resetCircuitBreaker via modal', async () => {
        resetCircuitBreaker.mockResolvedValue({
            success: true,
            botApiName: 'Sales_SDR_Agent',
            status: 'ARMED',
            message: 'Layer 1 re-armed.'
        });

        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.agent = {
            ...ARMED_AGENT,
            isTripped: true,
            trippedReason: 'Hourly action cap exceeded',
            trippedAt: '2026-12-28T14:22:00Z'
        };
        document.body.appendChild(element);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="tripped-notice"]').textContent).toContain(
            'Hourly action cap exceeded'
        );

        element.shadowRoot.querySelector('[data-testid="open-reset-btn"]').click();
        await flushPromises();

        const reasonInput = element.shadowRoot.querySelector('[data-testid="reason-input"]');
        reasonInput.dispatchEvent(new CustomEvent('change', { detail: { value: 'Hotfix deployed and verified' } }));
        element.shadowRoot.querySelector('[data-testid="modal-confirm-btn"]').click();
        await flushPromises();

        expect(resetCircuitBreaker).toHaveBeenCalledWith({
            botApiName: 'Sales_SDR_Agent',
            justification: 'Hotfix deployed and verified'
        });
    });

    it('disables Emergency Kill-Switch button when user lacks Manage Bots permission', async () => {
        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.agent = { ...ARMED_AGENT, canManageKillSwitch: false };
        document.body.appendChild(element);
        await flushPromises();

        const killBtn = element.shadowRoot.querySelector('[data-testid="open-kill-btn"]');
        expect(killBtn.disabled).toBe(true);
    });

    it('displays error banner when triggerEmergencyKillSwitch rejects', async () => {
        triggerEmergencyKillSwitch.mockRejectedValue({
            body: { message: 'Missing Manage Bots permission' }
        });

        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.agent = ARMED_AGENT;
        document.body.appendChild(element);
        await flushPromises();

        element.shadowRoot.querySelector('[data-testid="open-kill-btn"]').click();
        await flushPromises();
        element.shadowRoot.querySelector('[data-testid="modal-confirm-btn"]').click();
        await flushPromises();

        const errEl = element.shadowRoot.querySelector('[data-testid="card-error"]');
        expect(errEl).not.toBeNull();
        expect(errEl.textContent).toContain('Missing Manage Bots permission');
    });

    it('loads standalone card via botApiName wire when agent prop is omitted', async () => {
        const element = createElement('c-agent-circuit-breaker-card', {
            is: AgentCircuitBreakerCard
        });
        element.botApiName = 'Sales_SDR_Agent';
        document.body.appendChild(element);

        getAgentCircuitCards.emit([ARMED_AGENT]);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="bot-api-name"]').textContent).toBe('Sales_SDR_Agent');
    });
});

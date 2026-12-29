import { LightningElement, api, wire } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getAgentCircuitCards from '@salesforce/apex/FinOpsCommandController.getAgentCircuitCards';
import triggerEmergencyKillSwitch from '@salesforce/apex/FinOpsCommandController.triggerEmergencyKillSwitch';
import resetCircuitBreaker from '@salesforce/apex/FinOpsCommandController.resetCircuitBreaker';

function formatNumber(val) {
    const num = Number(val);
    return Number.isFinite(num) ? num.toLocaleString('en-US') : '0';
}

function extractError(error) {
    if (!error) {
        return 'Operation failed.';
    }
    if (error.body && typeof error.body.message === 'string') {
        return error.body.message;
    }
    if (typeof error.message === 'string') {
        return error.message;
    }
    return 'Unable to complete Circuit Breaker action. Verify Manage Bots & FinOps_Guard_Admin permissions.';
}

export default class AgentCircuitBreakerCard extends LightningElement {
    @api agent;
    @api botApiName;

    loadedAgent;
    wiredCardsResult;
    isModalOpen = false;
    modalMode = 'KILL'; // 'KILL' | 'RESET'
    actionReason = '';
    isSubmitting = false;
    errorMessage = '';

    @wire(getAgentCircuitCards)
    wiredCards(result) {
        this.wiredCardsResult = result;
        const { data } = result;
        if (!this.agent && this.botApiName && Array.isArray(data)) {
            this.loadedAgent = data.find((item) => item.botApiName === this.botApiName);
        }
    }

    get effectiveAgent() {
        return this.agent || this.loadedAgent;
    }

    get cardContainerClass() {
        if (this.effectiveAgent?.isTripped) {
            return 'fgd-card fgd-card-tripped slds-p-around_medium';
        }
        return 'fgd-card fgd-card-armed slds-p-around_medium';
    }

    get departmentLabel() {
        return this.effectiveAgent?.departmentCostCenter || 'Unassigned';
    }

    get actionModeLabel() {
        return this.effectiveAgent?.actionMode || 'MONITOR_ONLY';
    }

    get statusBadgeLabel() {
        if (this.effectiveAgent?.isAllowlisted) {
            return 'ALLOWLISTED (PROTECTED)';
        }
        if (this.effectiveAgent?.isTripped) {
            return 'CIRCUIT TRIPPED';
        }
        if (this.actionModeLabel === 'MONITOR_ONLY') {
            return 'OBSERVE-ONLY';
        }
        return 'ARMED & PROTECTED';
    }

    get statusBadgeClass() {
        return this.effectiveAgent?.isTripped ? 'fgd-badge-tripped' : 'fgd-badge-armed';
    }

    get inlineLatencyText() {
        return this.effectiveAgent?.inlineLatencyBadge || '<50ms inline guardrail';
    }

    get deactivationLatencyText() {
        return this.effectiveAgent?.deactivationLatencyBadge || '~1-3s bot deactivation';
    }

    get cacheSourceLabel() {
        return this.effectiveAgent?.cacheSource || 'Platform Cache';
    }

    get trippedReasonText() {
        return this.effectiveAgent?.trippedReason || 'Emergency threshold or manual stop activated.';
    }

    get clampedHourlyPct() {
        const pct = Number(this.effectiveAgent?.hourlyUtilizationPct || 0);
        return Math.min(100, Math.max(0, Math.round(pct)));
    }

    get clampedDailyPct() {
        const pct = Number(this.effectiveAgent?.dailyUtilizationPct || 0);
        return Math.min(100, Math.max(0, Math.round(pct)));
    }

    get hourlyQuotaSummary() {
        const used = formatNumber(this.effectiveAgent?.hourlyActionsUsed);
        const cap = formatNumber(this.effectiveAgent?.hourlyActionCap);
        return `${used} / ${cap} actions (${this.clampedHourlyPct}%)`;
    }

    get dailyQuotaSummary() {
        const used = formatNumber(this.effectiveAgent?.dailyCreditsUsed);
        const cap = formatNumber(this.effectiveAgent?.dailyCreditCap);
        return `${used} / ${cap} credits (${this.clampedDailyPct}%)`;
    }

    get autoKillLabel() {
        return this.effectiveAgent?.autoKillEnabled ? 'Enabled' : 'Manual Only';
    }

    get killButtonDisabled() {
        if (this.isSubmitting) return true;
        if (this.effectiveAgent?.isAllowlisted === true) return true;
        return this.effectiveAgent?.canManageKillSwitch === false;
    }

    get resetButtonDisabled() {
        if (this.isSubmitting) return true;
        return this.effectiveAgent?.canManageKillSwitch === false;
    }

    get modalTitle() {
        return this.modalMode === 'KILL'
            ? `Confirm Emergency Kill-Switch — ${this.effectiveAgent?.botApiName || ''}`
            : `Re-Arm FinOps Circuit — ${this.effectiveAgent?.botApiName || ''}`;
    }

    get modalDescription() {
        if (this.modalMode === 'KILL') {
            return (
                'This action immediately trips Layer 1 (<50ms) to halt all guarded actions at 0 extra Flex Credits ' +
                'and enqueues Layer 2 (~1-3s) to set the active BotVersion to InActive.'
            );
        }
        return (
            'Re-arming clears the Layer 1 circuit breaker flag and records an immutable FinOps audit entry. ' +
            'BotVersion reactivation remains a separate deliberate step in Agentforce Builder.'
        );
    }

    get modalReasonLabel() {
        return this.modalMode === 'KILL' ? 'Emergency Stop Reason' : 'Re-Arm Justification';
    }

    get modalConfirmLabel() {
        if (this.isSubmitting) {
            return 'Executing...';
        }
        return this.modalMode === 'KILL' ? 'Execute Emergency Kill-Switch' : 'Confirm Re-Arm';
    }

    get modalConfirmVariant() {
        return this.modalMode === 'KILL' ? 'destructive' : 'brand';
    }

    openKillModal() {
        this.modalMode = 'KILL';
        this.actionReason = 'Manual emergency kill-switch triggered via FinOps Command Center';
        this.errorMessage = '';
        this.isModalOpen = true;
    }

    openResetModal() {
        this.modalMode = 'RESET';
        this.actionReason = '';
        this.errorMessage = '';
        this.isModalOpen = true;
    }

    closeModal() {
        if (!this.isSubmitting) {
            this.isModalOpen = false;
        }
    }

    handleModalKeyDown(event) {
        if (event.key === 'Escape') {
            this.closeModal();
        }
    }

    handleReasonChange(event) {
        this.actionReason = event.detail.value;
    }

    async handleConfirmAction() {
        const trimmedReason = (this.actionReason || '').trim();
        if (!trimmedReason) {
            this.errorMessage = 'Please provide an audit reason before confirming.';
            return;
        }

        const current = this.effectiveAgent;
        if (!current) {
            return;
        }

        this.isSubmitting = true;
        this.errorMessage = '';
        try {
            let result;
            if (this.modalMode === 'KILL') {
                result = await triggerEmergencyKillSwitch({
                    botApiName: current.botApiName,
                    botVersionId: current.botVersionId,
                    reason: trimmedReason
                });
            } else {
                result = await resetCircuitBreaker({
                    botApiName: current.botApiName,
                    justification: trimmedReason
                });
            }

            this.isModalOpen = false;
            if (!this.agent && this.wiredCardsResult) {
                await refreshApex(this.wiredCardsResult);
            }
            this.dispatchEvent(
                new ShowToastEvent({
                    title: this.modalMode === 'KILL' ? 'Kill-Switch Executed' : 'Circuit Breaker Re-Armed',
                    message:
                        result?.message ||
                        `${current.botApiName} updated (${result?.latencyMs ?? '<50'}ms).`,
                    variant: this.modalMode === 'KILL' ? 'warning' : 'success'
                })
            );
            this.dispatchEvent(
                new CustomEvent('circuitaction', {
                    detail: {
                        mode: this.modalMode,
                        botApiName: current.botApiName,
                        result
                    }
                })
            );
        } catch (err) {
            this.errorMessage = extractError(err);
            this.isModalOpen = false;
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Circuit Action Failed',
                    message: this.errorMessage,
                    variant: 'error'
                })
            );
        } finally {
            this.isSubmitting = false;
        }
    }
}

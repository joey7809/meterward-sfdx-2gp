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
        return this.effectiveAgent?.departmentCostCenter || 'UNATTRIBUTED';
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
        if (this.actionModeLabel === 'SOFT_THROTTLE') {
            return 'SOFT THROTTLE';
        }
        return 'ENFORCED HARD-STOP';
    }

    get statusBadgeClass() {
        return this.effectiveAgent?.isTripped ? 'fgd-badge-tripped' : 'fgd-badge-armed';
    }

    get inlineLatencyText() {
        return this.effectiveAgent?.inlineLatencyBadge || 'Inline Guardrail (Measure in Org)';
    }

    get deactivationLatencyText() {
        return this.effectiveAgent?.deactivationLatencyBadge || 'Async BotVersion Queue (Pending Confirmation)';
    }

    get cacheSourceLabel() {
        return this.effectiveAgent?.cacheSource || 'Platform Cache';
    }

    get trippedReasonText() {
        return this.effectiveAgent?.trippedReason || 'Emergency threshold or manual stop requested.';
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
            ? `Confirm Emergency Kill-Switch Request — ${this.effectiveAgent?.botApiName || ''}`
            : `Reset Local FinOps Circuit — ${this.effectiveAgent?.botApiName || ''}`;
    }

    get modalDescription() {
        if (this.modalMode === 'KILL') {
            return (
                'This action flags Layer 1 inline blocking and enqueues Layer 2 async deactivation via ' +
                'AgentKillSwitchQueueable. Status will report REQUESTED until BotVersion.Status is confirmed in audit logs.'
            );
        }
        return (
            'Resetting clears the local Layer 1 circuit breaker flag and records a FinOps audit entry. ' +
            'BotVersion reactivation remains a separate deliberate step in Agentforce Builder.'
        );
    }

    get modalReasonLabel() {
        return this.modalMode === 'KILL' ? 'Emergency Stop Reason' : 'Re-Arm Justification';
    }

    get modalConfirmLabel() {
        if (this.isSubmitting) {
            return 'Submitting...';
        }
        return this.modalMode === 'KILL' ? 'Request Emergency Kill-Switch' : 'Confirm Local Re-Arm';
    }

    get modalConfirmVariant() {
        return this.modalMode === 'KILL' ? 'destructive' : 'brand';
    }

    openKillModal() {
        this.modalMode = 'KILL';
        this.actionReason = 'Manual emergency kill-switch requested via FinOps Command Center';
        this.errorMessage = '';
        this.isModalOpen = true;
        this.focusModalInput();
    }

    openResetModal() {
        this.modalMode = 'RESET';
        this.actionReason = '';
        this.errorMessage = '';
        this.isModalOpen = true;
        this.focusModalInput();
    }

    focusModalInput() {
        Promise.resolve().then(() => {
            const input = this.template.querySelector('[data-testid="reason-input"]');
            if (input && typeof input.focus === 'function') {
                input.focus();
            }
        });
    }

    closeModal() {
        if (!this.isSubmitting) {
            const targetSelector =
                this.modalMode === 'KILL' ? '[data-testid="open-kill-btn"]' : '[data-testid="open-reset-btn"]';
            this.isModalOpen = false;
            Promise.resolve().then(() => {
                const btn = this.template.querySelector(targetSelector);
                if (btn && typeof btn.focus === 'function') {
                    btn.focus();
                }
            });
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
            const defaultMessage =
                this.modalMode === 'KILL'
                    ? 'REQUESTED (Async Queued — Pending BotVersion Confirmation).'
                    : `${current.botApiName} local Layer 1 circuit reset.`;
            this.dispatchEvent(
                new ShowToastEvent({
                    title:
                        this.modalMode === 'KILL'
                            ? 'Kill-Switch Requested (Async Queued)'
                            : 'Local Circuit Breaker Reset',
                    message: result?.message || defaultMessage,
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

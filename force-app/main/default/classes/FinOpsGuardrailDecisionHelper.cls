/**
 * @description Internal policy decision engine for FinOpsGuardrailEvaluator.
 *              Resolves no-policy, already-tripped, allowlist bypass, monitor-only, soft-throttle,
 *              and hard-stop circuit trip decisions cleanly within PMD complexity thresholds.
 */
public with sharing class FinOpsGuardrailDecisionHelper {

    /**
     * @description Routes an initialized SingleEvalContext to the matching policy decision path.
     * @param evalCtx Per-request evaluation state built by FinOpsGuardrailEvaluator.
     */
    public static void applyPolicyDecision(FinOpsGuardrailEvaluator.SingleEvalContext evalCtx) {
        Boolean noActivePolicy = (evalCtx.policy == null || evalCtx.policy.Is_Active__c == false);
        Boolean alreadyTripped = (evalCtx.state.isTripped == true || evalCtx.globalFallbackTripped);

        if (noActivePolicy) {
            applyNoPolicyDecision(evalCtx);
        } else if (alreadyTripped) {
            applyTrippedDecision(evalCtx);
        } else {
            applyActivePolicyDecision(evalCtx);
        }
    }

    private static void applyNoPolicyDecision(FinOpsGuardrailEvaluator.SingleEvalContext evalCtx) {
        FinOpsGuardrailService.GuardrailDecision decision = evalCtx.decision;
        if (evalCtx.globalFallbackTripped) {
            decision.allowed = false;
            decision.decision = 'BLOCKED';
            decision.circuitTripped = true;
            decision.reason = String.isNotBlank(evalCtx.ctx.orgFallbackState.Tripped_Reason__c)
                ? evalCtx.ctx.orgFallbackState.Tripped_Reason__c
                : 'Global org FinOps circuit breaker is tripped.';
            decision.fallbackMessage = 'Automated assistance is paused by FinOps budget protection.';
            return;
        }
        recordExecutedUsage(evalCtx);
        decision.allowed = true;
        decision.decision = 'ALLOWED';
        decision.reason = 'No active FinOps_Budget_Policy__mdt found for ' + evalCtx.botName + '; telemetry logged.';
    }

    private static void applyTrippedDecision(FinOpsGuardrailEvaluator.SingleEvalContext evalCtx) {
        FinOpsGuardrailService.GuardrailDecision decision = evalCtx.decision;
        decision.circuitTripped = true;
        if (evalCtx.settings.isAllowlisted) {
            recordExecutedUsage(evalCtx);
            decision.allowed = true;
            decision.decision = 'ALLOWLIST_BYPASS';
            decision.reason = 'Allowlisted critical workflow bypassed tripped circuit for ' + evalCtx.botName + '.';
        } else {
            Boolean monitorOnly = (evalCtx.settings.actionMode == 'MONITOR_ONLY');
            decision.allowed = monitorOnly;
            if (monitorOnly) {
                recordExecutedUsage(evalCtx);
            }
            decision.decision = monitorOnly ? 'MONITOR_WARNING' : 'BLOCKED';
            decision.reason = String.isNotBlank(evalCtx.state.trippedReason)
                ? evalCtx.state.trippedReason
                : 'Circuit breaker is currently tripped for ' + evalCtx.botName + '.';
            decision.fallbackMessage =
                'This AI assistant has reached its configured safety threshold. Routing to standard support.';
        }
        decision.remainingDailyCredits = Math.max(0, evalCtx.settings.dailyCap - evalCtx.state.dailyCredits);
        decision.remainingHourlyActions = Math.max(0, evalCtx.settings.hourlyCap - evalCtx.state.hourlyActions);
    }

    private static void applyActivePolicyDecision(FinOpsGuardrailEvaluator.SingleEvalContext evalCtx) {
        Decimal projectedCredits = evalCtx.state.dailyCredits + evalCtx.estimate.credits;
        Integer projectedActions = evalCtx.state.hourlyActions + evalCtx.unitActions;
        Boolean dailyBreached = (evalCtx.settings.dailyCap > 0 && projectedCredits > evalCtx.settings.dailyCap);
        Boolean hourlyBreached = (evalCtx.settings.hourlyCap > 0 && projectedActions > evalCtx.settings.hourlyCap);
        Boolean isBreached = (dailyBreached || hourlyBreached);

        if (isBreached) {
            String breachReason = dailyBreached
                ? ('Daily Flex Credit cap exceeded (' + projectedCredits.setScale(2)
                    + ' / ' + evalCtx.settings.dailyCap.setScale(0) + ' credits).')
                : ('Hourly Action cap exceeded (' + projectedActions
                    + ' / ' + evalCtx.settings.hourlyCap.setScale(0) + ' actions).');
            handlePolicyBreach(evalCtx, breachReason);
        } else {
            recordExecutedUsage(evalCtx);
            evalCtx.decision.allowed = true;
            evalCtx.decision.decision = 'ALLOWED';
            evalCtx.decision.reason = 'Within FinOps budget caps.';
        }

        evalCtx.decision.remainingDailyCredits = Math.max(0, evalCtx.settings.dailyCap - evalCtx.state.dailyCredits);
        evalCtx.decision.remainingHourlyActions = Math.max(0, evalCtx.settings.hourlyCap - evalCtx.state.hourlyActions);
    }

    private static void handlePolicyBreach(
        FinOpsGuardrailEvaluator.SingleEvalContext evalCtx,
        String breachReason
    ) {
        FinOpsGuardrailService.GuardrailDecision decision = evalCtx.decision;
        if (evalCtx.settings.isAllowlisted) {
            recordExecutedUsage(evalCtx);
            decision.allowed = true;
            decision.decision = 'ALLOWLIST_BYPASS';
            decision.reason = 'Allowlisted critical workflow permitted despite breach: ' + breachReason;
        } else if (evalCtx.settings.actionMode == 'MONITOR_ONLY') {
            recordExecutedUsage(evalCtx);
            decision.allowed = true;
            decision.decision = 'MONITOR_WARNING';
            decision.reason = 'MONITOR_ONLY alert: ' + breachReason;
        } else if (evalCtx.settings.actionMode == 'SOFT_THROTTLE') {
            decision.allowed = false;
            decision.decision = 'THROTTLED';
            decision.reason = 'SOFT_THROTTLE engaged: ' + breachReason;
            decision.fallbackMessage = 'High demand detected. Please retry your request shortly.';
        } else {
            engageHardStop(evalCtx, breachReason);
        }
    }

    private static void engageHardStop(
        FinOpsGuardrailEvaluator.SingleEvalContext evalCtx,
        String breachReason
    ) {
        FinOpsGuardrailEvaluator.BulkContext ctx = evalCtx.ctx;
        evalCtx.state.isTripped = true;
        evalCtx.state.trippedReason = breachReason;
        evalCtx.state.trippedAt = ctx.nowUtc;
        ctx.dirtyBots.add(evalCtx.botName);

        evalCtx.decision.allowed = false;
        evalCtx.decision.decision = 'BLOCKED';
        evalCtx.decision.circuitTripped = true;
        evalCtx.decision.reason = breachReason;
        evalCtx.decision.fallbackMessage = 'AI budget circuit breaker engaged to prevent runaway credit spend.';

        if (!ctx.trippedBotsInTx.contains(evalCtx.botName)) {
            ctx.trippedBotsInTx.add(evalCtx.botName);
            Boolean shouldAutoKill = (evalCtx.policy.Auto_Kill_Enabled__c == true
                || evalCtx.settings.actionMode == 'HARD_STOP_AND_KILL');
            Decimal projectedCredits = (evalCtx.state.dailyCredits + evalCtx.estimate.credits).setScale(2);
            ctx.tripsToPublish.add(new FinOps_Circuit_Trip__e(
                Bot_Api_Name__c = evalCtx.botName,
                Bot_Version_Id__c = evalCtx.request.botVersionId,
                Policy_Developer_Name__c = evalCtx.policy.DeveloperName,
                Trip_Reason__c = breachReason.left(255),
                Action_Mode__c = evalCtx.settings.actionMode,
                Auto_Kill_Requested__c = shouldAutoKill,
                Observed_Credits__c = projectedCredits,
                Credit_Cap__c = evalCtx.settings.dailyCap.setScale(2),
                Correlation_Id__c = evalCtx.correlationId,
                Triggered_By_User_Id__c = UserInfo.getUserId(),
                Tripped_At__c = ctx.nowUtc
            ));
        }
    }

    private static void recordExecutedUsage(FinOpsGuardrailEvaluator.SingleEvalContext evalCtx) {
        evalCtx.state.dailyCredits += evalCtx.estimate.credits;
        evalCtx.state.hourlyActions += evalCtx.unitActions;
        evalCtx.ctx.dirtyBots.add(evalCtx.botName);
    }
}

/**
 * @description Internal policy decision engine for FinOpsGuardrailEvaluator.
 *              Guarantees Observe-Only safety (missing policies, allowlisted bots, and
 *              MONITOR_ONLY never block or trip circuits), idempotent retry handling via
 *              operationId, and least-privilege circuit trip publishing.
 */
public with sharing class FinOpsGuardrailDecisionHelper {

    /**
     * @description Routes an initialized SingleEvalContext to the matching policy decision path.
     * @param evalCtx Per-request evaluation state built by FinOpsGuardrailEvaluator.
     */
    public static void applyPolicyDecision(FinOpsGuardrailEvaluator.SingleEvalContext evalCtx) {
        Boolean noActivePolicy = (evalCtx.policy == null || evalCtx.policy.Is_Active__c == false);
        if (noActivePolicy) {
            applyNoPolicyDecision(evalCtx);
            return;
        }
        if (isIdempotentRetry(evalCtx)) {
            applyIdempotentRetryDecision(evalCtx);
            return;
        }
        Boolean alreadyTripped = (evalCtx.state.isTripped == true || evalCtx.botScopedFallbackTripped);
        if (alreadyTripped) {
            applyTrippedDecision(evalCtx);
        } else {
            applyActivePolicyDecision(evalCtx);
        }
    }

    private static Boolean isIdempotentRetry(FinOpsGuardrailEvaluator.SingleEvalContext evalCtx) {
        if (String.isBlank(evalCtx.operationId)) {
            return false;
        }
        String opKey = FinOpsGuardrailBatchHelper.resolveOperationDedupeKey(evalCtx);
        if (String.isNotBlank(opKey) && evalCtx.ctx.seenOperationKeys.contains(opKey)) {
            return true;
        }
        String storedToken = FinOpsBudgetCounterHelper.toStoredOperationToken(evalCtx.operationId);
        return String.isNotBlank(storedToken)
            && String.isNotBlank(evalCtx.state.lastOperationId)
            && storedToken.equals(evalCtx.state.lastOperationId);
    }

    private static void applyIdempotentRetryDecision(FinOpsGuardrailEvaluator.SingleEvalContext evalCtx) {
        FinOpsGuardrailService.GuardrailDecision decision = evalCtx.decision;
        Boolean tripped = (evalCtx.state.isTripped == true && evalCtx.settings.isEnforced);
        decision.allowed = !tripped;
        decision.circuitTripped = tripped;
        decision.decision = tripped ? 'BLOCKED' : 'ALLOWED';
        decision.reason = 'Idempotent retry detected for operationId '
            + FinOpsBudgetCounterHelper.toStoredOperationToken(evalCtx.operationId)
            + '; counter not double-charged.';
        populateRemainingBudgets(evalCtx);
    }

    private static void applyNoPolicyDecision(FinOpsGuardrailEvaluator.SingleEvalContext evalCtx) {
        FinOpsGuardrailService.GuardrailDecision decision = evalCtx.decision;
        recordExecutedUsage(evalCtx);
        decision.allowed = true;
        decision.decision = 'ALLOWED';
        decision.circuitTripped = false;
        decision.reason = 'No active FinOps_Budget_Policy__mdt found for '
            + evalCtx.botName + '; permitted in Observe-Only mode and telemetry logged.';
    }

    private static void applyTrippedDecision(FinOpsGuardrailEvaluator.SingleEvalContext evalCtx) {
        FinOpsGuardrailService.GuardrailDecision decision = evalCtx.decision;
        if (evalCtx.settings.isAllowlisted) {
            recordExecutedUsage(evalCtx);
            decision.allowed = true;
            decision.circuitTripped = false;
            decision.decision = 'ALLOWLIST_BYPASS';
            decision.reason = 'Allowlisted critical workflow bypassed tripped circuit for ' + evalCtx.botName + '.';
        } else if (evalCtx.settings.actionMode == 'MONITOR_ONLY') {
            recordExecutedUsage(evalCtx);
            decision.allowed = true;
            decision.circuitTripped = false;
            decision.decision = 'MONITOR_WARNING';
            decision.reason = 'MONITOR_ONLY policy preserved execution despite tripped indicator for '
                + evalCtx.botName + '.';
        } else {
            decision.allowed = false;
            decision.circuitTripped = true;
            decision.decision = 'BLOCKED';
            decision.reason = String.isNotBlank(evalCtx.state.trippedReason)
                ? evalCtx.state.trippedReason
                : 'Circuit breaker is currently tripped for ' + evalCtx.botName + '.';
            decision.fallbackMessage =
                'This AI assistant has reached its configured safety threshold. Routing to standard support.';
        }
        populateRemainingBudgets(evalCtx);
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
            evalCtx.decision.circuitTripped = false;
            evalCtx.decision.decision = 'ALLOWED';
            evalCtx.decision.reason = 'Within FinOps budget caps.';
        }

        populateRemainingBudgets(evalCtx);
    }

    private static void handlePolicyBreach(
        FinOpsGuardrailEvaluator.SingleEvalContext evalCtx,
        String breachReason
    ) {
        FinOpsGuardrailService.GuardrailDecision decision = evalCtx.decision;
        if (evalCtx.settings.isAllowlisted) {
            recordExecutedUsage(evalCtx);
            decision.allowed = true;
            decision.circuitTripped = false;
            decision.decision = 'ALLOWLIST_BYPASS';
            decision.reason = 'Allowlisted critical workflow permitted despite breach: ' + breachReason;
        } else if (evalCtx.settings.actionMode == 'MONITOR_ONLY') {
            recordExecutedUsage(evalCtx);
            decision.allowed = true;
            decision.circuitTripped = false;
            decision.decision = 'MONITOR_WARNING';
            decision.reason = 'MONITOR_ONLY alert: ' + breachReason;
        } else if (evalCtx.settings.actionMode == 'SOFT_THROTTLE') {
            decision.allowed = false;
            decision.circuitTripped = false;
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
        if (String.isNotBlank(evalCtx.operationId)) {
            evalCtx.state.lastOperationId = FinOpsBudgetCounterHelper.toStoredOperationToken(evalCtx.operationId);
            recordOperationDedupe(evalCtx);
        }
        ctx.dirtyBots.add(evalCtx.botName);
        if (evalCtx.settings.isEnforced && ctx.durableAvailable) {
            ctx.dirtyDurableBots.add(evalCtx.botName);
        }

        evalCtx.decision.allowed = false;
        evalCtx.decision.decision = 'BLOCKED';
        evalCtx.decision.circuitTripped = true;
        evalCtx.decision.reason = breachReason;
        evalCtx.decision.fallbackMessage = 'AI budget circuit breaker engaged to prevent runaway credit spend.';

        Boolean canPublishTrip = Schema.sObjectType.FinOps_Circuit_Trip__e.isCreateable();
        if (canPublishTrip && !ctx.trippedBotsInTx.contains(evalCtx.botName.toLowerCase())) {
            ctx.trippedBotsInTx.add(evalCtx.botName.toLowerCase());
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
        if (String.isNotBlank(evalCtx.operationId)) {
            evalCtx.state.lastOperationId = FinOpsBudgetCounterHelper.toStoredOperationToken(evalCtx.operationId);
            recordOperationDedupe(evalCtx);
        }
        evalCtx.ctx.dirtyBots.add(evalCtx.botName);
        if (evalCtx.settings.isEnforced && evalCtx.ctx.durableAvailable) {
            evalCtx.ctx.dirtyDurableBots.add(evalCtx.botName);
        }
    }

    private static void recordOperationDedupe(FinOpsGuardrailEvaluator.SingleEvalContext evalCtx) {
        String opKey = FinOpsGuardrailBatchHelper.resolveOperationDedupeKey(evalCtx);
        if (String.isBlank(opKey) || evalCtx.ctx.seenOperationKeys.contains(opKey)) {
            return;
        }
        evalCtx.ctx.seenOperationKeys.add(opKey);
        if (evalCtx.ctx.durableAvailable) {
            String normOpId = FinOpsBudgetCounterHelper.normalizeOperationId(evalCtx.operationId);
            String slug = evalCtx.botName.trim().toLowerCase() + '|' + evalCtx.ctx.dayBucket + '|' + normOpId;
            evalCtx.ctx.opDedupeRecordsToInsert.add(new FinOps_Budget_Counter__c(
                Counter_Key__c = FinOpsBudgetCounterHelper.buildOperationDedupeKey(
                    UserInfo.getOrganizationId(),
                    evalCtx.ctx.runtimeEnv,
                    slug
                ),
                Org_Id__c = UserInfo.getOrganizationId(),
                Environment_Type__c = evalCtx.ctx.runtimeEnv.left(24),
                Bot_Api_Name__c = evalCtx.botName.left(80),
                Utc_Day_Bucket__c = evalCtx.ctx.dayBucket,
                Utc_Hour_Bucket__c = evalCtx.ctx.hourBucket,
                Daily_Credits_Reserved__c = evalCtx.estimate.credits,
                Hourly_Actions_Reserved__c = evalCtx.unitActions,
                Last_Operation_Id__c = FinOpsBudgetCounterHelper.toStoredOperationToken(normOpId)
            ));
        }
    }

    private static void populateRemainingBudgets(FinOpsGuardrailEvaluator.SingleEvalContext evalCtx) {
        evalCtx.decision.remainingDailyCredits = Math.max(0, evalCtx.settings.dailyCap - evalCtx.state.dailyCredits);
        evalCtx.decision.remainingHourlyActions = Math.max(0, evalCtx.settings.hourlyCap - evalCtx.state.hourlyActions);
    }
}

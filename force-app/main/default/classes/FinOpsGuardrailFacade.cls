/**
 * @description Minimal subscriber-safe 2GP global facade exposing Layer 1 budget checks for
 *              external subscriber Apex code across managed package namespace boundaries.
 *              Privileged circuit-control operations (manual kill-switch and reset) remain
 *              strictly internal public methods on FinOpsGuardrailService.
 */
global with sharing class FinOpsGuardrailFacade {

    /**
     * @description Subscriber-safe budget check request contract.
     */
    global class BudgetRequest {
        /** @description Target BotDefinition or Agentforce Planner DeveloperName. */
        global String botApiName;
        /** @description Optional 18-character BotVersion Id for Layer 2 verification. */
        global String botVersionId;
        /** @description Rate card Action Type key (defaults to STANDARD_ACTION). */
        global String actionType;
        /** @description Number of action units requested (defaults to 1). */
        global Decimal actionUnits;
        /** @description Set true when the action triggers downstream Flow or Apex automation. */
        global Boolean triggersFlowOrApex;
        /** @description Optional trace correlation identifier propagated to telemetry. */
        global String correlationId;
        /** @description Optional idempotency operation identifier preventing duplicate charges on retry. */
        global String operationId;
        /** @description Opt-in fail-closed toggle for invalid inputs (defaults to false / Observe-Only). */
        global Boolean enforceFailClosed;

        /**
         * @description Initializes a standard single-unit Observe-Only BudgetRequest.
         */
        global BudgetRequest() {
            this.actionType = 'STANDARD_ACTION';
            this.actionUnits = 1;
            this.triggersFlowOrApex = false;
            this.enforceFailClosed = false;
        }
    }

    /**
     * @description Subscriber-safe guardrail evaluation decision returned by FinOpsGuardrailFacade.
     */
    global class BudgetDecision {
        /** @description True if action may proceed; false if blocked by an enforced FinOps policy. */
        global Boolean allowed;
        /** @description Decision token (ALLOWED, THROTTLED, BLOCKED, MONITOR_WARNING, ALLOWLIST_BYPASS, or OBSERVE_ERROR_BYPASS). */
        global String decision;
        /** @description Sanitized explanation of the guardrail decision. */
        global String reason;
        /** @description Safe customer-facing fallback response when execution is blocked. */
        global String fallbackMessage;
        /** @description Estimated Flex Credits for this invocation. */
        global Decimal estimatedCredits;
        /** @description Estimated USD cost for this invocation. */
        global Decimal estimatedCostUsd;
        /** @description Remaining daily Flex Credit budget under policy. */
        global Decimal remainingDailyCredits;
        /** @description Remaining hourly actions under policy. */
        global Decimal remainingHourlyActions;
        /** @description True if this request tripped or encountered an active tripped circuit. */
        global Boolean circuitTripped;
        /** @description Counter state source (DURABLE_COUNTER_LOCKED, PLATFORM_CACHE_HINT, CUSTOM_SETTING_FALLBACK, or CACHE_UNAVAILABLE). */
        global String cacheSource;
        /** @description Full end-to-end Layer 1 evaluation duration in milliseconds. */
        global Long latencyMs;
        /** @description Correlation identifier recorded on telemetry events. */
        global String correlationId;
        /** @description True when workflow bypassed hard stop due to FinOps Allowlist protection. */
        global Boolean isAllowlisted;
        /** @description Detected Salesforce runtime environment (PRODUCTION or SANDBOX). */
        global String environmentType;

        /**
         * @description Initializes an allowed default BudgetDecision with zeroed counters.
         */
        global BudgetDecision() {
            this.allowed = true;
            this.decision = 'ALLOWED';
            this.estimatedCredits = 0;
            this.estimatedCostUsd = 0;
            this.remainingDailyCredits = 0;
            this.remainingHourlyActions = 0;
            this.circuitTripped = false;
            this.isAllowlisted = false;
            this.environmentType = 'PRODUCTION';
            this.latencyMs = 0;
        }
    }

    /**
     * @description Evaluates a single subscriber guardrail request on-platform.
     * @param request Subscriber BudgetRequest payload.
     * @return Subscriber BudgetDecision indicating whether execution is permitted.
     */
    global static BudgetDecision checkBudget(BudgetRequest request) {
        FinOpsGuardrailService.GuardrailRequest internalReq = toInternalRequest(request);
        FinOpsGuardrailService.GuardrailDecision internalDec =
            FinOpsGuardrailService.checkBudget(internalReq);
        return toGlobalDecision(internalDec);
    }

    /**
     * @description Bulkified subscriber guardrail entry point returning 1:1 ordered decisions.
     * @param requests Ordered list of subscriber BudgetRequest payloads.
     * @return Ordered list of BudgetDecision results aligned 1:1 with input order.
     */
    global static List<BudgetDecision> evaluateGuardrail(List<BudgetRequest> requests) {
        List<BudgetDecision> output = new List<BudgetDecision>();
        if (requests == null || requests.isEmpty()) {
            return output;
        }
        List<FinOpsGuardrailService.GuardrailRequest> internalRequests =
            new List<FinOpsGuardrailService.GuardrailRequest>();
        for (BudgetRequest req : requests) {
            internalRequests.add(toInternalRequest(req));
        }
        List<FinOpsGuardrailService.GuardrailDecision> internalDecisions =
            FinOpsGuardrailService.evaluateGuardrail(internalRequests);
        for (FinOpsGuardrailService.GuardrailDecision dec : internalDecisions) {
            output.add(toGlobalDecision(dec));
        }
        return output;
    }

    private static FinOpsGuardrailService.GuardrailRequest toInternalRequest(BudgetRequest req) {
        if (req == null) {
            return null;
        }
        FinOpsGuardrailService.GuardrailRequest mapped = new FinOpsGuardrailService.GuardrailRequest();
        mapped.botApiName = req.botApiName;
        mapped.botVersionId = req.botVersionId;
        mapped.actionType = req.actionType;
        mapped.actionUnits = req.actionUnits;
        mapped.triggersFlowOrApex = req.triggersFlowOrApex;
        mapped.correlationId = req.correlationId;
        mapped.operationId = req.operationId;
        mapped.enforceFailClosed = req.enforceFailClosed;
        return mapped;
    }

    private static BudgetDecision toGlobalDecision(FinOpsGuardrailService.GuardrailDecision dec) {
        BudgetDecision mapped = new BudgetDecision();
        if (dec == null) {
            return mapped;
        }
        mapped.allowed = dec.allowed;
        mapped.decision = dec.decision;
        mapped.reason = dec.reason;
        mapped.fallbackMessage = dec.fallbackMessage;
        mapped.estimatedCredits = dec.estimatedCredits;
        mapped.estimatedCostUsd = dec.estimatedCostUsd;
        mapped.remainingDailyCredits = dec.remainingDailyCredits;
        mapped.remainingHourlyActions = dec.remainingHourlyActions;
        mapped.circuitTripped = dec.circuitTripped;
        mapped.cacheSource = dec.cacheSource;
        mapped.latencyMs = dec.latencyMs;
        mapped.correlationId = dec.correlationId;
        mapped.isAllowlisted = dec.isAllowlisted;
        mapped.environmentType = dec.environmentType;
        return mapped;
    }
}

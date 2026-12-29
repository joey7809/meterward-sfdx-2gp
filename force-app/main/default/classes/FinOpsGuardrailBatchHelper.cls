/**
 * @description Batch lifecycle helper for FinOpsGuardrailEvaluator handling durable FOR UPDATE
 *              counter preloading, bulk durable persistence, Platform Cache hint writes with
 *              honest downgrade on put failure, and bulk Platform Event publishing.
 */
public with sharing class FinOpsGuardrailBatchHelper {

    /**
     * @description Locks durable counters in bulk for all enforced policies in the batch.
     * @param requests Incoming GuardrailRequest batch.
     * @param ctx      Transaction BulkContext to hydrate.
     */
    public static void preloadDurableEnforcedCounters(
        List<FinOpsGuardrailService.GuardrailRequest> requests,
        FinOpsGuardrailEvaluator.BulkContext ctx
    ) {
        ctx.durableAvailable = FinOpsBudgetCounterHelper.isDurableEnforcementAvailable();
        if (!ctx.durableAvailable) {
            return;
        }
        Set<String> enforcedBots = collectEnforcedBotNames(requests, ctx);
        if (enforcedBots.isEmpty()) {
            return;
        }
        Map<String, FinOps_Budget_Counter__c> locked =
            FinOpsBudgetCounterHelper.lockEnforcedCounters(enforcedBots, ctx.runtimeEnv);
        for (String botName : enforcedBots) {
            String lower = botName.toLowerCase();
            FinOps_Budget_Counter__c rec = locked.get(lower);
            ctx.durableRecordsByBot.put(lower, rec);
            FinOpsGuardrailService.CounterState state = (rec != null)
                ? FinOpsBudgetCounterHelper.toCounterState(rec, ctx.dayBucket, ctx.hourBucket)
                : new FinOpsGuardrailService.CounterState(ctx.dayBucket, ctx.hourBucket);
            ctx.workingCounters.put(lower, state);
            ctx.cacheSourceByBot.put(lower, FinOpsGuardrailCacheHelper.SOURCE_DURABLE_LOCKED);
        }
        preloadDurableOperationKeys(requests, ctx);
    }

    /**
     * @description Builds the durable per-period operation deduplication key for a request (MW-05).
     * @param evalCtx Single-request evaluation context.
     * @return Lowercased Counter_Key__c for (org, env, bot, utcDay, operationId), or null if blank.
     */
    public static String resolveOperationDedupeKey(FinOpsGuardrailEvaluator.SingleEvalContext evalCtx) {
        String normOpId = (evalCtx == null)
            ? null
            : FinOpsBudgetCounterHelper.normalizeOperationId(evalCtx.operationId);
        if (String.isBlank(normOpId) || String.isBlank(evalCtx.botName)) {
            return null;
        }
        String slug = evalCtx.botName.trim().toLowerCase() + '|' + evalCtx.ctx.dayBucket + '|' + normOpId;
        return FinOpsBudgetCounterHelper.buildOperationDedupeKey(
            UserInfo.getOrganizationId(),
            evalCtx.ctx.runtimeEnv,
            slug
        ).toLowerCase();
    }

    private static void preloadDurableOperationKeys(
        List<FinOpsGuardrailService.GuardrailRequest> requests,
        FinOpsGuardrailEvaluator.BulkContext ctx
    ) {
        Set<String> candidateKeys = new Set<String>();
        String orgId = UserInfo.getOrganizationId();
        for (FinOpsGuardrailService.GuardrailRequest req : requests) {
            String normOpId = (req == null)
                ? null
                : FinOpsBudgetCounterHelper.normalizeOperationId(req.operationId);
            if (req == null || String.isBlank(req.botApiName) || String.isBlank(normOpId)) {
                continue;
            }
            String slug = req.botApiName.trim().toLowerCase() + '|' + ctx.dayBucket + '|' + normOpId;
            candidateKeys.add(FinOpsBudgetCounterHelper.buildOperationDedupeKey(orgId, ctx.runtimeEnv, slug));
        }
        if (candidateKeys.isEmpty()) {
            return;
        }
        Map<String, FinOps_Budget_Counter__c> existing = FinOpsBudgetCounterHelper.queryCountersByKeys(candidateKeys);
        ctx.seenOperationKeys.addAll(existing.keySet());
    }

    /**
     * @description Loads or hydrates a working CounterState for a bot inside the current batch.
     * @param botName Normalized Bot API Name.
     * @param ctx     Transaction BulkContext.
     * @return Active CounterState for the bot.
     */
    public static FinOpsGuardrailService.CounterState loadWorkingCounter(
        String botName,
        FinOpsGuardrailEvaluator.BulkContext ctx
    ) {
        String lower = botName.toLowerCase();
        FinOpsGuardrailService.CounterState state = ctx.workingCounters.get(lower);
        if (state != null) {
            return state;
        }
        FinOpsGuardrailCacheHelper.CounterReadInput readInput = new FinOpsGuardrailCacheHelper.CounterReadInput();
        readInput.botApiName = botName;
        readInput.dayBucket = ctx.dayBucket;
        readInput.hourBucket = ctx.hourBucket;
        readInput.partition = ctx.partition;
        readInput.orgFallbackState = ctx.orgFallbackState;
        readInput.runtime = ctx.cacheRuntime;
        FinOpsGuardrailService.CacheReadResult readResult = FinOpsGuardrailCacheHelper.readCounterState(readInput);
        ctx.workingCounters.put(lower, readResult.state);
        ctx.cacheSourceByBot.put(lower, readResult.source);
        return readResult.state;
    }

    /**
     * @description Persists durable counter changes, writes Platform Cache hints, and publishes events.
     * @param ctx            Completed transaction BulkContext.
     * @param batchStartedAt Epoch millisecond start time for pulse latency stamping.
     */
    public static void commitBatchAndPublish(
        FinOpsGuardrailEvaluator.BulkContext ctx,
        Long batchStartedAt
    ) {
        FinOpsBudgetCounterStore.DurableCommitResult commitRes = persistDurableState(ctx);
        if (commitRes != null && commitRes.success != true) {
            applyAtomicCommitRollback(ctx, commitRes);
        }
        writeCacheHints(ctx);
        buildUsagePulses(ctx);
        publishBatchEvents(ctx, batchStartedAt);
    }

    private static Set<String> collectEnforcedBotNames(
        List<FinOpsGuardrailService.GuardrailRequest> requests,
        FinOpsGuardrailEvaluator.BulkContext ctx
    ) {
        Set<String> enforcedBots = new Set<String>();
        for (FinOpsGuardrailService.GuardrailRequest req : requests) {
            if (req == null || String.isBlank(req.botApiName)) {
                continue;
            }
            String trimmed = req.botApiName.trim();
            if (FinOpsGuardrailEvaluator.isEnforcedPolicy(ctx.policiesByBot.get(trimmed.toLowerCase()))) {
                enforcedBots.add(trimmed);
            }
        }
        return enforcedBots;
    }

    private static FinOpsBudgetCounterStore.DurableCommitResult persistDurableState(
        FinOpsGuardrailEvaluator.BulkContext ctx
    ) {
        if (!ctx.durableAvailable || (ctx.dirtyDurableBots.isEmpty() && ctx.opDedupeRecordsToInsert.isEmpty())) {
            return new FinOpsBudgetCounterStore.DurableCommitResult();
        }
        List<FinOps_Budget_Counter__c> toInsert = new List<FinOps_Budget_Counter__c>();
        List<FinOps_Budget_Counter__c> toUpdate = new List<FinOps_Budget_Counter__c>();
        for (String botName : ctx.dirtyDurableBots) {
            String lower = botName.toLowerCase();
            FinOpsGuardrailService.CounterState st = ctx.workingCounters.get(lower);
            if (st == null) {
                continue;
            }
            FinOpsBudgetCounterHelper.RecordApplyInput applyIn = new FinOpsBudgetCounterHelper.RecordApplyInput();
            applyIn.target = ctx.durableRecordsByBot.get(lower);
            applyIn.botName = botName;
            applyIn.state = st;
            applyIn.envType = ctx.runtimeEnv;
            FinOps_Budget_Counter__c populated = FinOpsBudgetCounterHelper.applyStateToRecord(applyIn);
            if (populated.Id == null) {
                toInsert.add(populated);
            } else {
                toUpdate.add(populated);
            }
        }
        if (!ctx.opDedupeRecordsToInsert.isEmpty()) {
            toInsert.addAll(ctx.opDedupeRecordsToInsert);
        }
        return FinOpsBudgetCounterHelper.persistDurableCountersAtomic(toInsert, toUpdate);
    }

    private static void applyAtomicCommitRollback(
        FinOpsGuardrailEvaluator.BulkContext ctx,
        FinOpsBudgetCounterStore.DurableCommitResult commitRes
    ) {
        Set<String> rolledBackBotsLower = collectRolledBackBotsLower(ctx);
        removeRolledBackDirtyBots(ctx, rolledBackBotsLower);
        filterRolledBackTrips(ctx, rolledBackBotsLower);
        for (FinOpsGuardrailEvaluator.SingleEvalContext evalCtx : ctx.evalContexts) {
            if (rolledBackBotsLower.contains(evalCtx.botName.toLowerCase())) {
                reflectRollbackInDecision(evalCtx, commitRes.errorMessage);
            }
        }
        FinOpsGuardrailRuntimeHelper.logEventPublishFailure(
            'LAYER_1_INLINE_CACHE',
            Math.max(1, commitRes.failedCount),
            'Atomic durable reservation rolled back: ' + String.valueOf(commitRes.errorMessage)
        );
    }

    private static Set<String> collectRolledBackBotsLower(FinOpsGuardrailEvaluator.BulkContext ctx) {
        Set<String> botsLower = new Set<String>();
        for (String botName : ctx.dirtyDurableBots) {
            botsLower.add(botName.toLowerCase());
        }
        for (FinOps_Budget_Counter__c dedupeRec : ctx.opDedupeRecordsToInsert) {
            if (String.isNotBlank(dedupeRec.Bot_Api_Name__c)) {
                botsLower.add(dedupeRec.Bot_Api_Name__c.trim().toLowerCase());
            }
        }
        return botsLower;
    }

    private static void removeRolledBackDirtyBots(
        FinOpsGuardrailEvaluator.BulkContext ctx,
        Set<String> rolledBackBotsLower
    ) {
        Set<String> remaining = new Set<String>();
        for (String dirtyBot : ctx.dirtyBots) {
            if (!rolledBackBotsLower.contains(dirtyBot.toLowerCase())) {
                remaining.add(dirtyBot);
            }
        }
        ctx.dirtyBots = remaining;
    }

    private static void filterRolledBackTrips(
        FinOpsGuardrailEvaluator.BulkContext ctx,
        Set<String> rolledBackBotsLower
    ) {
        List<FinOps_Circuit_Trip__e> keptTrips = new List<FinOps_Circuit_Trip__e>();
        for (FinOps_Circuit_Trip__e trip : ctx.tripsToPublish) {
            if (String.isBlank(trip.Bot_Api_Name__c)
                || !rolledBackBotsLower.contains(trip.Bot_Api_Name__c.trim().toLowerCase())) {
                keptTrips.add(trip);
            }
        }
        ctx.tripsToPublish = keptTrips;
    }

    private static void reflectRollbackInDecision(
        FinOpsGuardrailEvaluator.SingleEvalContext evalCtx,
        String errorMessage
    ) {
        FinOpsGuardrailService.GuardrailDecision dec = evalCtx.decision;
        String safeDetail = String.isBlank(errorMessage) ? 'Durable commit failed.' : errorMessage;
        dec.cacheSource = FinOpsGuardrailCacheHelper.SOURCE_DURABLE_WRITE_FAILED;
        if (evalCtx.settings.isAllowlisted) {
            dec.allowed = true;
            dec.circuitTripped = false;
            dec.decision = 'ALLOWLIST_BYPASS';
            dec.reason = 'Durable reservation rolled back (' + safeDetail + '); allowlisted workflow preserved.';
            return;
        }
        Boolean mustBlock = (evalCtx.request.enforceFailClosed == true || evalCtx.settings.isEnforced);
        if (mustBlock) {
            dec.allowed = false;
            dec.circuitTripped = false;
            dec.decision = 'BLOCKED';
            dec.reason = 'Durable budget reservation rolled back (atomic commit failed): ' + safeDetail;
            dec.fallbackMessage = 'Unable to confirm AI budget reservation safely. Please retry shortly.';
            return;
        }
        dec.allowed = true;
        dec.circuitTripped = false;
        dec.decision = 'OBSERVE_ERROR_BYPASS';
        dec.reason = 'Durable commit rolled back in Observe-Only mode: ' + safeDetail;
    }

    private static void buildUsagePulses(FinOpsGuardrailEvaluator.BulkContext ctx) {
        for (FinOpsGuardrailEvaluator.SingleEvalContext evalCtx : ctx.evalContexts) {
            ctx.pulsesToPublish.add(
                FinOpsGuardrailPolicyHelper.buildUsagePulse(FinOpsGuardrailEvaluator.buildPulseInput(evalCtx))
            );
        }
    }

    private static void writeCacheHints(FinOpsGuardrailEvaluator.BulkContext ctx) {
        for (String dirtyBot : ctx.dirtyBots) {
            String lower = dirtyBot.toLowerCase();
            FinOpsGuardrailCacheHelper.CounterWriteInput writeInput = new FinOpsGuardrailCacheHelper.CounterWriteInput();
            writeInput.botApiName = dirtyBot;
            writeInput.state = ctx.workingCounters.get(lower);
            writeInput.partition = ctx.partition;
            writeInput.runtime = ctx.cacheRuntime;
            if (!FinOpsGuardrailCacheHelper.writeCounterState(writeInput)) {
                downgradeFailedCacheHint(lower, ctx);
            }
        }
    }

    private static void downgradeFailedCacheHint(String botLower, FinOpsGuardrailEvaluator.BulkContext ctx) {
        List<FinOpsGuardrailService.GuardrailDecision> botDecisions = ctx.decisionsByBot.get(botLower);
        if (botDecisions == null) {
            return;
        }
        for (FinOpsGuardrailService.GuardrailDecision dec : botDecisions) {
            if (dec.cacheSource == FinOpsGuardrailCacheHelper.SOURCE_CACHE_HINT) {
                dec.cacheSource = FinOpsGuardrailCacheHelper.SOURCE_CACHE_UNAVAILABLE;
            }
        }
    }

    private static void publishBatchEvents(FinOpsGuardrailEvaluator.BulkContext ctx, Long batchStartedAt) {
        Long prePublishMs = System.currentTimeMillis() - batchStartedAt;
        for (FinOps_Usage_Pulse__e pulse : ctx.pulsesToPublish) {
            pulse.Execution_Latency_Ms__c = prePublishMs;
        }
        Integer pulseFailures = FinOpsGuardrailService.publishEventsSafely(ctx.pulsesToPublish);
        Integer tripFailures = FinOpsGuardrailService.publishEventsSafely(ctx.tripsToPublish);
        if ((pulseFailures + tripFailures) > 0) {
            FinOpsGuardrailRuntimeHelper.logEventPublishFailure(
                'LAYER_1_INLINE_CACHE',
                pulseFailures + tripFailures,
                'Pulse failures=' + pulseFailures + ', CircuitTrip failures=' + tripFailures
            );
        }
    }
}

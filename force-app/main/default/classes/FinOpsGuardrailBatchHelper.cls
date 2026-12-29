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
        if (evalCtx == null || String.isBlank(evalCtx.operationId) || String.isBlank(evalCtx.botName)) {
            return null;
        }
        String slug = evalCtx.botName.trim().toLowerCase() + '|' + evalCtx.ctx.dayBucket + '|' + evalCtx.operationId.trim();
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
            if (req == null || String.isBlank(req.botApiName) || String.isBlank(req.operationId)) {
                continue;
            }
            String slug = req.botApiName.trim().toLowerCase() + '|' + ctx.dayBucket + '|' + req.operationId.trim();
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
        persistDurableState(ctx);
        writeCacheHints(ctx);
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

    private static void persistDurableState(FinOpsGuardrailEvaluator.BulkContext ctx) {
        if (!ctx.durableAvailable || (ctx.dirtyDurableBots.isEmpty() && ctx.opDedupeRecordsToInsert.isEmpty())) {
            return;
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
        FinOpsBudgetCounterHelper.persistDurableCounters(toInsert, toUpdate);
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

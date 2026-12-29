/**
 * @description Layer 1 Inline FinOps Guardrail Service (<50ms latency, 0 extra Flex Credits).
 *              Provides both an Apex SDK entry point (checkBudget / checkBudgetBulk) and a
 *              Flow/Agentforce Subflow Wrapper (@InvocableMethod evaluateGuardrail).
 *
 *              Architecture (Zero-Egress, Zero-SOQL Hot Path):
 *              1. Reads FinOps_Budget_Policy__mdt and Flex_Credit_Rate_Card__mdt via zero-SOQL getAll().
 *              2. Reads/increments rolling hourly & daily counters in Provider Free Platform Cache
 *                 partition 'local.FinOpsGuard' (3 MB Org Cache).
 *              3. Falls back automatically to Hierarchy Custom Setting FinOps_Circuit_State__c
 *                 (application-cached, zero SOQL) if Platform Cache is evicted or unavailable.
 *              4. Publishes PublishImmediately Platform Events (FinOps_Usage_Pulse__e and
 *                 FinOps_Circuit_Trip__e) in bulk outside loops to eliminate UNABLE_TO_LOCK_ROW
 *                 and MIXED_DML_OPERATION errors.
 */
public with sharing class FinOpsGuardrailService {

    public static final String CACHE_PARTITION_NAME = 'local.FinOpsGuard';
    public static final Decimal DEFAULT_CREDITS_PER_ACTION = 20.0;
    public static final Decimal DEFAULT_USD_PER_CREDIT = 0.005;
    public static final Integer CACHE_TTL_SECONDS = 86400;

    @TestVisible
    private static Map<String, FinOps_Budget_Policy__mdt> testPoliciesByBot;
    @TestVisible
    private static Map<String, Flex_Credit_Rate_Card__mdt> testRateCardsByType;
    @TestVisible
    private static Boolean forceCacheFallbackInTest = false;
    @TestVisible
    private static Map<String, CounterState> testInMemoryCache = new Map<String, CounterState>();
    @TestVisible
    private static Boolean testEmergencyKillPermissionOverride;
    @TestVisible
    private static Boolean testSandboxOverride;
    private static Boolean cachedIsSandbox;

    /**
     * @description Input contract for both Apex SDK callers and Flow/Agentforce Subflow Wrappers.
     */
    public class GuardrailRequest {
        @InvocableVariable(label='Bot API Name' description='Target BotDefinition or Agentforce Planner DeveloperName.' required=true)
        public String botApiName;

        @InvocableVariable(label='Bot Version Id' description='Optional 18-char BotVersion Id for Layer 2 auto-kill if cap is breached.')
        public String botVersionId;

        @InvocableVariable(label='Action Type' description='Rate card Action Type key (e.g., STANDARD_ACTION, SIMPLE_TOPIC_FLOW, VOICE_TURN).')
        public String actionType;

        @InvocableVariable(label='Action Units' description='Number of action units requested (defaults to 1).')
        public Decimal actionUnits;

        @InvocableVariable(label='Triggers Flow or Apex' description='Set true when action triggers downstream Flow/Apex to enforce 10x multiplier protection.')
        public Boolean triggersFlowOrApex;

        @InvocableVariable(label='Correlation Id' description='Optional trace correlation id propagated to audit logs.')
        public String correlationId;

        public GuardrailRequest() {
            this.actionType = 'STANDARD_ACTION';
            this.actionUnits = 1;
            this.triggersFlowOrApex = false;
        }
    }

    /**
     * @description Output decision returned inline in <50ms to allow, throttle, or block execution.
     */
    public class GuardrailDecision {
        @InvocableVariable(label='Allowed' description='True if action may proceed; false if blocked by FinOps circuit breaker.')
        @AuraEnabled public Boolean allowed { get; set; }

        @InvocableVariable(label='Decision' description='ALLOWED, THROTTLED, BLOCKED, or MONITOR_WARNING.')
        @AuraEnabled public String decision { get; set; }

        @InvocableVariable(label='Reason' description='Human-readable explanation of the guardrail decision.')
        @AuraEnabled public String reason { get; set; }

        @InvocableVariable(label='Fallback Message' description='Safe customer-facing response when execution is blocked.')
        @AuraEnabled public String fallbackMessage { get; set; }

        @InvocableVariable(label='Estimated Credits' description='Estimated Flex Credits for this invocation.')
        @AuraEnabled public Decimal estimatedCredits { get; set; }

        @InvocableVariable(label='Estimated Cost USD' description='Estimated USD spend for this invocation.')
        @AuraEnabled public Decimal estimatedCostUsd { get; set; }

        @InvocableVariable(label='Remaining Daily Credits' description='Remaining daily Flex Credit budget under policy.')
        @AuraEnabled public Decimal remainingDailyCredits { get; set; }

        @InvocableVariable(label='Remaining Hourly Actions' description='Remaining hourly actions under policy.')
        @AuraEnabled public Decimal remainingHourlyActions { get; set; }

        @InvocableVariable(label='Circuit Tripped' description='True if this request tripped or encountered a tripped circuit.')
        @AuraEnabled public Boolean circuitTripped { get; set; }

        @InvocableVariable(label='Cache Source' description='PLATFORM_CACHE or CUSTOM_SETTING_FALLBACK.')
        @AuraEnabled public String cacheSource { get; set; }

        @InvocableVariable(label='Execution Latency Ms' description='Layer 1 inline evaluation time in milliseconds.')
        @AuraEnabled public Long latencyMs { get; set; }

        @InvocableVariable(label='Correlation Id' description='Correlation identifier logged on Platform Events and Audit Logs.')
        @AuraEnabled public String correlationId { get; set; }

        @InvocableVariable(label='Allowlisted Critical Workflow' description='True if workflow bypassed hard stop due to FinOps Allowlist protection.')
        @AuraEnabled public Boolean isAllowlisted { get; set; }

        @InvocableVariable(label='Environment Type' description='Auto-detected Salesforce runtime environment (PRODUCTION or SANDBOX).')
        @AuraEnabled public String environmentType { get; set; }

        public GuardrailDecision() {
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
     * @description Compact serializable counter stored in Provider Free Platform Cache (local.FinOpsGuard).
     */
    public class CounterState {
        public String utcDayBucket;
        public String utcHourBucket;
        public Decimal dailyCredits;
        public Integer hourlyActions;
        public Boolean isTripped;
        public String trippedReason;
        public Datetime trippedAt;

        public CounterState(String dayBucket, String hourBucket) {
            this.utcDayBucket = dayBucket;
            this.utcHourBucket = hourBucket;
            this.dailyCredits = 0;
            this.hourlyActions = 0;
            this.isTripped = false;
        }
    }

    /**
     * @description Flow / Agentforce Subflow Wrapper entry point (Layer 1, <50ms, 0 extra Flex Credits).
     * @param requests Bulk list of GuardrailRequest items from Flow runtime.
     * @return Ordered list of GuardrailDecision results matching input order.
     */
    @InvocableMethod(
        label='FinOps Guardrail: Check Agent Budget'
        description='Layer 1 (<50ms, 0 extra Flex Credits) budget check using Provider Free Platform Cache with Hierarchy Custom Setting fallback.'
        category='FinOps Guard'
    )
    public static List<GuardrailDecision> evaluateGuardrail(List<GuardrailRequest> requests) {
        return checkBudgetBulk(requests);
    }

    /**
     * @description Single-request Apex SDK wrapper (referenced by CI/CD Pre-Deploy Credit-Diff Gate).
     * @param request Single GuardrailRequest payload.
     * @return GuardrailDecision indicating whether execution is permitted.
     */
    public static GuardrailDecision checkBudget(GuardrailRequest request) {
        if (request == null) {
            GuardrailDecision emptyDecision = new GuardrailDecision();
            emptyDecision.allowed = false;
            emptyDecision.decision = 'BLOCKED';
            emptyDecision.reason = 'Null GuardrailRequest rejected (fail-closed).';
            emptyDecision.fallbackMessage = 'This automated action is temporarily unavailable.';
            return emptyDecision;
        }
        List<GuardrailDecision> results = checkBudgetBulk(new List<GuardrailRequest>{ request });
        return results[0];
    }

    /**
     * @description Bulkified Layer 1 evaluator — zero SOQL, zero DML in loops, single bulk EventBus.publish.
     * @param requests List of GuardrailRequest invocations.
     * @return List of GuardrailDecision objects aligned 1:1 with requests.
     */
    public static List<GuardrailDecision> checkBudgetBulk(List<GuardrailRequest> requests) {
        List<GuardrailDecision> decisions = new List<GuardrailDecision>();
        if (requests == null || requests.isEmpty()) {
            return decisions;
        }

        Map<String, FinOps_Budget_Policy__mdt> policiesByBot = loadPoliciesByBot();
        Map<String, Flex_Credit_Rate_Card__mdt> ratesByType = loadRateCardsByType();
        FinOps_Circuit_State__c orgFallbackState = FinOps_Circuit_State__c.getOrgDefaults();
        Cache.OrgPartition partition = resolveCachePartition();

        Datetime nowUtc = Datetime.now();
        String dayBucket = nowUtc.formatGmt('yyyyMMdd');
        String hourBucket = nowUtc.formatGmt('yyyyMMddHH');
        Boolean sandboxMode = isSandboxOrg();
        String runtimeEnv = sandboxMode ? 'SANDBOX' : 'PRODUCTION';

        // Local working map avoids repeated Platform Cache round-trips in bulk transactions.
        Map<String, CounterState> workingCounters = new Map<String, CounterState>();
        Map<String, String> cacheSourceByBot = new Map<String, String>();
        Set<String> dirtyBots = new Set<String>();

        List<FinOps_Usage_Pulse__e> pulsesToPublish = new List<FinOps_Usage_Pulse__e>();
        List<FinOps_Circuit_Trip__e> tripsToPublish = new List<FinOps_Circuit_Trip__e>();
        Set<String> trippedBotsInTx = new Set<String>();

        for (GuardrailRequest req : requests) {
            Long startedAt = System.currentTimeMillis();
            GuardrailDecision decision = new GuardrailDecision();
            String botName = (req == null || String.isBlank(req.botApiName)) ? 'UNSPECIFIED_BOT' : req.botApiName.trim();
            String corrId = (req != null && String.isNotBlank(req.correlationId))
                ? req.correlationId
                : generateCorrelationId(botName);
            decision.correlationId = corrId;

            if (req == null || String.isBlank(req.botApiName)) {
                decision.allowed = false;
                decision.decision = 'BLOCKED';
                decision.reason = 'Missing required botApiName in GuardrailRequest.';
                decision.fallbackMessage = 'This request cannot be processed right now. Please contact support.';
                decision.latencyMs = System.currentTimeMillis() - startedAt;
                decisions.add(decision);
                continue;
            }

            FinOps_Budget_Policy__mdt policy = policiesByBot.get(botName.toLowerCase());
            Decimal units = (req.actionUnits == null || req.actionUnits <= 0) ? 1 : req.actionUnits;
            Integer unitActions = Math.max(1, units.intValue());
            Boolean hasTriggerCascade = req.triggersFlowOrApex == true;
            String effectiveActionType = resolveEffectiveActionType(req.actionType, sandboxMode);
            CreditEstimate estimate = calculateCreditEstimate(effectiveActionType, units, hasTriggerCascade, ratesByType);

            decision.estimatedCredits = estimate.credits;
            decision.estimatedCostUsd = estimate.costUsd;
            decision.environmentType = runtimeEnv;

            // Load counter from working map -> Platform Cache -> Custom Setting fallback
            CounterState state = workingCounters.get(botName);
            String sourceLabel = cacheSourceByBot.get(botName);
            if (state == null) {
                CacheReadResult readResult = readCounterState(botName, dayBucket, hourBucket, partition, orgFallbackState);
                state = readResult.state;
                sourceLabel = readResult.source;
                workingCounters.put(botName, state);
                cacheSourceByBot.put(botName, sourceLabel);
            }
            decision.cacheSource = sourceLabel;

            // Check global fallback circuit kill flag first
            Boolean globalFallbackTripped = orgFallbackState != null
                && orgFallbackState.Is_Tripped__c == true
                && (String.isBlank(orgFallbackState.Active_Bot_Api_Name__c)
                    || orgFallbackState.Active_Bot_Api_Name__c.equalsIgnoreCase(botName));

            if (policy == null || policy.Is_Active__c == false) {
                if (globalFallbackTripped) {
                    decision.allowed = false;
                    decision.decision = 'BLOCKED';
                    decision.circuitTripped = true;
                    decision.reason = String.isNotBlank(orgFallbackState.Tripped_Reason__c)
                        ? orgFallbackState.Tripped_Reason__c
                        : 'Global org FinOps circuit breaker is tripped.';
                    decision.fallbackMessage = 'Automated assistance is paused by FinOps budget protection.';
                } else {
                    state.dailyCredits += estimate.credits;
                    state.hourlyActions += unitActions;
                    dirtyBots.add(botName);
                    decision.allowed = true;
                    decision.decision = 'ALLOWED';
                    decision.reason = 'No active FinOps_Budget_Policy__mdt found for ' + botName + '; telemetry logged.';
                }
                decision.latencyMs = System.currentTimeMillis() - startedAt;
                pulsesToPublish.add(buildUsagePulse(botName, effectiveActionType, decision.allowed ? estimate : zeroEstimate(), null, corrId, decision.decision, decision.latencyMs, nowUtc, runtimeEnv));
                decisions.add(decision);
                continue;
            }

            Decimal dailyCap = policy.Daily_Credit_Cap__c == null ? 0 : policy.Daily_Credit_Cap__c;
            Decimal hourlyCap = policy.Hourly_Action_Cap__c == null ? 0 : policy.Hourly_Action_Cap__c;
            Boolean isAllowlisted = (policy.Is_Allowlisted__c == true);
            decision.isAllowlisted = isAllowlisted;
            // Safe-by-default operational & legal posture: blank Action_Mode__c defaults strictly to MONITOR_ONLY (Observe & Alert)
            String actionMode = String.isBlank(policy.Action_Mode__c) ? 'MONITOR_ONLY' : policy.Action_Mode__c;

            // Already tripped in cache or fallback setting
            if (state.isTripped == true || globalFallbackTripped) {
                decision.circuitTripped = true;
                if (isAllowlisted) {
                    state.dailyCredits += estimate.credits;
                    state.hourlyActions += unitActions;
                    dirtyBots.add(botName);
                    decision.allowed = true;
                    decision.decision = 'ALLOWLIST_BYPASS';
                    decision.reason = 'Allowlisted critical workflow bypassed tripped circuit for ' + botName + '.';
                } else {
                    decision.allowed = (actionMode == 'MONITOR_ONLY');
                    if (decision.allowed) {
                        state.dailyCredits += estimate.credits;
                        state.hourlyActions += unitActions;
                        dirtyBots.add(botName);
                    }
                    decision.decision = decision.allowed ? 'MONITOR_WARNING' : 'BLOCKED';
                    decision.reason = String.isNotBlank(state.trippedReason)
                        ? state.trippedReason
                        : 'Circuit breaker is currently tripped for ' + botName + '.';
                    decision.fallbackMessage = 'This AI assistant has reached its configured safety threshold. Routing to standard support.';
                }
                decision.remainingDailyCredits = Math.max(0, dailyCap - state.dailyCredits);
                decision.remainingHourlyActions = Math.max(0, hourlyCap - state.hourlyActions);
                decision.latencyMs = System.currentTimeMillis() - startedAt;
                pulsesToPublish.add(buildUsagePulse(botName, effectiveActionType, decision.allowed ? estimate : zeroEstimate(), policy.Department_Cost_Center__c, corrId, decision.decision, decision.latencyMs, nowUtc, runtimeEnv));
                decisions.add(decision);
                continue;
            }

            Decimal projectedDailyCredits = state.dailyCredits + estimate.credits;
            Integer projectedHourlyActions = state.hourlyActions + unitActions;
            Boolean dailyBreached = (dailyCap > 0 && projectedDailyCredits > dailyCap);
            Boolean hourlyBreached = (hourlyCap > 0 && projectedHourlyActions > hourlyCap);

            if (dailyBreached || hourlyBreached) {
                String breachReason = dailyBreached
                    ? ('Daily Flex Credit cap exceeded (' + projectedDailyCredits.setScale(2) + ' / ' + dailyCap.setScale(0) + ' credits).')
                    : ('Hourly Action cap exceeded (' + projectedHourlyActions + ' / ' + hourlyCap.setScale(0) + ' actions).');

                if (isAllowlisted) {
                    state.dailyCredits = projectedDailyCredits;
                    state.hourlyActions = projectedHourlyActions;
                    dirtyBots.add(botName);
                    decision.allowed = true;
                    decision.decision = 'ALLOWLIST_BYPASS';
                    decision.reason = 'Allowlisted critical workflow permitted despite breach: ' + breachReason;
                } else if (actionMode == 'MONITOR_ONLY') {
                    state.dailyCredits = projectedDailyCredits;
                    state.hourlyActions = projectedHourlyActions;
                    dirtyBots.add(botName);
                    decision.allowed = true;
                    decision.decision = 'MONITOR_WARNING';
                    decision.reason = 'MONITOR_ONLY alert: ' + breachReason;
                } else if (actionMode == 'SOFT_THROTTLE') {
                    decision.allowed = false;
                    decision.decision = 'THROTTLED';
                    decision.reason = 'SOFT_THROTTLE engaged: ' + breachReason;
                    decision.fallbackMessage = 'High demand detected. Please retry your request shortly.';
                } else {
                    // HARD_STOP or HARD_STOP_AND_KILL
                    state.isTripped = true;
                    state.trippedReason = breachReason;
                    state.trippedAt = nowUtc;
                    dirtyBots.add(botName);

                    decision.allowed = false;
                    decision.decision = 'BLOCKED';
                    decision.circuitTripped = true;
                    decision.reason = breachReason;
                    decision.fallbackMessage = 'AI budget circuit breaker engaged to prevent runaway credit spend.';

                    if (!trippedBotsInTx.contains(botName)) {
                        trippedBotsInTx.add(botName);
                        Boolean shouldAutoKill = (policy.Auto_Kill_Enabled__c == true || actionMode == 'HARD_STOP_AND_KILL');
                        tripsToPublish.add(new FinOps_Circuit_Trip__e(
                            Bot_Api_Name__c = botName,
                            Bot_Version_Id__c = req.botVersionId,
                            Policy_Developer_Name__c = policy.DeveloperName,
                            Trip_Reason__c = breachReason.left(255),
                            Action_Mode__c = actionMode,
                            Auto_Kill_Requested__c = shouldAutoKill,
                            Observed_Credits__c = projectedDailyCredits.setScale(2),
                            Credit_Cap__c = dailyCap.setScale(2),
                            Correlation_Id__c = corrId,
                            Triggered_By_User_Id__c = UserInfo.getUserId(),
                            Tripped_At__c = nowUtc
                        ));
                    }
                }
            } else {
                state.dailyCredits = projectedDailyCredits;
                state.hourlyActions = projectedHourlyActions;
                dirtyBots.add(botName);

                decision.allowed = true;
                decision.decision = 'ALLOWED';
                decision.reason = 'Within FinOps budget caps.';
            }

            decision.remainingDailyCredits = Math.max(0, dailyCap - state.dailyCredits);
            decision.remainingHourlyActions = Math.max(0, hourlyCap - state.hourlyActions);
            decision.latencyMs = System.currentTimeMillis() - startedAt;

            pulsesToPublish.add(buildUsagePulse(
                botName,
                effectiveActionType,
                decision.allowed ? estimate : zeroEstimate(),
                policy.Department_Cost_Center__c,
                corrId,
                decision.decision,
                decision.latencyMs,
                nowUtc,
                runtimeEnv
            ));
            decisions.add(decision);
        }

        // Persist updated counters to Provider Free Platform Cache (single pass per distinct bot)
        for (String dirtyBot : dirtyBots) {
            writeCounterState(dirtyBot, workingCounters.get(dirtyBot), partition);
        }

        // Single bulk EventBus.publish calls outside the loop with SaveResult inspection
        if (!pulsesToPublish.isEmpty()) {
            publishEventsSafely(pulsesToPublish);
        }
        if (!tripsToPublish.isEmpty()) {
            publishEventsSafely(tripsToPublish);
        }

        return decisions;
    }

    /**
     * @description Reads current live counter state for UI / diagnostic inspection without incrementing.
     * @param botApiName Target Bot API Name.
     * @return CacheReadResult containing current CounterState and cache source label.
     */
    public static CacheReadResult inspectCounterState(String botApiName) {
        Datetime nowUtc = Datetime.now();
        String dayBucket = nowUtc.formatGmt('yyyyMMdd');
        String hourBucket = nowUtc.formatGmt('yyyyMMddHH');
        return readCounterState(
            botApiName,
            dayBucket,
            hourBucket,
            resolveCachePartition(),
            FinOps_Circuit_State__c.getOrgDefaults()
        );
    }

    /**
     * @description Trips Layer 1 circuit immediately in cache (preserving accumulated daily/hourly counters)
     *              and publishes FinOps_Circuit_Trip__e for manual 1-click emergency kill from Command Center.
     * @param botApiName   Target Bot API Name.
     * @param botVersionId Optional BotVersion Id for Layer 2 ConnectApi deactivation.
     * @param reason       Operator justification.
     * @return Correlation Id recorded across cache, Platform Event, and Audit Log.
     */
    public static String tripCircuitManually(String botApiName, String botVersionId, String reason) {
        if (!hasEmergencyKillPermission()) {
            throw new SecurityException('Insufficient privileges: FinOps_Guard_Emergency_Kill custom permission required.');
        }
        String sanitizedBot = String.isBlank(botApiName) ? 'GLOBAL_ORG_CIRCUIT' : botApiName.trim();
        String corrId = generateCorrelationId(sanitizedBot);
        Datetime nowUtc = Datetime.now();
        String dayBucket = nowUtc.formatGmt('yyyyMMdd');
        String hourBucket = nowUtc.formatGmt('yyyyMMddHH');
        String safeReason = String.isBlank(reason) ? 'Manual Emergency Kill Switch engaged.' : reason.trim().left(255);

        Cache.OrgPartition partition = resolveCachePartition();
        CacheReadResult existing = readCounterState(
            sanitizedBot,
            dayBucket,
            hourBucket,
            partition,
            FinOps_Circuit_State__c.getOrgDefaults()
        );
        CounterState state = (existing != null && existing.state != null)
            ? existing.state
            : new CounterState(dayBucket, hourBucket);
        state.isTripped = true;
        state.trippedReason = safeReason;
        state.trippedAt = nowUtc;
        writeCounterState(sanitizedBot, state, partition);

        String resolvedVersionId = botVersionId;
        if (String.isBlank(resolvedVersionId) && sanitizedBot != 'GLOBAL_ORG_CIRCUIT') {
            Map<String, Id> activeVersions = resolveActiveBotVersions(new Set<String>{ sanitizedBot });
            if (activeVersions.containsKey(sanitizedBot.toLowerCase())) {
                resolvedVersionId = String.valueOf(activeVersions.get(sanitizedBot.toLowerCase()));
            }
        }

        FinOps_Circuit_Trip__e tripEvent = new FinOps_Circuit_Trip__e(
            Bot_Api_Name__c = sanitizedBot,
            Bot_Version_Id__c = resolvedVersionId,
            Policy_Developer_Name__c = 'MANUAL_OVERRIDE',
            Trip_Reason__c = safeReason,
            Action_Mode__c = 'HARD_STOP_AND_KILL',
            Auto_Kill_Requested__c = true,
            Observed_Credits__c = state.dailyCredits == null ? 0 : state.dailyCredits,
            Credit_Cap__c = 0,
            Correlation_Id__c = corrId,
            Triggered_By_User_Id__c = UserInfo.getUserId(),
            Tripped_At__c = nowUtc
        );
        publishEventsSafely(new List<SObject>{ tripEvent });
        return corrId;
    }

    /**
     * @description Resets Layer 1 cache and bot-scoped fallback Custom Setting circuit state with full CRUD/FLS enforcement.
     * @param botApiName    Target Bot API Name.
     * @param justification Operator audit justification.
     * @return Correlation Id of the audit log entry.
     */
    public static String resetCircuit(String botApiName, String justification) {
        if (!hasEmergencyKillPermission()) {
            throw new SecurityException('Insufficient privileges: FinOps_Guard_Emergency_Kill custom permission required.');
        }
        String sanitizedBot = String.isBlank(botApiName) ? 'GLOBAL_ORG_CIRCUIT' : botApiName.trim();
        String corrId = generateCorrelationId(sanitizedBot);
        Datetime nowUtc = Datetime.now();

        CounterState freshState = new CounterState(nowUtc.formatGmt('yyyyMMdd'), nowUtc.formatGmt('yyyyMMddHH'));
        freshState.isTripped = false;
        freshState.trippedReason = null;
        freshState.trippedAt = null;
        writeCounterState(sanitizedBot, freshState, resolveCachePartition());

        // Reset Hierarchy Custom Setting fallback ONLY when it belongs to this bot (or global) so resetting Bot B never un-trips Bot A
        FinOps_Circuit_State__c orgDefault = FinOps_Circuit_State__c.getOrgDefaults();
        Boolean isNewSetting = (orgDefault == null || orgDefault.Id == null);
        Boolean settingBelongsToBot = isNewSetting
            || sanitizedBot == 'GLOBAL_ORG_CIRCUIT'
            || String.isBlank(orgDefault.Active_Bot_Api_Name__c)
            || orgDefault.Active_Bot_Api_Name__c.equalsIgnoreCase(sanitizedBot);

        if (isNewSetting && Schema.sObjectType.FinOps_Circuit_State__c.isCreateable()) {
            FinOps_Circuit_State__c freshSetting = new FinOps_Circuit_State__c(
                SetupOwnerId = UserInfo.getOrganizationId(),
                Is_Tripped__c = false,
                Tripped_Reason__c = null,
                Tripped_At__c = null,
                Hourly_Counter_Snapshot__c = 0,
                Daily_Credits_Snapshot__c = 0,
                Active_Bot_Api_Name__c = sanitizedBot
            );
            SObjectAccessDecision settingDecision = Security.stripInaccessible(
                AccessType.CREATABLE,
                new List<FinOps_Circuit_State__c>{ freshSetting }
            );
            Database.insert(settingDecision.getRecords(), false, AccessLevel.USER_MODE);
        } else if (!isNewSetting && settingBelongsToBot && Schema.sObjectType.FinOps_Circuit_State__c.isUpdateable()) {
            orgDefault.Is_Tripped__c = false;
            orgDefault.Tripped_Reason__c = null;
            orgDefault.Tripped_At__c = null;
            orgDefault.Hourly_Counter_Snapshot__c = 0;
            orgDefault.Daily_Credits_Snapshot__c = 0;
            orgDefault.Active_Bot_Api_Name__c = sanitizedBot;

            SObjectAccessDecision settingDecision = Security.stripInaccessible(
                AccessType.UPDATABLE,
                new List<FinOps_Circuit_State__c>{ orgDefault }
            );
            Database.update(settingDecision.getRecords(), false, AccessLevel.USER_MODE);
        }

        // Write clean audit log record
        if (Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()) {
            FinOps_Audit_Log__c resetLog = new FinOps_Audit_Log__c(
                Bot_Api_Name__c = sanitizedBot,
                Event_Type__c = 'CIRCUIT_RESET',
                Severity__c = 'INFO',
                Action_Taken__c = 'Circuit breaker reset in Layer 1 Cache and Custom Setting fallback.',
                Reason_Detail__c = String.isBlank(justification) ? 'Operator reset.' : justification.left(32000),
                Execution_Layer__c = 'UI_COMMAND_CENTER',
                Latency_Ms__c = 0,
                Correlation_Id__c = corrId,
                Actor_User_Id__c = UserInfo.getUserId(),
                Occurred_At__c = nowUtc
            );
            SObjectAccessDecision logDecision = Security.stripInaccessible(
                AccessType.CREATABLE,
                new List<FinOps_Audit_Log__c>{ resetLog }
            );
            Database.insert(logDecision.getRecords(), false, AccessLevel.USER_MODE);
        }

        return corrId;
    }

    /**
     * @description Zero-SOQL detection of Salesforce Sandbox orgs using DomainParser.
     *              Enables automatic 16-credit/action Sandbox-to-Prod leak metering on Layer 1.
     * @return True when executing inside a Sandbox org.
     */
    public static Boolean isSandboxOrg() {
        if (Test.isRunningTest() && testSandboxOverride != null) {
            return testSandboxOverride;
        }
        if (cachedIsSandbox != null) {
            return cachedIsSandbox;
        }
        try {
            Domain parsed = System.DomainParser.parse(URL.getOrgDomainUrl());
            cachedIsSandbox = String.isNotBlank(parsed.getSandboxName());
        } catch (Exception ex) {
            cachedIsSandbox = false;
        }
        return cachedIsSandbox;
    }

    /**
     * @description Checks whether a specific bot is allowlisted as a mission-critical workflow.
     * @param botApiName Target Bot API Name.
     * @return True if policy marks Is_Allowlisted__c = true.
     */
    public static Boolean isBotAllowlisted(String botApiName) {
        if (String.isBlank(botApiName)) {
            return false;
        }
        FinOps_Budget_Policy__mdt policy = loadPoliciesByBot().get(botApiName.trim().toLowerCase());
        return policy != null && policy.Is_Allowlisted__c == true;
    }

    private static String resolveEffectiveActionType(String rawActionType, Boolean sandboxMode) {
        String normalized = String.isBlank(rawActionType) ? 'STANDARD_ACTION' : rawActionType.trim().toUpperCase();
        if (!sandboxMode) {
            return normalized;
        }
        if (normalized == 'STANDARD_ACTION') {
            return 'SANDBOX_ACTION';
        }
        if (normalized == 'VOICE_TURN') {
            return 'SANDBOX_VOICE_TURN';
        }
        return normalized;
    }

    /**
     * @description Bulk-resolves active BotVersion Ids by BotDefinition DeveloperName (lowercase keyed).
     *              Safely guards against orgs where Einstein Bots / Agentforce metadata is disabled.
     * @param botApiNames Set of Bot API names.
     * @return Map of lowercase botApiName -> active BotVersion Id.
     */
    public static Map<String, Id> resolveActiveBotVersions(Set<String> botApiNames) {
        Map<String, Id> resolved = new Map<String, Id>();
        if (botApiNames == null || botApiNames.isEmpty()) {
            return resolved;
        }
        Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
        if (gd == null || !gd.containsKey('botversion')) {
            return resolved;
        }
        try {
            Map<String, Object> binds = new Map<String, Object>{ 'targetNames' => botApiNames };
            List<SObject> rows = Database.queryWithBinds(
                'SELECT Id, BotDefinition.DeveloperName FROM BotVersion ' +
                'WHERE Status = \'Active\' AND BotDefinition.DeveloperName IN :targetNames LIMIT 200',
                binds,
                AccessLevel.USER_MODE
            );
            for (SObject row : rows) {
                SObject def = row.getSObject('BotDefinition');
                if (def != null && def.get('DeveloperName') != null) {
                    String devName = String.valueOf(def.get('DeveloperName')).trim().toLowerCase();
                    resolved.put(devName, (Id) row.get('Id'));
                }
            }
        } catch (Exception ex) {
            System.debug(LoggingLevel.WARN, 'FinOpsGuardrailService: BotVersion dynamic lookup skipped -> ' + ex.getMessage());
        }
        return resolved;
    }

    private static CreditEstimate zeroEstimate() {
        CreditEstimate z = new CreditEstimate();
        z.credits = 0;
        z.costUsd = 0;
        return z;
    }

    private static void publishEventsSafely(List<SObject> eventsToPublish) {
        if (eventsToPublish == null || eventsToPublish.isEmpty()) {
            return;
        }
        List<Database.SaveResult> results = EventBus.publish(eventsToPublish);
        for (Database.SaveResult sr : results) {
            if (!sr.isSuccess()) {
                System.debug(LoggingLevel.ERROR, 'FinOpsGuardrailService: EventBus.publish failed -> ' + sr.getErrors());
            }
        }
    }

    /**
     * @description Checks whether the running user holds the package emergency kill custom permission.
     * @return True if FinOps_Guard_Emergency_Kill is enabled for the user.
     */
    public static Boolean hasEmergencyKillPermission() {
        if (Test.isRunningTest() && testEmergencyKillPermissionOverride != null) {
            return testEmergencyKillPermissionOverride;
        }
        return FeatureManagement.checkPermission('FinOps_Guard_Emergency_Kill');
    }

    /**
     * @description Returns all configured FinOps_Budget_Policy__mdt rows (zero SOQL, test-injectable).
     * @return List of FinOps_Budget_Policy__mdt metadata records.
     */
    public static List<FinOps_Budget_Policy__mdt> getAllPolicies() {
        if (Test.isRunningTest() && testPoliciesByBot != null) {
            return testPoliciesByBot.values();
        }
        return FinOps_Budget_Policy__mdt.getAll().values();
    }

    /**
     * @description Wrapper combining CounterState with origin metadata.
     */
    public class CacheReadResult {
        public CounterState state;
        public String source;
    }

    private class CreditEstimate {
        public Decimal credits;
        public Decimal costUsd;
    }

    private static CreditEstimate calculateCreditEstimate(
        String actionType,
        Decimal units,
        Boolean hasTriggerCascade,
        Map<String, Flex_Credit_Rate_Card__mdt> ratesByType
    ) {
        CreditEstimate est = new CreditEstimate();
        String key = String.isBlank(actionType) ? 'standard_action' : actionType.trim().toLowerCase();
        Flex_Credit_Rate_Card__mdt card = ratesByType.get(key);

        Decimal baseCredits = (card != null && card.Credits_Per_Unit__c != null)
            ? card.Credits_Per_Unit__c
            : (key == 'sandbox_action' ? 16.0 : (key == 'sandbox_voice_turn' ? 24.0 : (key == 'voice_turn' ? 30.0 : DEFAULT_CREDITS_PER_ACTION)));
        Decimal usdPerCredit = (card != null && card.Unit_Price_USD__c != null)
            ? card.Unit_Price_USD__c
            : DEFAULT_USD_PER_CREDIT;
        Decimal multiplier = (hasTriggerCascade && card != null && card.Trigger_Multiplier__c != null && card.Trigger_Multiplier__c > 0)
            ? card.Trigger_Multiplier__c
            : 1.0;

        est.credits = (baseCredits * multiplier * units).setScale(4);
        est.costUsd = (est.credits * usdPerCredit).setScale(6);
        return est;
    }

    private static Map<String, FinOps_Budget_Policy__mdt> loadPoliciesByBot() {
        if (Test.isRunningTest() && testPoliciesByBot != null) {
            return testPoliciesByBot;
        }
        Map<String, FinOps_Budget_Policy__mdt> result = new Map<String, FinOps_Budget_Policy__mdt>();
        for (FinOps_Budget_Policy__mdt policy : FinOps_Budget_Policy__mdt.getAll().values()) {
            if (String.isNotBlank(policy.Target_Bot_Api_Name__c)) {
                result.put(policy.Target_Bot_Api_Name__c.trim().toLowerCase(), policy);
            }
        }
        return result;
    }

    private static Map<String, Flex_Credit_Rate_Card__mdt> loadRateCardsByType() {
        if (Test.isRunningTest() && testRateCardsByType != null) {
            return testRateCardsByType;
        }
        Map<String, Flex_Credit_Rate_Card__mdt> result = new Map<String, Flex_Credit_Rate_Card__mdt>();
        for (Flex_Credit_Rate_Card__mdt card : Flex_Credit_Rate_Card__mdt.getAll().values()) {
            if (String.isNotBlank(card.Action_Type__c)) {
                result.put(card.Action_Type__c.trim().toLowerCase(), card);
            }
        }
        return result;
    }

    private static Cache.OrgPartition resolveCachePartition() {
        if (Test.isRunningTest() && forceCacheFallbackInTest) {
            return null;
        }
        try {
            return Cache.Org.getPartition(CACHE_PARTITION_NAME);
        } catch (Exception ex) {
            return null;
        }
    }

    @TestVisible
    private static String buildAlphanumericCacheKey(String botApiName) {
        Blob digest = Crypto.generateDigest('SHA-256', Blob.valueOf('fgd|' + String.valueOf(botApiName).toLowerCase()));
        return 'fgd' + EncodingUtil.convertToHex(digest).substring(0, 32);
    }

    private static CacheReadResult readCounterState(
        String botApiName,
        String dayBucket,
        String hourBucket,
        Cache.OrgPartition partition,
        FinOps_Circuit_State__c orgFallbackState
    ) {
        CacheReadResult output = new CacheReadResult();
        String cacheKey = buildAlphanumericCacheKey(botApiName);
        CounterState loaded = null;

        if (Test.isRunningTest() && !forceCacheFallbackInTest && testInMemoryCache.containsKey(cacheKey)) {
            loaded = testInMemoryCache.get(cacheKey);
            output.source = 'PLATFORM_CACHE';
        } else if (partition != null) {
            try {
                Object raw = partition.get(cacheKey);
                if (raw instanceof String && String.isNotBlank((String) raw)) {
                    loaded = (CounterState) JSON.deserialize((String) raw, CounterState.class);
                    output.source = 'PLATFORM_CACHE';
                }
            } catch (Exception ex) {
                loaded = null;
            }
        }

        if (loaded == null) {
            loaded = new CounterState(dayBucket, hourBucket);
            output.source = (partition == null) ? 'CUSTOM_SETTING_FALLBACK' : 'PLATFORM_CACHE';
            if (orgFallbackState != null) {
                Boolean appliesToBot = String.isBlank(orgFallbackState.Active_Bot_Api_Name__c)
                    || orgFallbackState.Active_Bot_Api_Name__c.equalsIgnoreCase(botApiName);
                if (appliesToBot) {
                    loaded.isTripped = (orgFallbackState.Is_Tripped__c == true);
                    loaded.trippedReason = orgFallbackState.Tripped_Reason__c;
                    loaded.trippedAt = orgFallbackState.Tripped_At__c;
                    if (partition == null) {
                        loaded.hourlyActions = orgFallbackState.Hourly_Counter_Snapshot__c == null
                            ? 0
                            : orgFallbackState.Hourly_Counter_Snapshot__c.intValue();
                        loaded.dailyCredits = orgFallbackState.Daily_Credits_Snapshot__c == null
                            ? 0
                            : orgFallbackState.Daily_Credits_Snapshot__c;
                    }
                }
            }
        }

        // Roll buckets cleanly when UTC hour or UTC day changes
        if (loaded.utcDayBucket != dayBucket) {
            loaded.utcDayBucket = dayBucket;
            loaded.dailyCredits = 0;
        }
        if (loaded.utcHourBucket != hourBucket) {
            loaded.utcHourBucket = hourBucket;
            loaded.hourlyActions = 0;
        }

        output.state = loaded;
        return output;
    }

    private static void writeCounterState(String botApiName, CounterState state, Cache.OrgPartition partition) {
        if (state == null) {
            return;
        }
        String cacheKey = buildAlphanumericCacheKey(botApiName);
        if (Test.isRunningTest() && !forceCacheFallbackInTest) {
            testInMemoryCache.put(cacheKey, state);
        }
        if (partition != null) {
            try {
                partition.put(cacheKey, JSON.serialize(state), CACHE_TTL_SECONDS, Cache.Visibility.ALL, false);
            } catch (Exception ex) {
                System.debug(LoggingLevel.WARN, 'FinOpsGuardrailService: Platform Cache write skipped -> ' + ex.getMessage());
            }
        }
    }

    private static FinOps_Usage_Pulse__e buildUsagePulse(
        String botName,
        String actionType,
        CreditEstimate est,
        String costCenter,
        String corrId,
        String decisionLabel,
        Long latencyMs,
        Datetime occurredAt,
        String environmentType
    ) {
        return new FinOps_Usage_Pulse__e(
            Bot_Api_Name__c = botName.left(80),
            Action_Type__c = String.isBlank(actionType) ? 'STANDARD_ACTION' : actionType.left(80),
            Credits_Consumed__c = est.credits,
            Estimated_Cost_USD__c = est.costUsd,
            Department_Cost_Center__c = String.isBlank(costCenter) ? 'UNASSIGNED' : costCenter.left(80),
            Correlation_Id__c = corrId,
            Guard_Decision__c = decisionLabel,
            Environment_Type__c = String.isBlank(environmentType) ? 'PRODUCTION' : environmentType.left(24),
            Execution_Latency_Ms__c = latencyMs,
            Initiating_User_Id__c = UserInfo.getUserId(),
            Occurred_At__c = occurredAt
        );
    }

    private static String generateCorrelationId(String botName) {
        String entropy = botName + '|' + UserInfo.getUserId() + '|' + System.currentTimeMillis() + '|' + Crypto.getRandomInteger();
        return 'FGD-' + EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(entropy))).substring(0, 16).toUpperCase();
    }
}

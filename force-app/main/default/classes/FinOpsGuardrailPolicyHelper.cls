/**
 * @description Internal policy, rate-card credit estimation, usage pulse construction, and
 *              Platform Event publishing helper for FinOpsGuardrailService.
 *              Strictly zero-SOQL on the Layer 1 hot path and 100% Zero-Egress.
 */
public with sharing class FinOpsGuardrailPolicyHelper {

    private static final Map<String, Decimal> FALLBACK_CREDITS_BY_ACTION = new Map<String, Decimal>{
        'sandbox_action' => 16.0,
        'sandbox_voice_turn' => 24.0,
        'voice_turn' => 30.0
    };

    private static final Map<String, String> SANDBOX_ACTION_MAP = new Map<String, String>{
        'STANDARD_ACTION' => 'SANDBOX_ACTION',
        'VOICE_TURN' => 'SANDBOX_VOICE_TURN'
    };

    /**
     * @description Computed Flex Credit and USD estimate for a single guardrail invocation.
     */
    public class CreditEstimate {
        public Decimal credits = 0;
        public Decimal costUsd = 0;
    }

    /**
     * @description Parameter object encapsulating inputs to calculateCreditEstimate.
     */
    public class CreditEstimateInput {
        public String actionType;
        public Decimal units;
        public Boolean hasTriggerCascade = false;
        public Map<String, Flex_Credit_Rate_Card__mdt> ratesByType;
    }

    /**
     * @description Parameter object encapsulating inputs to buildUsagePulse.
     */
    public class UsagePulseInput {
        public String botName;
        public String actionType;
        public CreditEstimate estimate;
        public String costCenter;
        public String correlationId;
        public String decisionLabel;
        public Long latencyMs;
        public Datetime occurredAt;
        public String environmentType;
    }

    /**
     * @description Loads FinOps_Budget_Policy__mdt keyed by lowercase Target_Bot_Api_Name__c.
     * @param testOverride Optional test policy map override.
     * @return Map of lowercase bot API name to FinOps_Budget_Policy__mdt record.
     */
    public static Map<String, FinOps_Budget_Policy__mdt> loadPoliciesByBot(
        Map<String, FinOps_Budget_Policy__mdt> testOverride
    ) {
        if (testOverride != null) {
            return testOverride;
        }
        Map<String, FinOps_Budget_Policy__mdt> result = new Map<String, FinOps_Budget_Policy__mdt>();
        for (FinOps_Budget_Policy__mdt policy : FinOps_Budget_Policy__mdt.getAll().values()) {
            if (String.isNotBlank(policy.Target_Bot_Api_Name__c)) {
                result.put(policy.Target_Bot_Api_Name__c.trim().toLowerCase(), policy);
            }
        }
        return result;
    }

    /**
     * @description Loads Flex_Credit_Rate_Card__mdt keyed by lowercase Action_Type__c.
     * @param testOverride Optional test rate card map override.
     * @return Map of lowercase action type to Flex_Credit_Rate_Card__mdt record.
     */
    public static Map<String, Flex_Credit_Rate_Card__mdt> loadRateCardsByType(
        Map<String, Flex_Credit_Rate_Card__mdt> testOverride
    ) {
        if (testOverride != null) {
            return testOverride;
        }
        Map<String, Flex_Credit_Rate_Card__mdt> result = new Map<String, Flex_Credit_Rate_Card__mdt>();
        for (Flex_Credit_Rate_Card__mdt card : Flex_Credit_Rate_Card__mdt.getAll().values()) {
            if (String.isNotBlank(card.Action_Type__c)) {
                result.put(card.Action_Type__c.trim().toLowerCase(), card);
            }
        }
        return result;
    }

    /**
     * @description Returns all configured FinOps_Budget_Policy__mdt rows honoring test overrides.
     * @param testOverride Optional test policy map override.
     * @return List of FinOps_Budget_Policy__mdt records.
     */
    public static List<FinOps_Budget_Policy__mdt> getAllPolicies(
        Map<String, FinOps_Budget_Policy__mdt> testOverride
    ) {
        Boolean useOverride = (Test.isRunningTest() && testOverride != null);
        if (useOverride) {
            return testOverride.values();
        }
        return FinOps_Budget_Policy__mdt.getAll().values();
    }

    /**
     * @description Checks whether a bot is allowlisted as a mission-critical workflow.
     * @param botApiName   Target Bot API Name.
     * @param testOverride Optional test policy map override.
     * @return True when an active policy marks Is_Allowlisted__c = true.
     */
    public static Boolean isBotAllowlisted(
        String botApiName,
        Map<String, FinOps_Budget_Policy__mdt> testOverride
    ) {
        if (String.isBlank(botApiName)) {
            return false;
        }
        FinOps_Budget_Policy__mdt policy = loadPoliciesByBot(testOverride).get(botApiName.trim().toLowerCase());
        return policy != null && policy.Is_Allowlisted__c == true;
    }

    /**
     * @description Maps action type to Sandbox metering rates when running in a Sandbox org.
     * @param rawActionType Requested action type key.
     * @param runtimeEnv    Runtime environment label ('SANDBOX' or 'PRODUCTION').
     * @return Effective uppercase rate-card action type key.
     */
    public static String resolveEffectiveActionType(String rawActionType, String runtimeEnv) {
        String normalized = String.isBlank(rawActionType) ? 'STANDARD_ACTION' : rawActionType.trim().toUpperCase();
        Boolean mapSandbox = (runtimeEnv == 'SANDBOX' && SANDBOX_ACTION_MAP.containsKey(normalized));
        return mapSandbox ? SANDBOX_ACTION_MAP.get(normalized) : normalized;
    }

    /**
     * @description Calculates estimated Flex Credits and USD spend using rate-card metadata and 10x trigger multiplier.
     * @param input CreditEstimateInput parameter object.
     * @return CreditEstimate with scaled credits and USD cost.
     */
    public static CreditEstimate calculateCreditEstimate(CreditEstimateInput input) {
        CreditEstimate est = new CreditEstimate();
        String key = String.isBlank(input.actionType) ? 'standard_action' : input.actionType.trim().toLowerCase();
        Flex_Credit_Rate_Card__mdt card = input.ratesByType.get(key);

        Decimal baseCredits = resolveBaseCredits(key, card);
        Boolean hasCustomPrice = (card != null && card.Unit_Price_USD__c != null);
        Decimal usdPerCredit = hasCustomPrice ? card.Unit_Price_USD__c : FinOpsGuardrailService.DEFAULT_USD_PER_CREDIT;
        Decimal multiplier = resolveMultiplier(input, card);

        est.credits = (baseCredits * multiplier * input.units).setScale(4);
        est.costUsd = (est.credits * usdPerCredit).setScale(6);
        return est;
    }

    /**
     * @description Returns a zero-credit, zero-cost CreditEstimate instance.
     * @return Zeroed CreditEstimate.
     */
    public static CreditEstimate zeroEstimate() {
        return new CreditEstimate();
    }

    /**
     * @description Constructs a FinOps_Usage_Pulse__e Platform Event payload from a parameter object.
     * @param input UsagePulseInput containing normalized telemetry attributes.
     * @return Populated FinOps_Usage_Pulse__e record ready for bulk EventBus.publish.
     */
    public static FinOps_Usage_Pulse__e buildUsagePulse(UsagePulseInput input) {
        return new FinOps_Usage_Pulse__e(
            Bot_Api_Name__c = input.botName.left(80),
            Action_Type__c = String.isBlank(input.actionType) ? 'STANDARD_ACTION' : input.actionType.left(80),
            Credits_Consumed__c = input.estimate.credits,
            Estimated_Cost_USD__c = input.estimate.costUsd,
            Department_Cost_Center__c = String.isBlank(input.costCenter) ? 'UNASSIGNED' : input.costCenter.left(80),
            Correlation_Id__c = input.correlationId,
            Guard_Decision__c = input.decisionLabel,
            Environment_Type__c = String.isBlank(input.environmentType) ? 'PRODUCTION' : input.environmentType.left(24),
            Execution_Latency_Ms__c = input.latencyMs,
            Initiating_User_Id__c = UserInfo.getUserId(),
            Occurred_At__c = input.occurredAt
        );
    }

    /**
     * @description Generates a deterministic-length SHA-256 correlation identifier prefixed with 'FGD-'.
     * @param botName Bot API Name used as trace entropy.
     * @return 20-character correlation identifier.
     */
    public static String generateCorrelationId(String botName) {
        String entropy = botName + '|' + UserInfo.getUserId() + '|'
            + System.currentTimeMillis() + '|' + Crypto.getRandomInteger();
        return 'FGD-' + EncodingUtil.convertToHex(
            Crypto.generateDigest('SHA-256', Blob.valueOf(entropy))
        ).substring(0, 16).toUpperCase();
    }

    private static Decimal resolveBaseCredits(String key, Flex_Credit_Rate_Card__mdt card) {
        Boolean hasCardRate = (card != null && card.Credits_Per_Unit__c != null);
        if (hasCardRate) {
            return card.Credits_Per_Unit__c;
        }
        return FALLBACK_CREDITS_BY_ACTION.containsKey(key)
            ? FALLBACK_CREDITS_BY_ACTION.get(key)
            : FinOpsGuardrailService.DEFAULT_CREDITS_PER_ACTION;
    }

    private static Decimal resolveMultiplier(CreditEstimateInput input, Flex_Credit_Rate_Card__mdt card) {
        Boolean applyMultiplier = (input.hasTriggerCascade == true
            && card != null
            && card.Trigger_Multiplier__c != null
            && card.Trigger_Multiplier__c > 0);
        return applyMultiplier ? card.Trigger_Multiplier__c : 1.0;
    }
}

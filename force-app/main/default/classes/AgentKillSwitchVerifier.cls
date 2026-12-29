/**
 * @description Authoritative 4-gate Layer 2 Kill-Switch verification engine for AgentKillSwitchQueueable.
 *              Re-verifies event freshness (<=15 min), active non-allowlisted HARD_STOP_AND_KILL policy,
 *              manual actor privilege or durable FinOps_Budget_Counter__c breach proof, and exact active
 *              BotVersion identity before allowing any BotVersion deactivation.
 */
public with sharing class AgentKillSwitchVerifier {

    public static final Integer MAX_EVENT_AGE_MINUTES = 15;
    private static final Integer MAX_FUTURE_SKEW_MINUTES = 2;

    @TestVisible
    private static Set<Id> testAuthorizedManualUserIds {
        get { return AgentKillSwitchVerificationLoader.testAuthorizedManualUserIds; }
        set { AgentKillSwitchVerificationLoader.testAuthorizedManualUserIds = value; }
    }

    /**
     * @description Bulk-loaded verification state shared across one AgentKillSwitchQueueable batch.
     */
    public class VerificationContext {
        public Datetime nowUtc;
        public String orgId;
        public String envType;
        public Map<String, FinOps_Budget_Policy__mdt> policiesByBot =
            new Map<String, FinOps_Budget_Policy__mdt>();
        public Map<String, FinOps_Budget_Counter__c> countersByBot =
            new Map<String, FinOps_Budget_Counter__c>();
        public Set<Id> authorizedManualUsers = new Set<Id>();
        public Map<String, Id> activeBotVersionsByBot = new Map<String, Id>();
    }

    /**
     * @description Verification verdict returned for a single KillSwitchRequest.
     */
    public class VerificationResult {
        public Boolean approved = false;
        public String rejectionCode;
        public String severity = 'WARNING';
        public String reason;
        public Id verifiedVersionId;
    }

    /**
     * @description Bulk-loads policies, durable counters, admin authorizations, and active BotVersions.
     * @param requests Kill-switch request batch to prepare verification context for.
     * @return Populated VerificationContext with zero SOQL inside request loops.
     */
    public static VerificationContext buildContext(List<AgentKillSwitchQueueable.KillSwitchRequest> requests) {
        return AgentKillSwitchVerificationLoader.buildContext(requests);
    }

    /**
     * @description Re-verifies all 4 security gates for a single Layer 2 kill-switch request.
     * @param req KillSwitchRequest constructed from FinOps_Circuit_Trip__e.
     * @param ctx Preloaded VerificationContext.
     * @return VerificationResult indicating approval and verified BotVersion Id, or rejection reason.
     */
    public static VerificationResult verifyRequest(
        AgentKillSwitchQueueable.KillSwitchRequest req,
        VerificationContext ctx
    ) {
        if (req == null || String.isBlank(req.botApiName)) {
            return buildRejection('REJECTED_INVALID_REQUEST', 'CRITICAL', 'Missing botApiName on kill-switch request.');
        }
        if (!isFreshEvent(req.trippedAt, ctx.nowUtc)) {
            return buildRejection(
                'REJECTED_STALE_EVENT',
                'CRITICAL',
                'Tripped_At__c is missing, future-dated, or older than ' + MAX_EVENT_AGE_MINUTES + ' minutes.'
            );
        }

        String botLower = req.botApiName.trim().toLowerCase();
        FinOps_Budget_Policy__mdt policy = ctx.policiesByBot.get(botLower);
        VerificationResult policyRejection = checkPolicyEligibility(policy);
        if (policyRejection != null) {
            return policyRejection;
        }

        VerificationResult authRejection = checkAuthorityOrBreach(req, policy, ctx);
        if (authRejection != null) {
            return authRejection;
        }
        return verifyBotVersionIdentity(req, botLower, ctx);
    }

    private static Boolean isFreshEvent(Datetime trippedAt, Datetime nowUtc) {
        return trippedAt != null
            && nowUtc != null
            && trippedAt >= nowUtc.addMinutes(-MAX_EVENT_AGE_MINUTES)
            && trippedAt <= nowUtc.addMinutes(MAX_FUTURE_SKEW_MINUTES);
    }

    private static VerificationResult checkPolicyEligibility(FinOps_Budget_Policy__mdt policy) {
        if (policy == null || policy.Is_Active__c != true) {
            return buildRejection(
                'REJECTED_INACTIVE_OR_MISSING_POLICY',
                'CRITICAL',
                'No active FinOps_Budget_Policy__mdt exists for target bot.'
            );
        }
        if (policy.Is_Allowlisted__c == true) {
            return buildRejection(
                'REJECTED_ALLOWLISTED_BOT',
                'CRITICAL',
                'Target bot is protected by Is_Allowlisted__c = true.'
            );
        }
        if (!'HARD_STOP_AND_KILL'.equalsIgnoreCase(policy.Action_Mode__c)) {
            return buildRejection(
                'REJECTED_POLICY_NOT_HARD_KILL',
                'WARNING',
                'Active policy Action_Mode__c is ' + String.valueOf(policy.Action_Mode__c) + ' (HARD_STOP_AND_KILL required).'
            );
        }
        return null;
    }

    private static VerificationResult checkAuthorityOrBreach(
        AgentKillSwitchQueueable.KillSwitchRequest req,
        FinOps_Budget_Policy__mdt policy,
        VerificationContext ctx
    ) {
        if ('MANUAL_OVERRIDE'.equalsIgnoreCase(req.policyDeveloperName)) {
            Boolean authorized = (req.triggeredByUserId != null && ctx.authorizedManualUsers.contains(req.triggeredByUserId));
            return authorized ? null : buildRejection(
                'REJECTED_UNAUTHORIZED_MANUAL_KILL',
                'CRITICAL',
                'Triggered_By_User_Id__c lacks FinOps_Guard_Emergency_Kill or FinOps_Guard_Admin.'
            );
        }
        FinOps_Budget_Counter__c counter = ctx.countersByBot.get(req.botApiName.trim().toLowerCase());
        return isDurableBreachConfirmed(counter, policy) ? null : buildRejection(
            'REJECTED_UNCONFIRMED_BREACH',
            'CRITICAL',
            'Durable FinOps_Budget_Counter__c does not confirm an active breach.'
        );
    }

    private static Boolean isDurableBreachConfirmed(
        FinOps_Budget_Counter__c counter,
        FinOps_Budget_Policy__mdt policy
    ) {
        if (counter == null) {
            return false;
        }
        if (counter.Is_Tripped__c == true) {
            return true;
        }
        Decimal cap = policy.Daily_Credit_Cap__c;
        return cap != null && cap > 0 && counter.Daily_Credits_Reserved__c != null && counter.Daily_Credits_Reserved__c >= cap;
    }

    private static VerificationResult verifyBotVersionIdentity(
        AgentKillSwitchQueueable.KillSwitchRequest req,
        String botLower,
        VerificationContext ctx
    ) {
        Id activeVersionId = ctx.activeBotVersionsByBot.get(botLower);
        if (activeVersionId == null) {
            return buildRejection(
                'REJECTED_NO_ACTIVE_BOT_VERSION',
                'WARNING',
                'No verified active BotVersion found for ' + req.botApiName + '.'
            );
        }
        if (String.isNotBlank(req.botVersionId) && tryParseId(req.botVersionId) != activeVersionId) {
            return buildRejection(
                'REJECTED_BOT_VERSION_MISMATCH',
                'CRITICAL',
                'Event Bot_Version_Id__c does not match the active BotVersion for ' + req.botApiName + '.'
            );
        }
        VerificationResult ok = new VerificationResult();
        ok.approved = true;
        ok.verifiedVersionId = activeVersionId;
        return ok;
    }

    private static Id tryParseId(String rawId) {
        try {
            return Id.valueOf(rawId.trim());
        } catch (Exception ex) {
            return null;
        }
    }

    private static VerificationResult buildRejection(String code, String severity, String detail) {
        VerificationResult res = new VerificationResult();
        res.approved = false;
        res.rejectionCode = code;
        res.severity = severity;
        res.reason = '[' + code + '] ' + detail;
        return res;
    }
}

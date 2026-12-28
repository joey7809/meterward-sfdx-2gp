/**
 * GOLD-STANDARD FIXTURE: Agentforce Invocable Action protected by Layer 1 Inline Guardrail
 * (<50ms via Provider Free Platform Cache, 0 extra Flex Credits) with read-only USER_MODE query.
 */
public with sharing class SafeCaseLookupAgentAction {
    public class LookupRequest {
        @InvocableVariable(required=true)
        public String caseNumber;
    }

    public class LookupResponse {
        @InvocableVariable
        public String status;
        @InvocableVariable
        public String subject;
        @InvocableVariable
        public Boolean blockedByFinOps;
        @InvocableVariable
        public String message;
    }

    @InvocableMethod(
        label='Safe Guarded Case Lookup'
        description='Read-only Agentforce action wrapped with FinOpsGuardrailService.checkBudget().'
    )
    public static List<LookupResponse> lookupCases(List<LookupRequest> requests) {
        List<LookupResponse> responses = new List<LookupResponse>();
        if (requests == null || requests.isEmpty()) {
            return responses;
        }

        // LAYER 1 INLINE CIRCUIT BREAKER (<50ms, 0 extra Flex Credits)
        FinOpsGuardrailService.GuardrailRequest guardReq = new FinOpsGuardrailService.GuardrailRequest();
        guardReq.botApiName = 'Support_Triage_Agent';
        guardReq.actionCount = requests.size();
        guardReq.estimatedCredits = requests.size() * 2;
        FinOpsGuardrailService.GuardrailResult decision = FinOpsGuardrailService.checkBudget(guardReq);
        if (!decision.allowed) {
            for (LookupRequest ignored : requests) {
                LookupResponse blocked = new LookupResponse();
                blocked.blockedByFinOps = true;
                blocked.message = decision.reason;
                responses.add(blocked);
            }
            return responses;
        }

        Set<String> caseNumbers = new Set<String>();
        for (LookupRequest req : requests) {
            if (String.isNotBlank(req.caseNumber)) {
                caseNumbers.add(req.caseNumber.trim());
            }
        }

        Map<String, Case> byNumber = new Map<String, Case>();
        for (Case c : [
            SELECT Id, CaseNumber, Status, Subject
            FROM Case
            WHERE CaseNumber IN :caseNumbers
            WITH USER_MODE
            LIMIT 200
        ]) {
            byNumber.put(c.CaseNumber, c);
        }

        for (LookupRequest req : requests) {
            Case matched = byNumber.get(req.caseNumber);
            LookupResponse res = new LookupResponse();
            res.blockedByFinOps = false;
            if (matched != null) {
                res.status = matched.Status;
                res.subject = matched.Subject;
                res.message = 'OK';
            } else {
                res.message = 'No matching case found';
            }
            responses.add(res);
        }
        return responses;
    }
}

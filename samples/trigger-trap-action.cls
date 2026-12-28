/**
 * ANTI-PATTERN FIXTURE: Agentforce Invocable Action exposed to the 10x Trigger Trap
 * (2 Flex Credits -> 20 Flex Credits) AND unguarded Queueable chaining without FinOpsGuardrailService.
 */
public with sharing class CaseAutoEscalationAgentAction {
    public class EscalationRequest {
        @InvocableVariable(required=true)
        public Id caseId;
        @InvocableVariable
        public String escalationNote;
    }

    @InvocableMethod(
        label='Escalate Case With AI Enrichment'
        description='Updates Case directly and chains a Queueable AI enrichment job without FinOps Guardrail.'
    )
    public static void escalateCases(List<EscalationRequest> requests) {
        List<Case> casesToUpdate = new List<Case>();
        for (EscalationRequest req : requests) {
            casesToUpdate.add(new Case(
                Id = req.caseId,
                Status = 'Escalated',
                Description = req.escalationNote
            ));
            // ANTI-PATTERN: Async dispatch inside loop with zero guardrail check
            System.enqueueJob(new CaseAiEnrichmentQueueable(req.caseId));
        }
        // ANTI-PATTERN: Direct DML cascades into Record-Triggered Flows -> 10x Flex Credit Trap
        update casesToUpdate;
    }

    public class CaseAiEnrichmentQueueable implements Queueable {
        private final Id caseId;
        public CaseAiEnrichmentQueueable(Id caseId) {
            this.caseId = caseId;
        }
        public void execute(QueueableContext context) {
            // Unbounded self-chaining risk if retry flag stays true
            System.enqueueJob(new CaseAiEnrichmentQueueable(this.caseId));
        }
    }
}

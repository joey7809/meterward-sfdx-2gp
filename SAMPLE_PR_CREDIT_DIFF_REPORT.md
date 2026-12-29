<!-- meterward-finops-credit-diff -->
# Pre-Deploy CI/CD FinOps Credit-Diff Report — [BLOCK] Deployment Halted - High Flex Credit Burn Risk

> **Verdict:** `BLOCK` | **CI Exit Code:** `1` | **Baseline Volume:** 25,000 invocations/month | **Rate Card:** USD 500 / 100,000 Flex Credits (USD 0.005/credit)

## Executive Financial Impact Summary

| Metric | Projected Value | Notes |
| :--- | ---: | :--- |
| **Estimated Monthly Delta (Flex Credits)** | **+7,017,650 credits/mo** | Incremental risk over guarded baseline |
| **Estimated Monthly Cost Delta (USD)** | **+USD 35,088.25/mo** | Block threshold: USD 1,500.00/mo |
| **Annualized Unmitigated Exposure** | **+USD 421,059.00/yr** | Overages billed in arrears (no native SF hard stop) |
| **Sandbox QA Run Projection (1,000 tests)** | **48,000 credits (USD 240.00)** | 16 credits/action — invisible in Salesforce Digital Wallet |
| **Findings Breakdown** | **8 BLOCK / 1 WARN** | 5 Salesforce metadata files scanned |

## File-by-File Credit-Diff Matrix

| Metadata File | Type | Inline Guardrail (`<50ms`) | Monthly Delta Credits | Monthly Delta USD | Status |
| :--- | :--- | :---: | ---: | ---: | :---: |
| `samples/aggressive-datastream.dataStream-meta.xml` | DataStream | `MISSING` | +517,650 | +USD 2,588.25 | **BLOCK** |
| `samples/bad-runaway-flow.flow-meta.xml` | Flow | `MISSING` | +5,000,000 | +USD 25,000.00 | **BLOCK** |
| `samples/prompt-loop-template.promptTemplate-meta.xml` | PromptTemplate | `MISSING` | +250,000 | +USD 1,250.00 | **BLOCK** |
| `samples/safe-wrapped-action.cls` | ApexClass | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `samples/trigger-trap-action.cls` | ApexClass | `MISSING` | +1,250,000 | +USD 6,250.00 | **BLOCK** |

## Detailed Findings & Remediation

### 1. [BLOCK] `RULE-03-AGGRESSIVE-DATASTREAM` — Aggressive Data 360 DataStream Schedule (EVERY_15_MINUTES / FULL_REFRESH)
- **File:** `samples/aggressive-datastream.dataStream-meta.xml` (Line 5, DataStream)
- **Matched Code/XML:** `<refreshFrequency>EVERY_15_MINUTES</refreshFrequency>`
- **Estimated Delta:** +517,650 Flex Credits/month (**+USD 2,588.25/month**)
- **Root Cause:** DataStream executes ~2,880 runs/month using FULL_REFRESH (re-ingesting full dataset every cycle), burning idle Data 360 Flex Credits 24/7 including nights & weekends.
- **Recommended Fix:** Switch <refreshMode> to UPSERT (incremental watermark) and throttle <refreshFrequency> to DAILY or business-hours-only scheduling.

### 2. [BLOCK] `RULE-02-ASYNC-RECURSION-LOOP` — Runaway Flow Loop Invoking Prompt Builder / AI Action
- **File:** `samples/bad-runaway-flow.flow-meta.xml` (Line 18, Flow)
- **Matched Code/XML:** `<loops>`
- **Estimated Delta:** +5,000,000 Flex Credits/month (**+USD 25,000.00/month**)
- **Root Cause:** Flow contains a <loops> element wired to Prompt Builder / Apex AI execution (~25 avg records/run x 20 Flex Credits). Overnight batch or bulk record edits can burn USD 10,000+ in hours.
- **Recommended Fix:** NEVER call generatePromptResponse or AI Apex actions inside a Flow loop. Aggregate records into a single prompt payload and place the FinOpsGuardrailService.checkBudget Invocable Action immediately before the AI step.

### 3. [BLOCK] `RULE-01-TRIGGER-TRAP-10X` — 10x Trigger/Flow Trap in Automated Flow
- **File:** `samples/bad-runaway-flow.flow-meta.xml` (Line 13, Flow)
- **Matched Code/XML:** `<triggerType>RecordAfterSave</triggerType>`
- **Estimated Delta:** +450,000 Flex Credits/month (**+USD 2,250.00/month**)
- **Root Cause:** Flow combines Record-Triggered automation with AI/Apex execution, multiplying metering from 2 Flex Credits (USD 0.01) to 20 Flex Credits (USD 0.10) per triggered action (and lacks <faultConnector> error containment).
- **Recommended Fix:** Add strict Entry Criteria filtering, attach a <faultConnector>, and insert the FinOpsGuardrailService Invocable Action as Element #1 to cap hourly/daily Flex Credit spend.

### 4. [BLOCK] `RULE-04-MISSING-FINOPS-GUARDRAIL` — Flow Missing FinOpsGuardrailService Pre-Execution Check
- **File:** `samples/bad-runaway-flow.flow-meta.xml` (Line 6, Flow)
- **Matched Code/XML:** `<processType>AutoLaunchedFlow</processType>`
- **Estimated Delta:** +250,000 Flex Credits/month (**+USD 1,250.00/month**)
- **Root Cause:** AI/Agent Flow invokes credit-bearing actions without checking FinOpsGuardrailService. Native Digital Wallet alerts cannot pause this Flow mid-flight.
- **Recommended Fix:** Add an Apex Action element calling FinOpsGuardrailService.checkBudget (Subflow: FinOps_Guardrail_Check) and route Decision "Allowed = False" to a graceful fallback screen/response.

### 5. [BLOCK] `RULE-02-ASYNC-RECURSION-LOOP` — PromptTemplate Grounding Invokes Unbounded Flow/Apex or Related List
- **File:** `samples/prompt-loop-template.promptTemplate-meta.xml` (Line 6, PromptTemplate)
- **Matched Code/XML:** `<content>Summarize all open deals and cases for {!$Input:Account.Name} using {!$Flow:Fetch_All_Account_History_Flow} and related cases {!$In`
- **Estimated Delta:** +250,000 Flex Credits/month (**+USD 1,250.00/month**)
- **Root Cause:** Prompt Template invokes dynamic Flow/Apex data providers or unbounded related lists on every prompt render, inflating token payload and risking cascading Data 360 / Flex Credit burn.
- **Recommended Fix:** Cap grounding records (LIMIT 10) inside an Apex provider guarded by FinOpsGuardrailService.checkBudget().

### 6. [WARN] `RULE-04-MISSING-FINOPS-GUARDRAIL` — PromptTemplate Missing FinOpsGuardrail Annotation/Wrapper
- **File:** `samples/prompt-loop-template.promptTemplate-meta.xml` (Line 3, PromptTemplate)
- **Matched Code/XML:** `<masterLabel>Account 360 Unbounded Briefing</masterLabel>`
- **Estimated Delta:** +125,000 Flex Credits/month (**+USD 625.00/month**)
- **Root Cause:** Dynamic Prompt Template does not reference FinOpsGuardrail protection.
- **Recommended Fix:** Route PromptTemplate execution through a guarded Apex/Flow wrapper calling FinOpsGuardrailService.checkBudget().

### 7. [BLOCK] `RULE-01-TRIGGER-TRAP-10X` — 10x Trigger/Flow Credit Trap in @InvocableMethod Agent Action
- **File:** `samples/trigger-trap-action.cls` (Line 29, ApexClass)
- **Matched Code/XML:** `update casesToUpdate;`
- **Estimated Delta:** +450,000 Flex Credits/month (**+USD 2,250.00/month**)
- **Root Cause:** Invocable Agentforce action executes DML/EventBus directly, escalating metering from simple action (2 Flex Credits / USD 0.01) to cascading Flow/Trigger automation (20 Flex Credits / USD 0.10 per invocation = 10x burn).
- **Recommended Fix:** Gate DML/cascade behind FinOpsGuardrailService.checkBudget(req) using GuardrailRequest (botApiName, actionUnits = requests.size()) and aggregate writes asynchronously via bulkified handlers.

### 8. [BLOCK] `RULE-02-ASYNC-RECURSION-LOOP` — Unbounded Async Fan-Out / Queueable Chaining Risk
- **File:** `samples/trigger-trap-action.cls` (Line 26, ApexClass)
- **Matched Code/XML:** `System.enqueueJob(new CaseAiEnrichmentQueueable(req.caseId));`
- **Estimated Delta:** +1,250,000 Flex Credits/month (**+USD 6,250.00/month**)
- **Root Cause:** Async execution (System.enqueueJob) can spawn runaway execution cascades outside Digital Wallet's hours-long alerting latency, burning thousands of Flex Credits before human intervention.
- **Recommended Fix:** Enforce a max recursion depth counter AND invoke FinOpsGuardrailService.checkBudget(req) (GuardrailRequest with botApiName & actionUnits) at the start of execute(QueueableContext) so Layer 1 halts runaway chains in <50ms at 0 extra Flex Credits.

### 9. [BLOCK] `RULE-04-MISSING-FINOPS-GUARDRAIL` — Missing Inline FinOpsGuardrailService.checkBudget() Wrapper
- **File:** `samples/trigger-trap-action.cls` (Line 13, ApexClass)
- **Matched Code/XML:** `@InvocableMethod(`
- **Estimated Delta:** +250,000 Flex Credits/month (**+USD 1,250.00/month**)
- **Root Cause:** Credit-consuming Apex entry point lacks Layer 1 inline guardrail protection. Without checkBudget(), Salesforce Digital Wallet will NOT stop execution at 100% and will bill overages in arrears.
- **Recommended Fix:** Add at method entry: FinOpsGuardrailService.GuardrailRequest req = new FinOpsGuardrailService.GuardrailRequest(); req.botApiName = 'Bot_Api_Name'; req.actionUnits = requests.size(); FinOpsGuardrailService.GuardrailDecision decision = FinOpsGuardrailService.checkBudget(req); if (!decision.allowed) { return blockedResponse; }

---
_Generated locally by **MeterWard FinOps Guard Pre-Deploy CI/CD Credit-Diff Estimator** (Zero-Egress Static Analysis — 0 bytes sent to external APIs)._

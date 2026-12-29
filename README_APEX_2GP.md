# MeterWard FinOps Guard Core — Salesforce 2GP On-Platform Apex Package (v2 Anti-Sherlocking)

**100% On-Platform • Zero-Egress • Zero-ECA • Zero Data Kit Dependency • API v65.0**

MeterWard FinOps Guard Core is a pure Platform Second-Generation Managed Package (2GP, namespace placeholder `fgd`) that delivers sub-50ms inline Agentforce credit guardrails, automated Layer 2 bot deactivation, zero-credit Data 360 / Digital Wallet forensic telemetry, monthly CFO chargeback modeling (Flex Credits vs Profile Pricing vs AELA), and tamper-evident invoice dispute auditing — without sending a single byte outside the customer's Salesforce org.

---

## 1. Architectural Pillars (Anti-Sherlocking v2)

| Layer | Latency | Extra Flex Credits | Core Component(s) | Purpose |
| :--- | :--- | :--- | :--- | :--- |
| **Layer 1: Inline Guardrail** | **<50 ms** | **0** | `FinOpsGuardrailService` (`checkBudget`, `evaluateGuardrail`) + `local.FinOpsGuard` (3 MB Provider Free Org Cache) + `FinOps_Circuit_State__c` fallback | Stops runaway loops, hourly spikes, and 10x Flow/Trigger cascades inline before Flex Credits burn. |
| **Layer 2: Automated Kill Switch** | **~1–3 s** | **0** | `FinOps_Circuit_Trip__e` (`PublishImmediately`) → `FinOpsCircuitTripTrigger` → `AgentKillSwitchQueueable` → `IBotActivationGateway` (`ConnectApi.BotVersionActivation`) | Deactivates runaway `BotVersion` (`InActive`) in an isolated transaction (zero `MIXED_DML_OPERATION`), verifying native `Manage Bots` permission. |
| **Layer 3: Forensic Audit & CFO FinOps** | **Daily / On-Demand** | **0** | `DigitalWalletTelemetryService` (`ISqlQueryGateway` + `sfsqlquery` + `computeConsumption`), `CfoChargebackQueueable`, `InvoiceDisputeAuditService` | Reconciles `TenantEnrichedUsageEvent__dll` against Order Form rates, detects CXI/Data 360 double-billing and billing regressions, allocates USD cost by Cost Center, and exports FOCUS 1.0 / NetSuite / SAP CSV. |

### Zero-Egress & Zero-ECA Security Guarantee
- **0 Remote Site Settings** (`remoteSiteSettings/` absent)
- **0 Named Credentials / External Credentials** (`namedCredentials/` absent)
- **0 External Client Apps / Connected Apps** (`extlClntApp*` absent)
- **0 Data Kit Packaging Dependencies** (pure Platform 2GP; installs cleanly on Day 1 even in orgs without Data 360 provisioned, automatically lighting up DLO reconciliation when `TenantEnrichedUsageEvent__dll` is mapped)
- **0 External HTTP Callouts** across the entire Apex codebase (`Http` / `HttpRequest` / `WebServiceCallout` never referenced)

---

## 2. Package Metadata Inventory

### Configuration & State
- **Platform Cache Partition (`cachePartitions/FinOpsGuard.cachePartition-meta.xml`):** 3 MB Provider Free AppExchange Org Cache (`local.FinOpsGuard`).
- **Custom Metadata Types (0 SOQL reads via `getAll()`):**
  - `FinOps_Budget_Policy__mdt`: `Daily_Credit_Cap__c`, `Hourly_Action_Cap__c`, `Target_Bot_Api_Name__c`, `Department_Cost_Center__c`, `Auto_Kill_Enabled__c`, `Action_Mode__c` (`MONITOR_ONLY`, `SOFT_THROTTLE`, `HARD_STOP`, `HARD_STOP_AND_KILL`), `Is_Active__c`, `Monthly_Budget_USD__c`, `Warning_Threshold_Pct__c`.
  - `Flex_Credit_Rate_Card__mdt`: `Action_Type__c`, `Credits_Per_Unit__c`, `Unit_Price_USD__c`, `Trigger_Multiplier__c`, `Is_Sandbox_Rate__c`, `Effective_Date__c`.
  - Includes 3 seeded budget policies and 5 rate cards calibrated to official 2026 Salesforce pricing (USD 500 per 100,000 Flex Credits = USD 0.005/credit; 20 credits = USD 0.10/action; 30 credits = USD 0.15/voice turn; 16 credits = USD 0.08/sandbox action; 10x Flow/Trigger cascade multiplier).
- **Hierarchy Custom Setting (`FinOps_Circuit_State__c`):** `Is_Tripped__c`, `Tripped_Reason__c`, `Tripped_At__c`, `Hourly_Counter_Snapshot__c`, `Last_Bot_Version_Id__c`, `Daily_Credits_Snapshot__c`, `Active_Bot_Api_Name__c`. Application-cached zero-SOQL fallback if Platform Cache evicts or is unallocated.
- **High-Volume Platform Events (`PublishImmediately`):**
  - `FinOps_Usage_Pulse__e`: lock-free asynchronous telemetry batching (eliminates `UNABLE_TO_LOCK_ROW`).
  - `FinOps_Circuit_Trip__e`: survives caller rollbacks and isolates Layer 2 deactivation (eliminates `MIXED_DML_OPERATION`).
- **Custom Objects (`sharingModel = Private`):**
  - `FinOps_Audit_Log__c` (`FAL-{0000000}`)
  - `FinOps_Chargeback_Snapshot__c` (`FCS-{0000000}`, external id `Focus_Export_Key__c`)
  - `FinOps_Invoice_Discrepancy__c` (`FID-{0000000}`, tamper-evident SHA-256 `Evidence_Hash__c`)
- **Security & Access:**
  - `FinOps_Guard_Emergency_Kill` Custom Permission
  - `FinOps_Guard_Admin` Permission Set (operational CRUD without `ModifyAllRecords` / `ViewAllRecords`)
  - `FinOps_Guard_Auditor` Permission Set (strict read-only CFO / InfoSec audit profile)

---

## 3. Apex Class & Trigger Map

| Component | Layer / Role | Security Posture |
| :--- | :--- | :--- |
| `FinOpsGuardrailService.cls` | Layer 1 Inline SDK (`checkBudget`, `checkBudgetBulk`) & Flow Subflow Wrapper (`@InvocableMethod evaluateGuardrail`) | `with sharing`, 0 SOQL hot path, `Security.stripInaccessible`, `AccessLevel.USER_MODE` |
| `FinOpsCircuitTripTrigger.trigger` + `FinOpsCircuitTripTriggerHandler.cls` | Deduplicates `FinOps_Circuit_Trip__e` events and enqueues 1 `AgentKillSwitchQueueable` per batch | `with sharing`, governor-guarded `Limits.getQueueableJobs()` |
| `FinOpsUsagePulseTrigger.trigger` + `FinOpsUsagePulseTriggerHandler.cls` | Aggregates high-volume `FinOps_Usage_Pulse__e` pulses into lock-free `FinOps_Audit_Log__c` summaries | `with sharing`, single bulk DML with `Security.stripInaccessible` + `AccessLevel.USER_MODE` |
| `AgentKillSwitchQueueable.cls` | Layer 2 BotVersion deactivation (`~1–3s`) with `Manage Bots` check and clean fallback audit | `with sharing`, injectable `IBotActivationGateway`, zero DML in loops |
| `IBotActivationGateway.cls` / `BotActivationResult.cls` / `ConnectApiBotActivationGateway.cls` | Mockable gateway wrapping `ConnectApi.BotVersionActivation.updateVersionStatus(..., InActive, null)` | `with sharing`, `Database.queryWithBinds(..., AccessLevel.USER_MODE)` |
| `ISqlQueryGateway.cls` / `DefaultSqlQueryGateway.cls` | Injectable on-platform SQL (`sfsqlquery`) and Digital Wallet (`computeConsumption`) adapter | `with sharing`, read-only `TenantEnrichedUsageEvent__dll` allowlist, strict anti-SQLi validation |
| `DigitalWalletTelemetryService.cls` | Layer 3 DLO telemetry reader, Digital Wallet card parser, and burn-rate / 10x cascade anomaly detector | `with sharing`, ISO Date binding + regex identifier guard |
| `CfoChargebackQueueable.cls` | Monthly USD allocation by Cost Center/BU, 4-model Contract Optimizer, OWASP-safe FOCUS 1.0 CSV export | `with sharing`, `WITH USER_MODE`, `Security.stripInaccessible`, formula-injection neutralization |
| `InvoiceDisputeAuditService.cls` | Reconciles DLO telemetry vs Order Form (CXI double-billing, billing regression, 10x overcharge, sandbox-as-prod) + SHA-256 Dispute Pack | `with sharing`, `WITH USER_MODE`, `Security.stripInaccessible`, SHA-256 integrity hashes |
| `FinOpsCommandController.cls` | 9 `@AuraEnabled` endpoints for `finOpsCommandCenter`, `agentCircuitBreakerCard`, `cfoChargebackMatrix`, `invoiceDisputeAuditor` | `with sharing`, `WITH USER_MODE`, `Security.stripInaccessible`, sanitized `AuraHandledException` |

---

## 4. Developer Integration Examples

### A. Apex SDK Guardrail (Pre-Deploy CI/CD Verified)
```apex
FinOpsGuardrailService.GuardrailRequest req = new FinOpsGuardrailService.GuardrailRequest();
req.botApiName = 'Agentforce_Service_Agent';
req.botVersionId = activeBotVersionId;
req.actionType = 'SIMPLE_TOPIC_FLOW';
req.actionUnits = 1;
req.triggersFlowOrApex = true; // Enforces 10x cascade credit accounting

FinOpsGuardrailService.GuardrailDecision decision = FinOpsGuardrailService.checkBudget(req);
if (!decision.allowed) {
    return decision.fallbackMessage;
}
```

### B. Flow / Agentforce Subflow Wrapper
Add the **Apex Action** `FinOps Guardrail: Check Agent Budget` (`FinOpsGuardrailService.evaluateGuardrail`) as the first element of any Agentforce Topic Action Flow. Branch on `{!GuardrailDecision.allowed} == true`; when `false`, return `{!GuardrailDecision.fallbackMessage}` without invoking downstream Prompt Builder or Data 360 calls.

---

## 5. Deployment, Testing & 2GP Packaging Commands

```bash
# 1. Create a 2GP Developer Scratch Org with Platform Cache enabled
sf org create scratch -f config/project-scratch-def.json -a MeterWard-dev -d -y 30

# 2. Deploy source metadata and Apex classes
# Note: In unmanaged scratch/Dev Edition testing before AppExchange certification,
# if Partner Cache is not enabled on the test org, temporarily switch allocatedPartnerCapacity=0
# and allocatedTrialCapacity=3 inside cachePartitions/FinOpsGuard.cachePartition-meta.xml.
sf project deploy start -o MeterWard-dev

# 3. Assign the FinOps Guard Admin permission set
sf org assign permset -n FinOps_Guard_Admin -o MeterWard-dev

# 4. Run full Apex test suite with code coverage (>90% real coverage)
sf apex run test -n FinOpsGuardrailServiceTest,AgentKillSwitchQueueableTest,DigitalWalletTelemetryServiceTest,CfoChargebackAndAuditTest -r human -c -o MeterWard-dev

# 5. Run Salesforce Code Analyzer v5 (USD 0/month local & CI Security Review gate)
sf code-analyzer run --rule-selector AppExchange --rule-selector Recommended:Security --rule-selector sfge --output-file code-analyzer-report.html

# 6. Create 2GP Managed Package Version (requires Dev Hub + namespace 'fgd' linked)
sf package version create -p "MeterWard FinOps Guard Core" -x -c --wait 20
```

---

## 6. LWC Controller Contract Alignment (`FinOpsCommandController`)

All 7 primary LWC endpoints (plus 2 operational helpers) return namespace-safe camelCase DTOs so Lightning Web Components work identically in unmanaged dev orgs and namespaced `fgd__` 2GP subscriber orgs:
1. `getCommandCenterSummary(String timeframe)` (`@AuraEnabled(cacheable=true)`)
2. `getAgentCircuitCards()` (`@AuraEnabled(cacheable=true)`)
3. `triggerEmergencyKillSwitch(String botApiName, String botVersionId, String reason)` (`@AuraEnabled`)
4. `resetCircuitBreaker(String botApiName, String justification)` (`@AuraEnabled`)
5. `getChargebackMatrix(String billingPeriod)` (`@AuraEnabled(cacheable=true)`)
6. `getInvoiceDiscrepancies(String invoicePeriod)` (`@AuraEnabled(cacheable=true)`)
7. `generateDisputeEvidencePacket(List<Id> discrepancyIds, String orderFormRef)` (`@AuraEnabled`)
8. `exportChargebackCsv(String billingPeriod)` (`@AuraEnabled(cacheable=true)`)
9. `runChargebackNow(String billingPeriod)` (`@AuraEnabled`)

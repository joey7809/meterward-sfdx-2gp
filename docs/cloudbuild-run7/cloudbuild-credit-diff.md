<!-- meterward-finops-credit-diff -->
# Pre-Deploy CI/CD FinOps Credit-Diff Report — [PASS] Safe to Deploy

> **Verdict:** `PASS` | **CI Exit Code:** `0` | **Baseline Volume:** 25,000 invocations/month | **Rate Card:** USD 500 / 100,000 Flex Credits (USD 0.005/credit)

## Executive Financial Impact Summary

| Metric | Projected Value | Notes |
| :--- | ---: | :--- |
| **Estimated Monthly Delta (Flex Credits)** | **+0 credits/mo** | Incremental risk over guarded baseline |
| **Estimated Monthly Cost Delta (USD)** | **+USD 0.00/mo** | Block threshold: USD 1,500.00/mo |
| **Annualized Unmitigated Exposure** | **+USD 0.00/yr** | Overages billed in arrears (no native SF hard stop) |
| **Sandbox QA Run Projection (1,000 tests)** | **0 credits (USD 0.00)** | 16 credits/action — invisible in Salesforce Digital Wallet |
| **Findings Breakdown** | **0 BLOCK / 0 WARN** | 46 Salesforce metadata files scanned |

## File-by-File Credit-Diff Matrix

| Metadata File | Type | Inline Guardrail (`<50ms`) | Monthly Delta Credits | Monthly Delta USD | Status |
| :--- | :--- | :---: | ---: | ---: | :---: |
| `force-app/main/default/classes/AgentKillSwitchHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/AgentKillSwitchQueueable.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/AgentKillSwitchQueueableTest.cls` | ApexClass (Test) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/BotActivationResult.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/CfoChargebackAndAuditTest.cls` | ApexClass (Test) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/CfoChargebackModelHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/CfoChargebackQueueable.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/CfoChargebackRollupHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/ConnectApiBotActivationGateway.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/DefaultSqlQueryGateway.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/DigitalWalletTelemetryHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/DigitalWalletTelemetryService.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/DigitalWalletTelemetryServiceTest.cls` | ApexClass (Test) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsAlertDeliveryHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsAlertDispatcher.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsAnomalyWatchdogScheduler.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsCircuitTripTriggerHandler.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsCommandAuditHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsCommandCircuitHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsCommandController.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsCommandFinanceHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsCommandSummaryHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsGuardrailCacheHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsGuardrailControlHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsGuardrailDecisionHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsGuardrailEvaluator.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsGuardrailPolicyHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsGuardrailRuntimeHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsGuardrailService.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsGuardrailServiceTest.cls` | ApexClass (Test) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsPostInstallHandler.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsStorageRetentionBatch.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsStorageRetentionScheduler.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsStorageRetentionTest.cls` | ApexClass (Test) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsTestDataFactory.cls` | ApexClass (Test) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsUsagePulseTriggerHandler.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsV25AddonsTest.cls` | ApexClass (Test) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/FinOpsWatchdogHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/IBotActivationGateway.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/ISqlQueryGateway.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/InvoiceDisputeAuditHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/InvoiceDisputeAuditService.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/classes/InvoiceDisputeEvidenceHelper.cls` | ApexClass (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/flows/MeterWard_Budget_Check_Subflow.flow-meta.xml` | Flow | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/triggers/FinOpsCircuitTripTrigger.trigger` | ApexTrigger (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |
| `force-app/main/default/triggers/FinOpsUsagePulseTrigger.trigger` | ApexTrigger (FinOps Core) | `PROTECTED` | 0 | USD 0.00 | **PASS** |

## Detailed Findings

All scanned metadata files passed FinOps Credit-Diff checks with zero unmitigated Flex Credit explosion risks.
---
_Generated locally by **MeterWard FinOps Guard Pre-Deploy CI/CD Credit-Diff Estimator** (Zero-Egress Static Analysis — 0 bytes sent to external APIs)._

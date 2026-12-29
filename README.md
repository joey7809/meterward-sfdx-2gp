# MeterWard FinOps Guard v2.4.0 (Salesforce 2GP — API v65.0)

**Independent Salesforce Agentforce & Data 360 FinOps Firewall, Storage-Safe Telemetry Engine, Pre-Deploy CI/CD Credit-Diff Gate & 60-Second Zero-Egress Leak Scanner**  
*Built by **MeterWard**, a division of **Clock & Comet Studio LLC** (Puerto Rico / US LLC).*

**Live Interactive Simulator (No Org Login, Zero-Egress `connect-src 'none'`):** [https://joey7809.github.io/meterward-simulator/](https://joey7809.github.io/meterward-simulator/)

---

## Core v2.4.0 Capabilities

- **100 % Native On-Platform Zero-Egress & BYO-DAST Exemption:** Zero Remote Site Settings, zero outbound Named/External Credentials, zero External Client Apps, and zero outbound HTTP callouts (`connect-src 'none'`). All telemetry stays strictly inside your Salesforce Trust Boundary, qualifying for **full BYO-DAST exemption** in Salesforce AppExchange Security Review.
- **Native 1-Click Lightning App (`MeterWard_FinOps`) & SLDS 2 / Cosmos UI:** Launches directly from the Salesforce 9-dot App Launcher into the pre-assembled **`FinOps Command Center`** Lightning App Page (`c:finOpsCommandCenter`, `c:cfoChargebackMatrix`, `c:invoiceDisputeAuditor`) — styled to **SLDS 2 / Cosmos Light** by default with full **Cosmos Dark** support and zero manual App Builder assembly.
- **Interactive Executive & Admin Controls (v2.4.0):**
  - **What-If Budget Forecaster & Safe Cap Preview:** Model `1.0x`, `1.5x`, `2.0x`, and `3.0x` traffic growth, estimated Digital Wallet runway, and overages prevented before arming hard caps (0 extra SOQL, 0 extra Flex Credits).
  - **15-Minute FinOps Readiness Checklist (`4/4 READY`):** Live self-check verifying Zero-Egress boundary, safe policy posture, 3-layer circuit health, and automated storage retention.
  - **Guided 4-Step Setup Modal:** Built-in interactive walkthrough with 1-click copy for the zero-credit `FinOpsGuardrailService.checkBudget()` Apex SDK snippet.
  - **1-Click Copy Executive Brief:** Exports a clean Markdown telemetry digest ready for Slack, Microsoft Teams, or CFO email updates.
- **Safe-by-Default Operational Posture:** All shipped `FinOps_Budget_Policy__mdt` templates deploy in **`MONITOR_ONLY` (Observe & Alert Only)** with `Auto_Kill_Enabled__c = false` and support **`Is_Allowlisted__c`** critical-workflow exemptions.
- **Honest 3-Layer Circuit-Breaker & Winter '27 Rate Card:**
  - *Layer 1 (`<50 ms`, 0 extra Flex Credits):* Inline Apex/Flow wrapper backed by Provider Free Platform Cache (`local.FinOpsGuard`) with `FinOps_Circuit_State__c` fallback.
  - *Layer 2 (`~1–3 s` async):* `FinOps_Circuit_Trip__e` -> `AgentKillSwitchQueueable` -> `ConnectApi.BotVersionActivation` (`InActive`), eliminating `MIXED_DML_OPERATION` and `UNABLE_TO_LOCK_ROW`.
  - *Layer 3 (Daily 0-credit forensic audit):* Reconciles `TenantEnrichedUsageEvent__dll` and `computeConsumption` against Order Form rates, detects Sandbox-to-Production leaks via zero-SOQL `DomainParser` (`16` cr/action standard, `24` cr/action voice alongside Production `20`/`30` cr and Data 360 multipliers `60`/`75,000`/`250,000` cr/1M), exports OWASP-safe FOCUS/NetSuite/SAP CSVs, and builds SHA-256 Invoice Dispute Evidence Packs.
- **2 KB/Record Salesforce Data Storage Protection:** `FinOpsStorageRetentionBatch` + `FinOpsStorageRetentionScheduler` prune `INFO`/`WARN` telemetry after `30` days (retaining `CRITICAL` governance logs `365` days) and immediately invoke `Database.emptyRecycleBin()` to prevent Recycle Bin bloat.
- **Least-Privilege RBAC (3 Permission Sets, `Private` OWD):** `FinOps_Guard_Admin` (zero `ModifyAllRecords`), `FinOps_Guard_Auditor` (strictly read-only CFO/InfoSec), and `FinOps_Guard_Runtime_User` (read-only metadata + publish-only Platform Events).

---

## Repository Layout

- `force-app/main/default/applications/`, `tabs/`, `flexipages/` — 1-click **`MeterWard_FinOps`** Lightning App, `FinOps_Command_Center` Custom Tab, and pre-built App Page.
- `force-app/main/default/classes/` — Layer 1 Inline Guardrail (`<50 ms`, 0 extra Flex Credits), Layer 2 Autonomous Kill-Switch (`~1–3 s`), Layer 3 Forensic Telemetry & Invoice Auditor, CFO Chargeback Queueable, Storage Retention Batch/Scheduler (`FinOpsStorageRetentionBatch`, `FinOpsStorageRetentionScheduler`), and Apex Unit Tests.
- `force-app/main/default/lwc/` — 4 SLDS 2 / Cosmos Lightning Web Components (`finOpsCommandCenter`, `agentCircuitBreakerCard`, `cfoChargebackMatrix`, `invoiceDisputeAuditor`) + Jest suites.
- `scripts/sf-credit-leak-scanner.mjs` — Open-source MIT 60-second Zero-Egress credit leak scanner (generates offline executive HTML + JSON reports).
- `scripts/cicd-credit-diff.mjs` — Zero-Egress Pre-Deploy GitHub / Cloud Build / GitLab / Gearset / Copado PR Credit-Diff Gate (`PASS` / `WARN` / `BLOCK`).
- `scripts/static-security-audit.mjs` & `scripts/test-cli-tools.mjs` — Automated AppExchange Security Review pre-flight & CLI test harness.
- `scripts/deploy-and-verify-org.ps1` — 1-click free Salesforce Developer Edition org deploy & live Apex test runner.
- `CHECKMARX_FALSE_POSITIVE_GUIDE.md` *(also mirrored in `docs/CHECKMARX_FALSE_POSITIVE_GUIDE.md`)* — Complete Partner Security Portal submission guide including honest `FP-01` through `FP-07` justifications (covering all 11 PMD `ProtectSensitiveData` naming heuristics on Flex Credit & SHA-256 fields).
- `docs/` — Enterprise Customer, InfoSec, Legal & Verification Documentation:
  - `docs/INSTALL_GUIDE_15MIN.md` — 15-Minute Production Installation & `PlatformEventSubscriberConfig` Guide
  - `docs/TRUST_CENTER_ZERO_EGRESS.md` *(and `docs/TRUST_CENTER_ZERO_EGRESS_ONEPAGER.md`)* — InfoSec Zero-Egress Trust Center, BYO-DAST Exemption & Pre-Answered SIG-Lite Packet
  - `docs/LEGAL_TERMS_AND_ZERO_EGRESS_PRIVACY.md` — Legal Terms, Zero-Egress Privacy Policy & Liability Boundary (Clock & Comet Studio LLC, Puerto Rico / US LLC)
  - `docs/CHECKMARX_FALSE_POSITIVE_GUIDE.md` — Checkmarx SAST & Code Analyzer v5 False-Positive Evidence Guide (`FP-01`–`FP-07`)
  - `docs/CLOUD_BUILD_VERIFICATION_EVIDENCE_v2.4.md` *(plus historical `v2.3` & `v2.2`)* — Live Google Cloud Build & Salesforce Code Analyzer v5 Zero-Defect Evidence (`9c6826f9`, 0 SFGE, 0 SLDS 2, 0 Sev-1/2/4, 99.36 % Jest)
  - `docs/TRIPLE_VERIFICATION_QA_REPORT_v2.1.md` — Historical Red-Team (33/33 Remediated) & Triple Verification QA Report
- `cloudbuild.yaml` — USD 0/month Google Cloud Build pipeline executing security pre-flight, ESLint, SLDS 2 linter, Jest coverage, CLI regression, and official **Salesforce Code Analyzer v5 (PMD + SFGE + AppExchange)** gates in the cloud.

---

## Local Verification Commands (USD 0)

```bash
npm install
npm run security:audit
npm run lint
npm run lint:slds
npm run test:unit:coverage
npm run test:cli
```

## Google Cloud Build CI/CD Verification (USD 0/mo Free Tier — 2,500 min/mo)

```powershell
gcloud builds submit . --config=cloudbuild.yaml --project=clock-and-comet-android-qa --region=global
```

## Live Salesforce Developer Edition Deploy (1-Click, USD 0)

```powershell
.\scripts\deploy-and-verify-org.ps1 -OrgAlias meterward-dev -ScheduleRetention
```

---

*Independent Software Notice: **MeterWard** / **MeterWard FinOps Guard** is an independent B2B software product created by **Clock & Comet Studio LLC** (Puerto Rico / US LLC). Salesforce, AppExchange, Agentforce, Data 360, Data Cloud, Digital Wallet, Lightning, Apex, Einstein, and MuleSoft are trademarks of Salesforce, Inc. MeterWard is not affiliated with, sponsored by, or endorsed by Salesforce, Inc.*

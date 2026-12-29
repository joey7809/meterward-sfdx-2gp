# MeterWard FinOps Guard v2.5.0 (Salesforce 2GP — API v65.0)

**Independent Salesforce Agentforce & Data 360 FinOps Firewall, Zero-Touch 15-Min Watchdog, Native Bell/Email Alerts, Prebuilt Subflow, Pre-Deploy CI/CD Credit-Diff Gate & 60-Second Zero-Egress Leak Scanner**  
*Built by **MeterWard**, a division of **Clock & Comet Studio LLC** (Puerto Rico / US LLC).*

**Live Interactive Simulator (No Org Login, Zero-Egress `connect-src 'none'`):** [https://joey7809.github.io/meterward-simulator/](https://joey7809.github.io/meterward-simulator/)

---

## Core v2.5.0 Capabilities

- **100 % Native On-Platform Zero-Egress & Full BYO-DAST Exemption:** Zero Remote Site Settings, zero outbound Named/External Credentials, zero External Client Apps, and **zero outbound HTTP callouts** (`connect-src 'none'`). Even real-time v2.5.0 alerting (`FinOpsAlertDispatcher`) and the 15-minute Watchdog (`FinOpsAnomalyWatchdogScheduler`) run strictly inside your Salesforce Hyperforce Trust Boundary — preserving **full BYO-DAST exemption** in Salesforce AppExchange Security Review.
- **3-Minute Zero-Touch Setup (`FinOpsPostInstallHandler` + `MeterWard_Budget_Check_Subflow`):**
  - **`FinOpsPostInstallHandler` (`global with sharing implements InstallHandler`):** Automatically initializes safe Observe-Only `FinOps_Circuit_State__c` org defaults (`Is_Tripped__c = false`) and idempotently schedules nightly Recycle-Bin-free Data Storage retention on fresh install (fail-soft so restricted orgs never fail installation).
  - **`MeterWard_Budget_Check_Subflow` (Prebuilt Autolaunched Flow, API v65.0):** Drag-and-drop Flow wrapper over `@InvocableMethod FinOpsGuardrailService.evaluateGuardrail` (`botApiName`, `botVersionId`, `actionType`, `actionUnits`, `triggersFlowOrApex`, `correlationId` -> `allowed`, `decision`, `reason`, `fallbackMessage`, `estimatedCredits`, `estimatedCostUsd`, `circuitTripped`) — zero Apex required for sub-50 ms, 0-extra-credit Flow protection.
- **Zero-Touch 15-Minute Anomaly Watchdog (`FinOpsAnomalyWatchdogScheduler`):**
  - Protects even **unwrapped Flows, Prompt Templates, and Agents** that never called Layer 1 `checkBudget()`.
  - Runs quarterly (`MeterWard_Watchdog_00`, `_15`, `_30`, `_45`) or on-demand (`executeWatchdogScan()`), querying `DigitalWalletTelemetryService.detectBurnRateAnomalies(...)` across all active agents and evaluating `FinOps_Budget_Policy__mdt`:
    - In **`MONITOR_ONLY`** or when **`Is_Allowlisted__c = true`**: never halts the agent; dispatches native Zero-Egress alerts and logs `FinOps_Audit_Log__c`.
    - In **`HARD_STOP_AND_KILL`** (non-allowlisted): publishes `FinOps_Circuit_Trip__e`, automatically engaging Layer 2 `AgentKillSwitchQueueable` and dispatching native alerts.
- **Native Zero-Egress Salesforce Bell & Email Alerts (`FinOpsAlertDispatcher` + `MeterWard_FinOps_Alert`):**
  - Dispatches native desktop/mobile Salesforce Bell notifications (`Messaging.CustomNotification` via `MeterWard_FinOps_Alert`) and optional `Messaging.SingleEmailMessage` to `FinOps_Guard_Admin` recipients — deduplicated per bot per transaction, with **0 external webhooks and 0 HTTP callouts**.
- **Native 1-Click Lightning App (`MeterWard_FinOps`) & SLDS 2 / Cosmos UI:** Launches directly from the Salesforce 9-dot App Launcher into **`FinOps Command Center`** (`c:finOpsCommandCenter`, `c:cfoChargebackMatrix`, `c:invoiceDisputeAuditor`) in **SLDS 2 / Cosmos Light** (default) and **Cosmos Dark**, with zero manual App Builder assembly:
  - **1-Click Watchdog Controls:** Admin buttons (**Run Watchdog Scan** & **Enable 15m Watchdog**) wired to `FinOpsCommandController.runWatchdogScanNow()` and `scheduleWatchdogNow()`.
  - **3-Minute FinOps Readiness Checklist (`5/5 READY`):** Live self-check verifying Zero-Egress boundary, safe `MONITOR_ONLY` posture, 3-layer circuit health, automated storage retention, and **Zero-Touch 15-Min Watchdog & Native Alerts** (`FinOpsAlertDispatcher.isNotificationTypeAvailable()`).
  - **What-If Budget Forecaster, Guided 3-Minute Setup Modal & 1-Click Copy Executive Brief:** Model `1.0x`–`3.0x` growth scenarios (0 extra SOQL/credits), copy prebuilt Subflow / Apex snippets, and export Markdown digests for Slack, Teams, or CFO email.
- **Safe-by-Default Operational Posture:** All shipped `FinOps_Budget_Policy__mdt` templates deploy in **`MONITOR_ONLY` (Observe & Alert Only)** with `Auto_Kill_Enabled__c = false` and support **`Is_Allowlisted__c`** critical-workflow exemptions.
- **Honest 3-Layer Circuit-Breaker & Winter '27 Rate Card:**
  - *Layer 1 (`<50 ms`, 0 extra Flex Credits):* Inline Apex/Flow wrapper (`FinOpsGuardrailService` / `MeterWard_Budget_Check_Subflow`) backed by Provider Free Platform Cache (`local.FinOpsGuard`) with `FinOps_Circuit_State__c` fallback.
  - *Layer 2 (`~1–3 s` async):* `FinOps_Circuit_Trip__e` -> `AgentKillSwitchQueueable` -> `ConnectApi.BotVersionActivation` (`InActive`) + native `FinOpsAlertDispatcher.notifyTrips(...)`, eliminating `MIXED_DML_OPERATION` and `UNABLE_TO_LOCK_ROW`.
  - *Layer 3 (15-Min Watchdog + Daily 0-credit forensic audit):* Reconciles `TenantEnrichedUsageEvent__dll` and `computeConsumption` against Order Form rates, detects Sandbox-to-Production leaks via zero-SOQL `DomainParser` (`16` cr/action standard, `24` cr/action voice alongside Production `20`/`30` cr and Data 360 multipliers `60`/`75,000`/`250,000` cr/1M), exports OWASP-safe FOCUS/NetSuite/SAP CSVs, and builds SHA-256 Invoice Dispute Evidence Packs.
- **2 KB/Record Salesforce Data Storage Protection:** `FinOpsStorageRetentionBatch` + `FinOpsStorageRetentionScheduler` prune `INFO`/`WARN` telemetry after `30` days (retaining `CRITICAL` governance logs `365` days) and immediately invoke `Database.emptyRecycleBin()`.
- **Least-Privilege RBAC (3 Permission Sets, `Private` OWD):** `FinOps_Guard_Admin` (zero `ModifyAllRecords`), `FinOps_Guard_Auditor` (strictly read-only CFO/InfoSec), and `FinOps_Guard_Runtime_User` (read-only metadata + publish-only Platform Events).

---

## Repository Layout

- `force-app/main/default/applications/`, `tabs/`, `flexipages/` — 1-click **`MeterWard_FinOps`** Lightning App, `FinOps_Command_Center` Custom Tab, and pre-built App Page.
- `force-app/main/default/flows/` — Prebuilt drag-and-drop **`MeterWard_Budget_Check_Subflow`** Autolaunched Flow (API v65.0).
- `force-app/main/default/notificationtypes/` — Native **`MeterWard_FinOps_Alert`** `CustomNotificationType` (desktop + mobile Bell alerts, Zero-Egress).
- `force-app/main/default/classes/` — Layer 1 Inline Guardrail (`<50 ms`, 0 extra Flex Credits), Layer 2 Autonomous Kill-Switch (`~1–3 s`), Native Zero-Egress Alert Dispatcher (`FinOpsAlertDispatcher`), 15-Min Zero-Touch Watchdog (`FinOpsAnomalyWatchdogScheduler`), Post-Install Handler (`FinOpsPostInstallHandler`), Layer 3 Forensic Telemetry & Invoice Auditor, CFO Chargeback Queueable, Storage Retention Batch/Scheduler, and full Apex Unit Tests (`FinOpsV25AddonsTest`, etc.).
- `force-app/main/default/lwc/` — 4 SLDS 2 / Cosmos Lightning Web Components (`finOpsCommandCenter`, `agentCircuitBreakerCard`, `cfoChargebackMatrix`, `invoiceDisputeAuditor`) + Jest suites (`>= 99%` statements).
- `scripts/sf-credit-leak-scanner.mjs` — Open-source MIT 60-second Zero-Egress credit leak scanner (generates offline executive HTML + JSON reports).
- `scripts/cicd-credit-diff.mjs` — Zero-Egress Pre-Deploy GitHub / Cloud Build / GitLab / Gearset / Copado PR Credit-Diff Gate (`PASS` / `WARN` / `BLOCK`).
- `scripts/static-security-audit.mjs` & `scripts/test-cli-tools.mjs` — Automated AppExchange Security Review pre-flight & CLI test harness.
- `scripts/deploy-and-verify-org.ps1` — 1-click free Salesforce Developer Edition org deploy, live Apex test runner, nightly retention & 15-min Watchdog scheduler.
- `CHECKMARX_FALSE_POSITIVE_GUIDE.md` *(also mirrored in `docs/CHECKMARX_FALSE_POSITIVE_GUIDE.md`)* — Complete Partner Security Portal submission guide including honest `FP-01` through `FP-08` justifications (covering v2.5.0 native alerting, `InstallHandler`, and all 11 PMD `ProtectSensitiveData` naming heuristics).
- `docs/` — Enterprise Customer, InfoSec, Legal & Verification Documentation:
  - `docs/INSTALL_GUIDE_15MIN.md` — 3-to-15-Minute Production Installation, Prebuilt Subflow, 15-Min Watchdog & `PlatformEventSubscriberConfig` Guide
  - `docs/TRUST_CENTER_ZERO_EGRESS.md` *(and `docs/TRUST_CENTER_ZERO_EGRESS_ONEPAGER.md`)* — InfoSec Zero-Egress Trust Center, BYO-DAST Exemption & Pre-Answered SIG-Lite Packet
  - `docs/LEGAL_TERMS_AND_ZERO_EGRESS_PRIVACY.md` — Legal Terms, Zero-Egress Privacy Policy & Liability Boundary (Clock & Comet Studio LLC, Puerto Rico / US LLC)
  - `docs/CHECKMARX_FALSE_POSITIVE_GUIDE.md` — Checkmarx SAST & Code Analyzer v5 False-Positive Evidence Guide (`FP-01`–`FP-08`)
  - `docs/CLOUD_BUILD_VERIFICATION_EVIDENCE_v2.5.md` *(plus historical `v2.4`, `v2.3` & `v2.2`)* — Google Cloud Build & Salesforce Code Analyzer v5 Zero-Defect Evidence (`900cce2e`, `0` SFGE, `0` SLDS 2, `0` Sev-1/2, `99.39 %` Jest)
  - `docs/TRIPLE_VERIFICATION_QA_REPORT_v2.1.md` — Historical Red-Team (33/33 Remediated) & Triple Verification QA Report
- `cloudbuild.yaml` — USD 0/month Google Cloud Build pipeline executing security pre-flight, ESLint, SLDS 2 linter, Jest coverage, CLI regression, and official **Salesforce Code Analyzer v5 (PMD + SFGE + Flow + AppExchange)** gates in the cloud.

---

## Local Verification Commands (USD 0)

```bash
npm install
npm run security:audit
npm run lint
npm run lint:slds
npm run test:unit:coverage
npm run test:cli
npm run finops:diff
```

## Google Cloud Build CI/CD Verification (USD 0/mo Free Tier — 2,500 min/mo)

```powershell
gcloud builds submit . --config=cloudbuild.yaml --project=clock-and-comet-android-qa --region=global
```

## Live Salesforce Developer Edition Deploy (1-Click, USD 0)

```powershell
.\scripts\deploy-and-verify-org.ps1 -OrgAlias meterward-dev -ScheduleRetention -ScheduleWatchdog
```

---

*Independent Software Notice: **MeterWard** / **MeterWard FinOps Guard** is an independent B2B software product created by **Clock & Comet Studio LLC** (Puerto Rico / US LLC). Salesforce, AppExchange, Agentforce, Data 360, Data Cloud, Digital Wallet, Lightning, Apex, Einstein, and MuleSoft are trademarks of Salesforce, Inc. MeterWard is not affiliated with, sponsored by, or endorsed by Salesforce, Inc.*

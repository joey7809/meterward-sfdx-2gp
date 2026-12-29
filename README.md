# MeterWard FinOps Guard v2.5.1-rc1 (Salesforce 2GP Source Candidate — API v65.0)

**Independent Salesforce Agentforce & Data 360 FinOps Governance, Observe-Only Guardrail Framework, Scheduled Anomaly Watchdog, Pre-Deploy CI/CD Credit-Diff Estimator & Billing Variance Review Toolkit**  
*Built by **MeterWard**, a B2B software division of **Clock & Comet Studio LLC** (Commonwealth of Puerto Rico, United States).*

**Interactive Browser Simulator (Illustrative Demo — No Org Login, CSP `connect-src 'none'`):** [https://joey7809.github.io/meterward-simulator/](https://joey7809.github.io/meterward-simulator/)

> **Release Candidate & Verification Status (`v2.5.1-rc1`):**
> - **AppExchange Security Review, Checkmarx SAST, and DAST Scope:** **PENDING** formal Salesforce Partner Security Portal review. This package has **not** passed AppExchange Security Review and is **not** authorized for commercial Production distribution via AppExchange.
> - **Live Salesforce Org Validation:** Live 2GP package creation (`04t`), subscriber-org Apex compilation/test coverage, `TenantEnrichedUsageEvent__dll` / `computeConsumption` schema reconciliation, and live Lightning Experience rendering are **PENDING** execution against an authorized Salesforce org (`Apex coverage: PENDING_LIVE_ORG`).
> - **Static & Local JS Verification Baseline (Cloud Build Run #7):** `0` Sev-1/Sev-2 Code Analyzer v5 findings (`42` Sev-3/Sev-4 notices documented individually), `0` SLDS 2 lint errors, `0` ESLint errors, and LWC JavaScript Jest coverage of **`99.39%` statements / `97.62%` branches / `100%` functions / `99.83%` lines** (JavaScript only — not Apex coverage).

---

## Core `v2.5.1-rc1` Architecture & Honest Scope

- **On-Platform Core with Explicit Operational Data Perimeter (`MW-21`):**
  - **Packaged Apex / Flow / LWC Core (`force-app/`):** Contains **0 outbound HTTP callouts** (`Http`, `HttpRequest`, `HttpResponse`, `WebServiceCallout`, `fetch()`, `XMLHttpRequest`), **0 Remote Site Settings**, **0 outbound Named or External Credentials**, **0 CSP Trusted Sites**, **0 External Client Apps**, and **0 vendor-hosted runtime backends**.
  - **Separate Operational Destinations (Explicitly Documented):** While no Apex/LWC callout sends data to a MeterWard server, operational outputs can traverse separate customer-controlled channels: (1) Salesforce native email (`Messaging.SingleEmailMessage`) and mobile/desktop push notifications (`Messaging.CustomNotification`) delivered via Salesforce relays; (2) user-initiated browser exports (CSV, JSON, Markdown, Print-to-PDF); (3) local developer CLI and CI/CD runners (`sf-credit-leak-scanner.mjs`, `cicd-credit-diff.mjs`, and authenticated `sf` CLI sessions); (4) static web-server access logs on GitHub Pages for the public simulator; and (5) future voluntary support tickets or commercial billing communications with Clock & Comet Studio LLC. See `docs/TRUST_CENTER_ZERO_EGRESS.md`.
  - **Security Review & DAST Scope:** Because the packaged core contains zero external APIs or off-platform backends, external-endpoint DAST may not apply to the on-platform package core; however, final DAST scope and Security Review disposition remain subject to Salesforce Partner Security Portal determination.
- **15–30 Minutes Guided Setup (`FinOpsPostInstallHandler` + `MeterWard_Budget_Check_Subflow`):**
  - **`FinOpsPostInstallHandler` (`implements InstallHandler`):** Designed to initialize safe Observe-Only `FinOps_Circuit_State__c` org defaults (`Is_Tripped__c = false`) and idempotently schedule nightly Recycle-Bin-free Data Storage retention on fresh install.
  - **Manual Admin Steps Required:** Assigning least-privilege Permission Sets, configuring Private OWD Sharing Rules for Auditors, binding `PlatformEventSubscriberConfig` to an authorized FinOps Integration User (so Platform Event triggers do not execute as `Automated Process`), calibrating `FinOps_Budget_Policy__mdt` records in `MONITOR_ONLY`, optionally scheduling the 15-minute Watchdog, and wiring `MeterWard_Budget_Check_Subflow` or Apex calls into target workflows. See `docs/INSTALL_GUIDE_15MIN.md`.
  - **`MeterWard_Budget_Check_Subflow` (Autolaunched Flow, API v65.0):** Declarative Flow wrapper over `@InvocableMethod FinOpsGuardrailService.evaluateGuardrail` designed to keep Observe-Only failures non-blocking while passing structured inputs and outputs.
- **Scheduled 15-Minute Anomaly Watchdog (`FinOpsAnomalyWatchdogScheduler`):**
  - Schedules quarterly cron jobs (`MeterWard_Watchdog_00`, `_15`, `_30`, `_45`) or on-demand scans (`executeWatchdogScan()`) against `DigitalWalletTelemetryService` and `FinOps_Budget_Policy__mdt`.
  - **Latency Honesty:** "15 minutes" describes the Apex cron cadence, **not** guaranteed detection latency. Upstream Salesforce Digital Wallet / Data 360 usage pipelines can lag by hours; Watchdog evaluation reflects telemetry freshness reported by Salesforce and suspends automated enforcement when upstream telemetry is unavailable or stale.
  - In **`MONITOR_ONLY`** or when **`Is_Allowlisted__c = true`**, the Watchdog logs audit rows and dispatches native alerts without deactivating agents.
- **Native On-Platform Bell & Email Alerts (`FinOpsAlertDispatcher` + `MeterWard_FinOps_Alert`):**
  - Uses Salesforce's native `Messaging.CustomNotification` (`MeterWard_FinOps_Alert`) and optional `Messaging.SingleEmailMessage` to `FinOps_Guard_Admin` recipients with minimized operational payloads (no CRM PII or prompts). Delivery requires a properly configured `PlatformEventSubscriberConfig` integration user and must be verified inside the subscriber org.
- **Lightning App (`MeterWard_FinOps`) & SLDS 2 / Cosmos UI:**
  - Pre-assembled Lightning App Page (`FinOps_Command_Center`) bundling operational, chargeback, and variance-review Lightning Web Components (`finOpsCommandCenter`, `agentCircuitBreakerCard`, `cfoChargebackMatrix`, `invoiceDisputeAuditor`) styled with SLDS 2 tokens (Cosmos Light & Dark compatible; live Lightning rendering pending org verification).
- **Safe-by-Default Operational Posture:**
  - All shipped `FinOps_Budget_Policy__mdt` templates deploy in **`MONITOR_ONLY` (Observe & Alert Only)** with `Auto_Kill_Enabled__c = false` and support **`Is_Allowlisted__c`** critical-workflow exemptions. Automated enforcement should remain disabled until concurrent budget reservations, org telemetry schemas, and recovery runbooks are verified in an isolated Sandbox.
- **3-Layer Governance Architecture & Rate-Card Honesty:**
  - *Layer 1 (Inline Guardrail):* Apex/Flow wrapper (`FinOpsGuardrailService` / `MeterWard_Budget_Check_Subflow`) using Platform Cache (`local.FinOpsGuard`) with durable fallback state. Designed to avoid invoking metered Agentforce LLM actions on the check path; actual end-to-end transaction latency (p50/p95/p99 across warm, cold, and fallback paths) and org metering impact require live-org benchmarking.
  - *Layer 2 (Asynchronous Deactivation Path):* `FinOps_Circuit_Trip__e` -> `AgentKillSwitchQueueable` -> `ConnectApi.BotVersionActivation` (`InActive`) + native `FinOpsAlertDispatcher`. End-to-end time from trip to confirmed `BotVersion` deactivation depends on org async queue depth and requires live-org measurement. Does **not** cancel already-queued Data 360 transforms.
  - *Layer 3 (Telemetry Reconciliation, Estimated Cost Allocation & Invoice Variance Review):* Queries `TenantEnrichedUsageEvent__dll` and `computeConsumption` (exact DLO column mapping and multi-card payloads subject to live-org verification in licensed editions), exports OWASP-escaped **Estimated Cost Allocation CSVs** (draft FOCUS-inspired layout — formal FOCUS 1.0 compliance and ERP import reconciliation pending target-system validation), and generates **Potential Discrepancy Review Packs** ("possible variance pending human & contractual reconciliation"; SHA-256 digest verifies field-set integrity, not source invoice authenticity).
  - *Sandbox Metering Context:* Salesforce's published pay-as-you-go Flex Credit rate cards include Sandbox usage alongside Production (e.g., list examples of `16` cr/action standard and `24` cr/action voice in Sandbox vs. `20`/`30` cr in Production at illustrative list pricing of USD 500 per 100,000 credits). While Production Digital Wallet can report Data Cloud usage across environments, Digital Wallet availability and actions inside Sandbox orgs differ from Production; customers must verify contract terms, included credits, and effective marginal rates on their own Salesforce Order Form.
- **Salesforce Data Storage Retention (`2 KB/Record`):**
  - `FinOpsStorageRetentionBatch` + `FinOpsStorageRetentionScheduler` prune aged `INFO`/`WARN` telemetry (respecting accounting close and active dispute holds so billing-period evidence is not prematurely purged) and invoke `Database.emptyRecycleBin()`.
- **Least-Privilege RBAC (3 Permission Sets, `Private` OWD):**
  - `FinOps_Guard_Admin` (zero `ModifyAllRecords` / `ViewAllRecords`), `FinOps_Guard_Auditor` (read-only), and `FinOps_Guard_Runtime_User` (least-privilege runtime telemetry/read access).

---

## Licensing Separation (MIT CLI Utilities vs. Commercial 2GP Package)

- **MIT Open-Source Local CLI & Read-Only Scripts:** `scripts/sf-credit-leak-scanner.mjs`, `scripts/cicd-credit-diff.mjs`, and `scripts/FinOpsLeakInspector.apex` are distributed under the standalone MIT license in `LICENSE-MIT-CLI.txt`.
- **Commercial 2GP Managed Package Source (`force-app/`):** Proprietary source candidate owned by **Clock & Comet Studio LLC** (pending AppExchange Security Review and commercial licensing via mutually executed MSA/Order Form).

---

## Repository Layout

- `force-app/main/default/applications/`, `tabs/`, `flexipages/` — **`MeterWard_FinOps`** Lightning App, `FinOps_Command_Center` Custom Tab, and App Page.
- `force-app/main/default/flows/` — **`MeterWard_Budget_Check_Subflow`** Autolaunched Flow (API v65.0).
- `force-app/main/default/notificationtypes/` — Native **`MeterWard_FinOps_Alert`** `CustomNotificationType` (desktop + mobile Salesforce Bell notifications).
- `force-app/main/default/classes/` — Layer 1 Inline Guardrail, Layer 2 Asynchronous Kill-Switch, Native Alert Dispatcher (`FinOpsAlertDispatcher`), 15-Min Scheduled Watchdog (`FinOpsAnomalyWatchdogScheduler`), Post-Install Handler (`FinOpsPostInstallHandler`), Layer 3 Telemetry & Variance Review Services, Chargeback Queueable, Storage Retention Batch/Scheduler, and Apex Unit Tests (`Apex coverage: PENDING_LIVE_ORG`).
- `force-app/main/default/lwc/` — 4 SLDS 2 Lightning Web Components (`finOpsCommandCenter`, `agentCircuitBreakerCard`, `cfoChargebackMatrix`, `invoiceDisputeAuditor`) + Jest suites (`99.39%` JS statements in Run #7).
- `scripts/sf-credit-leak-scanner.mjs` — MIT local read-only metadata risk scanner (returns explicit "no evidence / insufficient data" state on empty directories without fabricating dollar losses).
- `scripts/cicd-credit-diff.mjs` — MIT local Pre-Deploy CI/CD Credit-Diff estimator (`ADVISORY` / `WARN` / `BLOCK`; supports before/after snapshot diffs including deletions and cost reductions).
- `scripts/static-security-audit.mjs` & `scripts/test-cli-tools.mjs` — Automated static pre-flight checks and CLI test harness.
- `scripts/deploy-and-verify-org.ps1` — Developer Edition / Sandbox deployment and verification helper script.
- `LICENSE-MIT-CLI.txt` — Standalone MIT license covering the open-source CLI utilities.
- `CHECKMARX_FALSE_POSITIVE_GUIDE.md` *(mirrored in `docs/CHECKMARX_FALSE_POSITIVE_GUIDE.md`)* — Partner Security Portal preparation guide documenting `FP-01` through `FP-08` and transparent accounting of all 42 Run #7 Code Analyzer notices.
- `docs/` — Architecture, Setup, Security Perimeter, Legal, and Verification Documentation:
  - `docs/INSTALL_GUIDE_15MIN.md` — 15–30-Minute Guided Installation, Permission Sets, `PlatformEventSubscriberConfig`, Watchdog & Subflow Setup Guide
  - `docs/TRUST_CENTER_ZERO_EGRESS.md` *(and `docs/TRUST_CENTER_ZERO_EGRESS_ONEPAGER.md`)* — InfoSec Data-Perimeter Architecture Brief & Pre-Answered SIG-Lite Technical Notes
  - `docs/LEGAL_TERMS_AND_ZERO_EGRESS_PRIVACY.md` — Legal Terms, Operational Data-Flow Policy & Liability Boundary (Clock & Comet Studio LLC, Puerto Rico / US LLC)
  - `docs/CHECKMARX_FALSE_POSITIVE_GUIDE.md` — Checkmarx SAST & Code Analyzer v5 Evidence & False-Positive Guide (`FP-01`–`FP-08`)
  - `docs/CLOUD_BUILD_VERIFICATION_EVIDENCE_v2.5.md` *(historical `v2.5.0` Run #7 baseline on `main`; `v2.5.1-rc1` candidate CI evidence on `fix/mw-audit-remediation` is archived separately in Cloud Build / private verification records, and live-org Apex execution remains `PENDING_LIVE_ORG`)*
- `cloudbuild.yaml` — Google Cloud Build CI pipeline (free tier up to 2,500 build-minutes/month) running static audit, ESLint, SLDS 2 linter, LWC Jest coverage, CLI tests, and Salesforce Code Analyzer v5.

---

## Local Verification Commands (USD 0)

```bash
npm ci
npm run security:audit
npm run lint
npm run lint:slds
npm run test:unit:coverage
npm run test:cli
npm run finops:diff
```

## Google Cloud Build CI/CD Verification (Free Tier)

```powershell
gcloud builds submit . --config=cloudbuild.yaml --project=clock-and-comet-android-qa --region=global
```

## Live Salesforce Developer Edition / Sandbox Dry-Run & Deploy

```powershell
.\scripts\deploy-and-verify-org.ps1 -OrgAlias meterward-dev -ScheduleRetention -ScheduleWatchdog
```

---

*Independent Software Notice: **MeterWard** / **MeterWard FinOps Guard** is an independent B2B software product created by **Clock & Comet Studio LLC** (Commonwealth of Puerto Rico, United States). Salesforce, AppExchange, Agentforce, Data 360, Data Cloud, Digital Wallet, Lightning, Apex, Einstein, and MuleSoft are trademarks of Salesforce, Inc. MeterWard is not affiliated with, sponsored by, or endorsed by Salesforce, Inc.*

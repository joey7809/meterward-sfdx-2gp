# MeterWard FinOps Guard v2.5.1-rc1 — 15–30-Minute Guided Setup & Sandbox Validation Guide

**Product:** MeterWard FinOps Guard `v2.5.1-rc1` (Salesforce 2GP Source Candidate — API v65.0, Namespace `fgd`)  
**Provider:** MeterWard, a division of **Clock & Comet Studio LLC** (Commonwealth of Puerto Rico, United States)  
**Interactive Browser Walkthrough (Illustrative Demo — No Org Login):** [https://joey7809.github.io/meterward-simulator/](https://joey7809.github.io/meterward-simulator/)

> **Pre-Production Notice:** AppExchange Security Review, Checkmarx SAST review, and DAST scoping remain **PENDING** Salesforce Partner Security Portal review. Install `v2.5.1-rc1` strictly in an isolated **Developer Edition or Sandbox org** in **`MONITOR_ONLY`** mode first. Do not enable automated deactivation (`HARD_STOP_AND_KILL`) until telemetry reconciliation, concurrent reservations, notification delivery, and recovery procedures have been verified in your target org.

---

## Prerequisites & Realistic Timeline (15–30 Minutes Guided Setup)

- Salesforce Sandbox, Developer Edition, Enterprise, Performance, or Unlimited org (API v65.0+). Note that Digital Wallet `computeConsumption` and Data 360 `TenantEnrichedUsageEvent__dll` require licensed editions/features; Developer Edition orgs without Data 360 / Digital Wallet will report telemetry as unavailable rather than measured zero.
- Salesforce CLI (`@salesforce/cli`) for source/2GP beta deployment.
- **Data Perimeter Note (`MW-21`):** The packaged Apex/Flow/LWC core contains **0 outbound HTTP callouts**, **0 Remote Site Settings**, **0 outbound Named Credentials**, and **0 External Client Apps**. Native Salesforce notifications (`Messaging.CustomNotification`, `Messaging.SingleEmailMessage`), user-initiated CSV/JSON/Markdown exports, and local CLI/CI runners use their own customer-controlled destinations (see `docs/TRUST_CENTER_ZERO_EGRESS.md`).
- **Setup Scope:** `FinOpsPostInstallHandler` automates initial org defaults and nightly storage retention scheduling on fresh 2GP installs; **15–30 minutes of guided Salesforce Administrator configuration** is still required to assign Permission Sets, configure Private OWD Sharing Rules, bind `PlatformEventSubscriberConfig`, calibrate policies, optionally schedule the 15-minute Watchdog, and wire inline Flows/Apex.

---

## Step 1 — Install Package & Verify Post-Install Defaults (Minutes 0–5)

Install the `v2.5.1-rc1` 2GP Beta into a Sandbox for **Admins Only** — or deploy source to an isolated Developer Edition / Sandbox org:

```powershell
.\scripts\deploy-and-verify-org.ps1 -OrgAlias meterward-sandbox -ScheduleRetention -ScheduleWatchdog
```

**What `FinOpsPostInstallHandler` automates on fresh 2GP install (when registered via `postInstallScript`):**
1. Initializes safe Observe-Only `FinOps_Circuit_State__c` org defaults (`Is_Tripped__c = false`) using `Security.stripInaccessible` and `AccessLevel.USER_MODE`.
2. Idempotently schedules the nightly Recycle-Bin-free storage retention job (`MeterWard_Nightly_Storage_Retention`) and records explicit status if permissions or org limits caused partial/degraded setup.
3. All shipped `FinOps_Budget_Policy__mdt` records deploy strictly in **`MONITOR_ONLY`** mode (`Auto_Kill_Enabled__c = false`).
4. **Admin Verification Required:** Open **Setup -> Scheduled Jobs** and **Setup -> Custom Settings -> `FinOps_Circuit_State__c`** to verify that defaults and scheduled jobs actually initialized (do not assume silent success on restricted orgs).

---

## Step 2 — Assign Least-Privilege Permission Sets & Private OWD Sharing (Minutes 5–12)

MeterWard enforces `Private` OWD and `WITH USER_MODE` CRUD/FLS across three separated Permission Sets (zero `ModifyAllRecords` or `ViewAllRecords`):

- Assign **`FinOps_Guard_Admin`** to Salesforce Architects / FinOps Administrators (grants `MeterWard_FinOps` app access, policy/circuit operations, Native Alert recipient eligibility, 15-Min Watchdog scheduling, Storage Retention Purge, and Chargeback execution).
- Assign **`FinOps_Guard_Auditor`** to Finance / InfoSec stakeholders (read-only access to dashboards, Estimated Cost Allocation CSV exports, and Potential Discrepancy Review Packs).
- Assign **`FinOps_Guard_Runtime_User`** to Agentforce / Einstein Bot / Flow integration users invoking Layer 1 guardrails (read-only metadata/setting access + telemetry pulse publishing; separated from privileged deactivation authority under `MW-06`).
- For optional Layer 2 autonomous Bot deactivation (`ConnectApi.BotVersionActivation`), verify the designated FinOps Integration/Admin user holds the required Salesforce **`Manage Bots`** / Einstein Bots permissions in your org edition and test deactivation + manual reactivation in Sandbox first.
- **Private OWD Auditor Visibility:** Because `FinOps_Audit_Log__c`, `FinOps_Chargeback_Snapshot__c`, and `FinOps_Invoice_Discrepancy__c` ship with `Private` OWD, create Read-Only Owner-Based or Criteria-Based Sharing Rules sharing records owned by the FinOps Integration User with your `FinOps Auditors` Public Group.

---

## Step 3 — Configure `PlatformEventSubscriberConfig` (CRITICAL — Minutes 12–17)

By default, Salesforce executes Platform Event triggers as the `Automated Process` user, which lacks custom Permission Sets (`FinOps_Guard_Admin`), lacks `Manage Bots`, and **cannot send emails via `Messaging.SingleEmailMessage` from a Platform Event trigger**.

1. Provision or designate a dedicated FinOps Integration User holding **`FinOps_Guard_Admin`** (plus **`Manage Bots`** only if Layer 2 deactivation is being evaluated in Sandbox).
2. Configure `PlatformEventSubscriberConfig` (via Tooling API or **Setup -> Platform Events**) binding both **`FinOpsUsagePulseTrigger`** and **`FinOpsCircuitTripTrigger`** to that dedicated integration user (`batchSize = 200`).
3. Verify end-to-end alert delivery (Salesforce Bell notification + internal email) using a controlled Sandbox test event and confirm actual receipt by a `FinOps_Guard_Admin` user.

---

## Step 4 — Calibrate Policies, Platform Cache, Optional Watchdog & Subflow (Minutes 17–25)

1. **Provision Platform Cache Capacity:** Confirm Platform Cache allocation for the packaged partition (`FinOpsGuard`) under **Setup -> Platform Cache** and verify whether cache reads/writes succeed or fall back to durable org storage (`MW-09`).
2. **Verify `Target_Bot_Api_Name__c` Alignment (`MW-23`):** Navigate to **Setup -> Custom Metadata Types -> `FinOps_Budget_Policy__mdt` -> Manage Records**. Confirm that the `Target_Bot_Api_Name__c` value (e.g., `Agentforce_Service_Agent`) matches the exact `botApiName` passed by your Flow or Apex caller — do **not** pass the metadata record `DeveloperName` (e.g., `Service_Agent_Production`) unless they are identical.
3. **Keep `MONITOR_ONLY` Active During Baseline Calibration:** Retain **`Action_Mode__c = MONITOR_ONLY`** (`Auto_Kill_Enabled__c = false`) during your initial Sandbox and Production observation window, and mark critical checkout, clinical, or SLA-bound agents with **`Is_Allowlisted__c = true`**.
4. **Optional — Schedule the 15-Minute Anomaly Watchdog (`FinOpsAnomalyWatchdogScheduler`):**
   - Open **`MeterWard FinOps`** from the App Launcher and click **`Enable 15m Watchdog`** (or run `FinOpsAnomalyWatchdogScheduler.scheduleEvery15Minutes();` in Anonymous Apex).
   - **Important Timing Expectation:** The Watchdog runs on a 15-minute cron schedule (`:00`, `:15`, `:30`, `:45`), **not** a guaranteed 15-minute end-to-end detection SLA. Upstream Salesforce Digital Wallet / Data 360 usage feeds can lag by hours; when upstream telemetry is unavailable, stale, or returns an error, the Watchdog records an unknown/degraded telemetry state and suspends automated enforcement.
   - Note that Layer 2 `BotVersion` deactivation applies only to supported Bot/Agent versions and does **not** terminate already-running Data 360 transforms.
5. **Optional — Wire `MeterWard_Budget_Check_Subflow` into a Sandbox Flow:**
   - Open your Flow in **Flow Builder** -> add a **Subflow** element -> select **`MeterWard_Budget_Check_Subflow`**.
   - Pass `botApiName` (matching `Target_Bot_Api_Name__c`), `botVersionId`, `actionType`, `actionUnits`, `triggersFlowOrApex`, and `correlationId`.
   - Measure full end-to-end transaction latency (p50/p95/p99 across cold cache, warm cache, and fallback paths) inside your Sandbox before relying on inline guardrails in Production.
6. **Confirm Retention Window Alignment with Finance Close (`MW-18`):** Review the scheduled `FinOpsStorageRetentionBatch` window so `INFO`/`WARN` telemetry is never purged before monthly financial close or while an invoice variance review is open.

---

## Step 5 — Launch `MeterWard FinOps` & Configure Advisory Pre-Deploy CI/CD Gate (Minutes 25–30)

1. Open the Salesforce **App Launcher (9-dot waffle)** and open **`MeterWard FinOps`** (`FinOps_Command_Center`).
2. Inspect the **Readiness Checklist** — verify live checks for Platform Cache availability, `PlatformEventSubscriberConfig` identity, Watchdog cron last/next run timestamps, upstream telemetry freshness, and verified alert delivery (items without live verification remain marked **Unverified**).
3. Add the MIT local CLI estimator in **advisory mode first** to your CI/CD pipeline (GitHub Actions, GitLab CI, Google Cloud Build, Azure DevOps, Gearset, or Copado), supplying your own contractual rate card and observed volumes:
   ```bash
   node scripts/cicd-credit-diff.mjs --git-diff origin/main --mode advisory
   ```
   Move from advisory warnings to blocking PR checks only after calibrating false-positive rates against your repository's actual Flows, Prompt Templates, and Data Streams.

---

## Related Documentation

- **InfoSec Data-Perimeter Architecture Brief & SIG-Lite Notes:** `docs/TRUST_CENTER_ZERO_EGRESS.md`
- **AppExchange Checkmarx / Code Analyzer v5 Preparation Guide (`FP-01`–`FP-08`):** `docs/CHECKMARX_FALSE_POSITIVE_GUIDE.md`
- **Legal Terms, Data-Flow Policy & Liability Boundary:** `docs/LEGAL_TERMS_AND_ZERO_EGRESS_PRIVACY.md`

---

*MeterWard FinOps Guard is an independent software product by **Clock & Comet Studio LLC** (Commonwealth of Puerto Rico, United States) and is not affiliated with, sponsored by, or endorsed by Salesforce, Inc.*

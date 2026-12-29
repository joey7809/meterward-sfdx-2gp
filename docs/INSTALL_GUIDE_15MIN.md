# MeterWard FinOps Guard v2.5.0 — 3-to-15-Minute Production Installation Guide

**Product:** MeterWard FinOps Guard `v2.5.0` (Pure-Platform Salesforce 2GP — API v65.0, Namespace `fgd`)  
**Provider:** MeterWard, a division of **Clock & Comet Studio LLC** (Puerto Rico / US LLC)  
**Interactive Browser Walkthrough (No Org Login):** [https://joey7809.github.io/meterward-simulator/](https://joey7809.github.io/meterward-simulator/)

---

## Prerequisites

- Salesforce Enterprise, Performance, Unlimited, or Developer Edition org (API v65.0+)
- Salesforce CLI (`@salesforce/cli`) for source/2GP installation, or AppExchange Managed Package install link
- **Zero-Egress Ready:** Zero external servers, zero firewall rules, zero Remote Site Settings, zero outbound Named Credentials, zero External Client Apps, and **0 outbound HTTP callouts** (even v2.5.0 native Bell/Email alerts and the 15-minute Watchdog run 100% on-platform, qualifying for full AppExchange BYO-DAST exemption; see `docs/TRUST_CENTER_ZERO_EGRESS.md`)

---

## Step 1 — 3-Minute Zero-Touch Install (`FinOpsPostInstallHandler`) (Minutes 0–3)

Install the MeterWard `v2.5.0` 2GP Managed Package for **Admins Only** first — or run the 1-click deploy script from your SFDX repository:

```powershell
.\scripts\deploy-and-verify-org.ps1 -OrgAlias meterward-prod -ScheduleRetention -ScheduleWatchdog
```

**What `FinOpsPostInstallHandler` automates on fresh 2GP install (0 manual clicks):**
1. Initializes safe Observe-Only `FinOps_Circuit_State__c` org defaults (`Is_Tripped__c = false`) via `Security.stripInaccessible` / `AccessLevel.USER_MODE`.
2. Idempotently schedules the nightly Recycle-Bin-free storage retention job (`MeterWard_Nightly_Storage_Retention`, 30-day `INFO`/`WARN` purge, 365-day `CRITICAL` audit preservation) in a fail-soft block so restricted orgs never experience install errors.
3. All shipped `FinOps_Budget_Policy__mdt` templates deploy strictly in **`MONITOR_ONLY`** mode (`Auto_Kill_Enabled__c = false`), so installation never interrupts live agents or Flows.

---

## Step 2 — Assign Least-Privilege Permission Sets & Sharing (Minutes 3–6)

MeterWard enforces `Private` OWD and `WITH USER_MODE` CRUD/FLS across three cleanly separated Permission Sets (zero `ModifyAllRecords` or `ViewAllRecords`):

- Assign **`FinOps_Guard_Admin`** to Salesforce Architects / FinOps Administrators (grants `MeterWard_FinOps` app access, Circuit-Breaker management, Native Alert recipient eligibility, 15-Min Watchdog controls, Storage Retention Purge, and Chargeback execution).
- Assign **`FinOps_Guard_Auditor`** to CFO / Finance / InfoSec stakeholders (strictly read-only access to `MeterWard_FinOps`, KPI dashboards, What-If Forecaster, CSV exports, and SHA-256 Forensic Dispute Packets).
- Assign **`FinOps_Guard_Runtime_User`** to Agentforce / Einstein Bot / Flow integration users invoking `FinOpsGuardrailService` or `MeterWard_Budget_Check_Subflow` at runtime (strictly read-only metadata/setting access + publish-only access to `FinOps_Usage_Pulse__e` and `FinOps_Circuit_Trip__e` — zero write access to Audit Logs or Circuit State).
- For Layer 2 autonomous Bot deactivation (`ConnectApi.BotVersionActivation`), ensure the designated FinOps Integration/Admin user also holds Salesforce's native **`Manage Bots`** permission.
- **Private OWD Auditor Visibility:** Because all three custom objects ship with `Private` OWD, create a Read-Only Owner-Based or Criteria-Based Sharing Rule sharing `FinOps_Audit_Log__c`, `FinOps_Chargeback_Snapshot__c`, and `FinOps_Invoice_Discrepancy__c` records owned by the FinOps Integration User with your `FinOps Auditors` Public Group.

---

## Step 2b — Configure `PlatformEventSubscriberConfig` (CRITICAL — Do Not Run Triggers as `Automated Process`)

By default, Salesforce executes Platform Event triggers as the `Automated Process` user, which lacks custom Permission Sets (`FinOps_Guard_Admin`) and `Manage Bots`, causing `USER_MODE` DML, native alert recipient resolution, and Layer 2 kill-switch actions to fail closed.

1. Create or choose a dedicated FinOps Integration User holding **`FinOps_Guard_Admin`** + **`Manage Bots`**.
2. Deploy or configure `PlatformEventSubscriberConfig` (via Tooling API or **Setup -> Platform Events**) binding both **`FinOpsUsagePulseTrigger`** and **`FinOpsCircuitTripTrigger`** to that dedicated FinOps Integration User (`batchSize = 200`).

---

## Step 3 — Activate Zero-Touch 15-Min Watchdog & Verify Native Alerts (Minutes 6–9)

MeterWard `v2.5.0` protects **every active agent in your org — even unwrapped Flows and Prompt Templates that never called Layer 1 `checkBudget()`** — through two native Zero-Egress engines:

1. **Enable the 15-Minute Watchdog (`FinOpsAnomalyWatchdogScheduler`):**
   - **Option A (1-Click UI):** Open **`MeterWard FinOps`** from the App Launcher and click **`Enable 15m Watchdog`** (or click **`Run Watchdog Scan`** for an immediate manual scan).
   - **Option B (Deploy Script / Anonymous Apex):** Pass `-ScheduleWatchdog` to `deploy-and-verify-org.ps1` or run once in Anonymous Apex:
     ```apex
     FinOpsAnomalyWatchdogScheduler.scheduleEvery15Minutes();
     ```
   - This idempotently schedules 4 quarterly cron jobs (`MeterWard_Watchdog_00`, `_15`, `_30`, `_45`) — or call `FinOpsAnomalyWatchdogScheduler.scheduleHourly()` for hourly checks.
   - **Safe Enforcement Logic:** In `MONITOR_ONLY` mode or when `Is_Allowlisted__c = true`, the Watchdog **never stops the agent** — it logs an audit row and sends a native Bell/Email alert. When armed in `HARD_STOP_AND_KILL` (non-allowlisted), it publishes `FinOps_Circuit_Trip__e` to trigger Layer 2 deactivation automatically.
2. **Verify Native Bell & Email Alerts (`FinOpsAlertDispatcher` + `MeterWard_FinOps_Alert`):**
   - Confirm **`MeterWard_FinOps_Alert`** is active under **Setup -> Notification Builder -> Custom Notifications** (desktop + mobile enabled).
   - Every user assigned `FinOps_Guard_Admin` automatically receives deduplicated Salesforce Bell notifications (and optional internal Salesforce email via `Messaging.SingleEmailMessage`) on circuit trips and Watchdog anomalies — with **0 external webhooks and 0 HTTP callouts**.

---

## Step 4 — Drag-and-Drop Inline Protection with `MeterWard_Budget_Check_Subflow` & Allowlists (Minutes 9–12)

1. Navigate to **Setup -> Custom Metadata Types -> `FinOps_Budget_Policy__mdt` -> Manage Records**.
2. Confirm initial policies run in **`MONITOR_ONLY`** mode (`Auto_Kill_Enabled__c = false`) during your 7-day baseline window, and mark mission-critical checkout, clinical, or SLA-bound agents with **`Is_Allowlisted__c = true`** so they log `GUARDRAIL_ALLOWLIST_BYPASS` warnings instead of ever halting live operations.
3. For `<50 ms`, **0-extra-Flex-Credit** inline protection inside any Agentforce or Service Flow (zero Apex code required):
   - Open your Flow in **Flow Builder** -> add a **Subflow** element -> select **`MeterWard_Budget_Check_Subflow`**.
   - Pass inputs (`botApiName`, `botVersionId`, `actionType`, `actionUnits`, `triggersFlowOrApex`, `correlationId`) and branch on the returned `allowed` boolean (or show `fallbackMessage` if capped).
4. Verify nightly Recycle-Bin-free Data Storage pruning (`FinOpsStorageRetentionScheduler.scheduleNightly(30)`) is scheduled under **Setup -> Scheduled Jobs** (auto-scheduled on fresh 2GP install by `FinOpsPostInstallHandler`).

---

## Step 5 — Launch `MeterWard FinOps` in 1 Click & Enable Pre-Deploy CI/CD Gate (Minutes 12–15)

1. Open the Salesforce **App Launcher (9-dot waffle)** and click **`MeterWard FinOps`** (`MeterWard_FinOps` Lightning App). The pre-built **`FinOps Command Center`** Lightning App Page loads immediately in **SLDS 2 / Cosmos Light** (with full **Cosmos Dark** org theme compatibility) assembling `finOpsCommandCenter`, `cfoChargebackMatrix`, and `invoiceDisputeAuditor` — zero manual App Builder setup required.
2. Verify rollout health in seconds using the built-in v2.5.0 tools:
   - **3-Minute FinOps Readiness Checklist (`5/5 READY`):** Click **Inspect Checklist** to confirm all 5 gates: Zero-Egress compliance, safe policy posture, 3-layer circuit health, automated storage retention, and **Zero-Touch 15-Min Watchdog & Native Alerts**.
   - **Setup Guide Modal (`3-Minute Zero-Touch Setup`):** Click **Setup Guide** for the drag-and-drop `MeterWard_Budget_Check_Subflow` walkthrough and 1-click copy of the zero-credit `FinOpsGuardrailService.checkBudget()` Apex SDK snippet.
   - **What-If Budget Forecaster & Copy Executive Brief:** Model `1.0x`–`3.0x` growth scenarios before arming hard caps, and copy a Markdown telemetry digest for Slack, Teams, or CFO email.
3. Add `node scripts/cicd-credit-diff.mjs --git-diff origin/main` to your **Google Cloud Build**, **GitHub Actions**, **GitLab CI**, **Azure DevOps**, **Gearset**, or **Copado** PR pipeline to block 10x Flow/Trigger escalations, Prompt Builder loops, and idle Data 360 streams before Production.

---

## Related Documentation

- **InfoSec & Zero-Egress Trust Center (BYO-DAST & SIG-Lite):** `docs/TRUST_CENTER_ZERO_EGRESS.md`
- **AppExchange Checkmarx / Code Analyzer v5 False-Positive Guide (`FP-01`–`FP-08`):** `docs/CHECKMARX_FALSE_POSITIVE_GUIDE.md`
- **Legal Terms & Zero-Egress Privacy Policy:** `docs/LEGAL_TERMS_AND_ZERO_EGRESS_PRIVACY.md`

---

*MeterWard FinOps Guard is an independent software product by **Clock & Comet Studio LLC** (Puerto Rico / US LLC) and is not affiliated with, sponsored by, or endorsed by Salesforce, Inc.*

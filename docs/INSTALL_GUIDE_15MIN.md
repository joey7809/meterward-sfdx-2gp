# MeterWard FinOps Guard v2.4.0 — 15-Minute Production Installation Guide

**Product:** MeterWard FinOps Guard (Pure-Platform Salesforce 2GP — API v65.0, Namespace `fgd`)  
**Provider:** MeterWard, a division of **Clock & Comet Studio LLC** (Puerto Rico / US LLC)  
**Interactive Browser Walkthrough (No Org Login):** [https://joey7809.github.io/meterward-simulator/](https://joey7809.github.io/meterward-simulator/)

---

## Prerequisites

- Salesforce Enterprise, Performance, Unlimited, or Developer Edition org (API v65.0+)
- Salesforce CLI (`@salesforce/cli`) for source/2GP installation, or AppExchange Managed Package install link
- **Zero-Egress Ready:** Zero external servers, zero firewall rules, zero Remote Site Settings, zero outbound Named Credentials, and zero External Client Apps required (qualifies for AppExchange BYO-DAST exemption; see `docs/TRUST_CENTER_ZERO_EGRESS.md`)

---

## Step 1 — Install Package / Deploy Metadata (Minutes 0–5)

```powershell
.\scripts\deploy-and-verify-org.ps1 -OrgAlias meterward-prod -ScheduleRetention
```

Or install the MeterWard 2GP Managed Package for **Admins Only** first. All shipped Custom Metadata policies start safely in **`MONITOR_ONLY`** mode (`Auto_Kill_Enabled__c = false`), so installation never interrupts live agents or Flows.

---

## Step 2 — Assign Least-Privilege Permission Sets & Sharing (Minutes 5–8)

MeterWard enforces `Private` OWD and `WITH USER_MODE` CRUD/FLS across three cleanly separated Permission Sets (zero `ModifyAllRecords` or `ViewAllRecords`):

- Assign **`FinOps_Guard_Admin`** to Salesforce Architects / FinOps Administrators (grants `MeterWard_FinOps` app access, Circuit-Breaker management, Storage Retention Purge, and Chargeback execution).
- Assign **`FinOps_Guard_Auditor`** to CFO / Finance / InfoSec stakeholders (strictly read-only access to the `MeterWard_FinOps` app, KPI dashboards, CSV exports, and SHA-256 Forensic Dispute Packets).
- Assign **`FinOps_Guard_Runtime_User`** to Agentforce / Einstein Bot / Flow integration users invoking `FinOpsGuardrailService.checkBudget()` at runtime (strictly read-only metadata/setting access + publish-only access to `FinOps_Usage_Pulse__e` and `FinOps_Circuit_Trip__e` — zero write access to Audit Logs or Circuit State).
- For Layer 2 autonomous Bot deactivation (`ConnectApi.BotVersionActivation`), ensure the designated FinOps Integration/Admin user also holds Salesforce's native **`Manage Bots`** permission.
- **Private OWD Auditor Visibility:** Because all three custom objects ship with `Private` OWD, create a Read-Only Owner-Based or Criteria-Based Sharing Rule sharing `FinOps_Audit_Log__c`, `FinOps_Chargeback_Snapshot__c`, and `FinOps_Invoice_Discrepancy__c` records owned by the FinOps Integration User with your `FinOps Auditors` Public Group.

---

## Step 2b — Configure `PlatformEventSubscriberConfig` (CRITICAL — Do Not Run Triggers as `Automated Process`)

By default, Salesforce executes Platform Event triggers as the `Automated Process` user, which lacks custom Permission Sets (`FinOps_Guard_Admin`) and `Manage Bots`, causing `USER_MODE` DML and Layer 2 kill-switch actions to fail closed.

1. Create or choose a dedicated FinOps Integration User holding **`FinOps_Guard_Admin`** + **`Manage Bots`**.
2. Deploy or configure `PlatformEventSubscriberConfig` (via Tooling API or **Setup -> Platform Events**) binding both **`FinOpsUsagePulseTrigger`** and **`FinOpsCircuitTripTrigger`** to that dedicated FinOps Integration User (`batchSize = 200`).

---

## Step 3 — Verify Safe Observe-Only Posture & Allowlist Critical Flows (Minutes 8–11)

1. Navigate to **Setup -> Custom Metadata Types -> `FinOps_Budget_Policy__mdt` -> Manage Records**.
2. Confirm all initial policies run in **`MONITOR_ONLY`** mode (`Auto_Kill_Enabled__c = false`) during your 7-day baseline observation window.
3. Mark mission-critical checkout, emergency, or SLA-bound agents with **`Is_Allowlisted__c = true`** so they log `GUARDRAIL_ALLOWLIST_BYPASS` warnings instead of ever triggering an automated hard stop.

---

## Step 4 — Schedule Nightly Recycle-Bin-Free Storage Retention (Minutes 11–13)

Execute once in Anonymous Apex (or pass `-ScheduleRetention` to the deploy script):

```apex
FinOpsStorageRetentionScheduler.scheduleNightly(30);
```

`FinOpsStorageRetentionBatch` prunes `INFO`/`WARN` telemetry older than 30 days while preserving `CRITICAL` governance/incident records for 365 days and immediately calls `Database.emptyRecycleBin()` to protect your org's 2 KB/record Salesforce Data Storage allowance. Admins can also trigger an on-demand purge directly from the **Salesforce Data Storage Health** strip inside `finOpsCommandCenter`.

---

## Step 5 — Launch `MeterWard FinOps` in 1 Click & Enable Pre-Deploy CI/CD Gate (Minutes 13–15)

1. Open the Salesforce **App Launcher (9-dot waffle)** and click **`MeterWard FinOps`** (`MeterWard_FinOps` Lightning App). The pre-built **`FinOps Command Center`** Lightning App Page loads immediately in **SLDS 2 / Cosmos Light** (with full **Cosmos Dark** org theme compatibility) assembling all three executive modules (`finOpsCommandCenter`, `cfoChargebackMatrix`, and `invoiceDisputeAuditor`) — zero manual Lightning App Builder setup required.
2. Inside the Command Center header and workspace, verify your rollout in seconds using the built-in v2.4.0 tools:
   - **15-Minute FinOps Readiness Checklist:** Click **Inspect Checklist** to confirm **`4/4 READY`** across Zero-Egress compliance, policy posture, 3-layer circuit health, and automated storage retention.
   - **Setup Guide Modal:** Click **Setup Guide** in the header for the 4-step interactive checklist and 1-click copy of the zero-credit `FinOpsGuardrailService.checkBudget()` Apex SDK snippet.
   - **What-If Budget Forecaster:** Select `1.0x`, `1.5x`, `2.0x`, or `3.0x` growth scenarios to preview monthly run-rate, Digital Wallet runway, and overages prevented before switching any policy from `MONITOR_ONLY` to `HARD_STOP`.
   - **Copy Executive Brief:** Click **Copy Executive Brief** to copy a ready-to-share Markdown summary for Slack, Microsoft Teams, or CFO email updates.
3. Add `node scripts/cicd-credit-diff.mjs --git-diff origin/main` to your **Google Cloud Build**, **GitHub Actions**, **GitLab CI**, **Azure DevOps**, **Gearset**, or **Copado** PR pipeline to block 10x Flow/Trigger escalations, Prompt Builder loops, and idle Data 360 streams before they reach Production.

---

## Related Documentation

- **InfoSec & Zero-Egress Trust Center (BYO-DAST & SIG-Lite):** `docs/TRUST_CENTER_ZERO_EGRESS.md`
- **AppExchange Checkmarx / Code Analyzer v5 False-Positive Guide (`FP-01`–`FP-07`):** `docs/CHECKMARX_FALSE_POSITIVE_GUIDE.md`
- **Legal Terms & Zero-Egress Privacy Policy:** `docs/LEGAL_TERMS_AND_ZERO_EGRESS_PRIVACY.md`

---

*MeterWard FinOps Guard is an independent software product by **Clock & Comet Studio LLC** (Puerto Rico / US LLC) and is not affiliated with, sponsored by, or endorsed by Salesforce, Inc.*

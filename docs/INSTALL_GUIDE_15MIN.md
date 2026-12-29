# MeterWard FinOps Guard — 15-Minute Production Installation Guide

## Prerequisites
- Salesforce Enterprise, Unlimited, or Developer Edition org (API v65.0+)
- Salesforce CLI (`@salesforce/cli`) for source/2GP installation, or AppExchange Managed Package install link
- Zero external servers, zero firewall rules, zero Remote Site Settings, zero Named Credentials required

## Step 1 — Install Package / Deploy Metadata (Minutes 0–5)
```powershell
.\scripts\deploy-and-verify-org.ps1 -OrgAlias meterward-prod -ScheduleRetention
```
Or install the 2GP Managed Package for **Admins Only** first.

## Step 2 — Assign Least-Privilege Permission Sets & Sharing (Minutes 5–8)
- Assign **`FinOps_Guard_Admin`** to Salesforce Architects / FinOps Administrators (grants Circuit Breaker, Storage Retention Purge, and Chargeback execution — zero `ModifyAllRecords`).
- Assign **`FinOps_Guard_Auditor`** to CFO / Finance / InfoSec stakeholders (strictly read-only access to dashboards, CSV exports, and Forensic Dispute Packets).
- Assign **`FinOps_Guard_Runtime_User`** to Agentforce / Einstein Bot / Flow integration users that call `FinOpsGuardrailService.checkBudget()` at runtime (grants strictly read-only metadata/setting access + publish-only access to `FinOps_Usage_Pulse__e` and `FinOps_Circuit_Trip__e` — zero write access to Audit Logs or Circuit State).
- For Layer 2 autonomous Bot deactivation (`ConnectApi.BotVersionActivation`), ensure the designated FinOps Integration/Admin user also holds Salesforce's native **`Manage Bots`** permission.
- **Private OWD Auditor Visibility:** Because all three custom objects ship with `Private` OWD, create a Read-Only Owner-Based or Criteria-Based Sharing Rule sharing `FinOps_Audit_Log__c`, `FinOps_Chargeback_Snapshot__c`, and `FinOps_Invoice_Discrepancy__c` records owned by the FinOps Integration User with your `FinOps Auditors` Public Group.

## Step 2b — Configure `PlatformEventSubscriberConfig` (CRITICAL — Do Not Run Triggers as `Automated Process`)
By default, Salesforce executes Platform Event triggers as the `Automated Process` user, which lacks custom Permission Sets (`FinOps_Guard_Admin`) and `Manage Bots`, causing `USER_MODE` DML and Layer 2 kill-switch actions to fail closed.
1. Create or choose a dedicated FinOps Integration User holding **`FinOps_Guard_Admin`** + **`Manage Bots`**.
2. Deploy or configure `PlatformEventSubscriberConfig` (via Tooling API or Setup -> Platform Events) binding both **`FinOpsUsagePulseTrigger`** and **`FinOpsCircuitTripTrigger`** to that dedicated FinOps Integration User (`batchSize = 200`).

## Step 3 — Verify Safe Observe-Only Posture & Allowlist Critical Flows (Minutes 8–11)
1. Navigate to **Setup -> Custom Metadata Types -> `FinOps_Budget_Policy__mdt` -> Manage Records**.
2. Confirm all initial policies run in **`MONITOR_ONLY`** mode (`Auto_Kill_Enabled__c = false`) during your 7-day baseline observation window.
3. Mark mission-critical checkout, emergency, or SLA-bound agents with **`Is_Allowlisted__c = true`** so they log `ALLOWLIST_BYPASS` warnings instead of ever triggering an automated hard stop.

## Step 4 — Schedule Nightly Recycle-Bin-Free Storage Retention (Minutes 11–13)
Execute once in Anonymous Apex (or pass `-ScheduleRetention` to the deploy script):
```apex
FinOpsStorageRetentionScheduler.scheduleNightly(30);
```
This keeps `INFO` telemetry pruned after 30 days while retaining `CRITICAL` governance/incident records for 365 days and immediately emptying the Recycle Bin.

## Step 5 — Launch MeterWard FinOps in 1 Click & Enable CI/CD Gate (Minutes 13–15)
1. Open the Salesforce **App Launcher (9-dot waffle)** and click **`MeterWard FinOps`** — the pre-built **`FinOps Command Center`** Lightning App Page loads immediately with all 3 modules (`finOpsCommandCenter`, `cfoChargebackMatrix`, and `invoiceDisputeAuditor`) ready out of the box (no manual Lightning App Builder assembly required).
2. Add `node scripts/cicd-credit-diff.mjs --git-diff origin/main` to your Google Cloud Build, GitHub Actions, GitLab CI, Azure DevOps, Gearset, or Copado PR pipeline to block runaway Flow/Prompt cost regressions before they reach Production.

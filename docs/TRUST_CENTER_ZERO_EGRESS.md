# MeterWard FinOps Guard — Zero-Egress Security Architecture & Trust Center

**Document Purpose:** Executive InfoSec, Privacy & Procurement Security Brief for Enterprise and Mid-Market Salesforce Customers  
**Product:** **MeterWard FinOps Guard v2.5.0** — Independent 100% On-Platform Salesforce 2GP FinOps Firewall, 15-Min Zero-Touch Watchdog, Native Bell/Email Alerts, Prebuilt Subflow, Pre-Deploy CI/CD Gate & Billing Auditor (`API v65.0`, Managed 2GP Namespace `fgd`, 1-Click Lightning App `MeterWard_FinOps`)  
**Provider:** **MeterWard**, a B2B software division of **Clock & Comet Studio LLC** (Puerto Rico / US LLC)  
**Interactive Browser Demo (Zero-Egress `connect-src 'none'`):** [https://joey7809.github.io/meterward-simulator/](https://joey7809.github.io/meterward-simulator/)  
**Classification:** Customer-Shareable Security & Architecture Overview

---

## 1. Executive Summary: The Zero-Egress Architectural Guarantee

Most FinOps, AI observability, and SaaS spend-management tools require exporting Salesforce metadata, usage logs, or conversation telemetry to an external multi-tenant cloud database via OAuth Connected Apps, Remote Site Settings, or API tokens. That architecture immediately triggers a 6-to-16-week InfoSec vendor risk review, Data Processing Agreement (DPA) negotiations, sub-processor audits, external DAST penetration tests, and a mandatory **SOC 2 Type II** vendor gate.

**MeterWard FinOps Guard v2.5.0 eliminates that entire attack surface by design.**

The MeterWard Second-Generation Managed Package (2GP) executes **100% natively inside the customer's own Salesforce org** on Salesforce Hyperforce infrastructure — including v2.5.0 native Bell/Email alerting (`FinOpsAlertDispatcher`), the 15-minute Zero-Touch Watchdog (`FinOpsAnomalyWatchdogScheduler`), the prebuilt drag-and-drop Flow (`MeterWard_Budget_Check_Subflow`), and automated post-install setup (`FinOpsPostInstallHandler`). **Zero bytes of customer data, metadata, PII, prompts, or billing telemetry ever leave the customer's Salesforce trust boundary.**

| Security Dimension | Traditional External FinOps SaaS | **MeterWard FinOps Guard v2.5.0 2GP (Zero-Egress)** |
| :--- | :--- | :--- |
| **Data Egress Outside Salesforce** | Continuous API extraction to vendor cloud | **0 bytes** (strictly in-org execution) |
| **Outbound HTTP Callouts / Webhooks** | Required for alerts & telemetry ingestion | **0** (native `Messaging.CustomNotification` & `SingleEmailMessage` only) |
| **Remote Site Settings** | Required for outbound HTTPS callouts | **0** (`*.remoteSite-meta.xml` absent) |
| **Outbound Named / External Credentials** | Required for vendor API authentication | **0** (no outbound credentials packaged) |
| **External Client Apps (ECA) / OAuth Backdoors** | Often required for background polling | **0** (zero external OAuth endpoints) |
| **External Databases / Sub-Processors** | AWS/GCP/Snowflake + AI/logging sub-processors | **0** (zero external runtime infrastructure) |
| **AppExchange BYO-DAST Scope** | Mandatory external DAST / pentest scan | **Full BYO-DAST Exemption** (pure on-platform, 0 external targets) |
| **Safe-by-Default Rollout Posture** | Often requires invasive config day 1 | **100% `MONITOR_ONLY` Observe-Only default** + `Is_Allowlisted__c` + 3-min post-install |
| **Data Kit Lock-In** | Often requires heavy Data Cloud schemas | **0** (pure Platform 2GP; read-only DLO query) |
| **Compliance Inheritance** | Vendor must separately prove SOC 2 / ISO | **100% inherits customer's Salesforce trust boundary** |

---

## 2. Verifiable Zero-Egress Proof & AppExchange BYO-DAST Exemption

Rather than asking InfoSec teams to trust marketing claims, every Zero-Egress guarantee can be verified deterministically inside Salesforce Setup and static analysis before installing into Production:

1. **Zero Outbound Network Surface (Preserved 100% in v2.5.0):**
   - **Setup -> Security -> Remote Site Settings:** `0` entries introduced by MeterWard.
   - **Setup -> Security -> Named Credentials / External Credentials / CSP Trusted Sites:** `0` outbound endpoints introduced by MeterWard.
   - **Apex, Flow & LWC Callout Verification:** Zero references to `Http`, `HttpRequest`, `HttpResponse`, `WebServiceCallout`, `callout:`, `fetch()`, `XMLHttpRequest`, or `WebSocket` anywhere in packaged Apex, Flow (`MeterWard_Budget_Check_Subflow`), or Lightning Web Components (`MeterWard_FinOps` app, 1-click Watchdog buttons, What-If Forecaster, 5/5 Readiness Checklist, Guided 3-Min Setup Modal, and Executive Brief Copy).
   - **Zero-Egress Native Alerting (`FinOpsAlertDispatcher`):** Circuit-trip and Watchdog alerts use Salesforce's built-in `Messaging.CustomNotification` (`MeterWard_FinOps_Alert` desktop/mobile Bell) and native internal `Messaging.SingleEmailMessage` targeted strictly to `FinOps_Guard_Admin` users — zero external Slack/PagerDuty webhook callouts required.
2. **Full AppExchange BYO-DAST Exemption:**
   - Under Salesforce AppExchange Security Review policy, Bring-Your-Own Dynamic Application Security Testing (BYO-DAST) applies to external web applications, APIs, and off-platform services communicating with a Salesforce org.
   - Because MeterWard FinOps Guard `v2.5.0` contains **zero off-platform endpoints, zero external APIs, zero outbound HTTP callouts, and zero third-party cloud infrastructure**, there is no external DAST attack surface to scan — preserving **full native BYO-DAST exemption**.
   - Static, graph, Flow, and client-side security is verified continuously via **Salesforce Code Analyzer v5** (`AppExchange`, `Recommended:Security`, `pmd:Apex`, `sfge` Graph Engine, `flow`, `eslint`, `retire-js`, `regex`) plus `@salesforce-ux/slds-linter` (SLDS 2 / Cosmos compliance) with **0 Critical/High security findings and 0 SFGE violations**, backed by `docs/CHECKMARX_FALSE_POSITIVE_GUIDE.md` (`FP-01`–`FP-08`).
3. **Strict Least-Privilege On-Platform Apex, RBAC & Safe Defaults:**
   - Every production Apex class enforces explicit `with sharing` (including `global with sharing class FinOpsPostInstallHandler implements InstallHandler`), `WITH USER_MODE` / `AccessLevel.USER_MODE`, and `Security.stripInaccessible(...)`.
   - All three custom objects deploy with `Private` Organization-Wide Defaults (OWD).
   - All shipped `FinOps_Budget_Policy__mdt` templates deploy in non-blocking **`MONITOR_ONLY`** mode (`Auto_Kill_Enabled__c = false`) and support **`Is_Allowlisted__c`** critical-workflow protection — respected by both Layer 1 (`FinOpsGuardrailService` / `MeterWard_Budget_Check_Subflow`) and the 15-minute Zero-Touch Watchdog (`FinOpsAnomalyWatchdogScheduler`).
   - Three cleanly separated least-privilege Permission Sets (zero `ModifyAllRecords` / `ViewAllRecords`):
     - **`FinOps_Guard_Admin`:** `MeterWard_FinOps` app access, policy administration, Circuit-Breaker operations, Native Alert recipient eligibility, 15-Min Watchdog scheduling/scans, Storage Retention Purge (`FinOpsStorageRetentionBatch`), Chargeback execution, and automated Bot deactivation (explicitly verifying native **`Manage Bots`** before calling `ConnectApi.BotVersionActivation.updateVersionStatus`).
     - **`FinOps_Guard_Auditor`:** Strictly **read-only** CFO / InfoSec visibility into dashboards, What-If Forecaster, CSV exports, and SHA-256 Forensic Dispute Packets.
     - **`FinOps_Guard_Runtime_User`:** Strictly read-only Custom Metadata / Custom Setting access + publish-only access to `FinOps_Usage_Pulse__e` and `FinOps_Circuit_Trip__e` for Agentforce / Bot / Flow runtime callers (zero write access to Audit Logs or Circuit State).
4. **2 KB/Record Salesforce Data Storage Governance:**
   - `FinOpsPostInstallHandler` automatically schedules `FinOpsStorageRetentionScheduler` on fresh install; `FinOpsStorageRetentionBatch` purges `INFO`/`WARN` telemetry after `30` days (preserving `CRITICAL` governance/incident records for `365` days) and immediately calls `Database.emptyRecycleBin()` to prevent Recycle Bin bloat.

---

## 3. Why Zero-Egress Removes the Classic Mid-Market SOC 2 Type II Blocker

Mid-market InfoSec teams rightly require **SOC 2 Type II** when a third-party SaaS vendor *hosts, stores, processes, or transmits customer data on vendor-controlled servers*. A SOC 2 Type II report audits a vendor's cloud infrastructure, server patching, production database access controls, backup encryption, and external network perimeter.

Because MeterWard FinOps Guard `v2.5.0` has **no external runtime infrastructure, no vendor cloud database, and zero network egress**:

1. **No External Customer Data Processor Exists to Audit:** All runtime computation, alerting, Watchdog scanning, storage, encryption, authentication, and auditing execute exclusively inside the customer's already-approved Salesforce org.
2. **Complete Compliance Boundary Inheritance:** All records created by MeterWard (`FinOps_Audit_Log__c`, `FinOps_Chargeback_Snapshot__c`, `FinOps_Invoice_Discrepancy__c`, `FinOps_Circuit_State__c`) reside natively inside the customer's Salesforce Hyperforce instance and automatically inherit:
   - Salesforce's **SOC 1 / SOC 2 Type II / SOC 3** attestations
   - **ISO 27001 / 27017 / 27018** certifications
   - Regional **Hyperforce Data Residency** (US, EU, UK, APAC, Canada, etc.)
   - **Salesforce Shield Platform Encryption** (at rest) and **TLS 1.2+/1.3** (in transit)
   - **Salesforce Event Monitoring** and org-native **SSO / MFA / IP Restrictions**
3. **Zero-Friction Evaluation:** Security and Architecture teams can inspect the live client-side simulator ([https://joey7809.github.io/meterward-simulator/](https://joey7809.github.io/meterward-simulator/), `connect-src 'none'`), run the MIT open-source **60-Second Credit Leak Scanner** locally (`0` org writes, `0` HTTP imports), or install the 2GP in an isolated Sandbox first to confirm zero outbound traffic before Production rollout.

---

## 4. In-Org Data Footprint Inventory (Zero PII / PHI / PCI)

MeterWard stores **strictly operational FinOps metadata and aggregate consumption telemetry** — zero customer PII, zero end-user chat transcripts, zero LLM prompts, zero credentials, and zero payment card or health records:

| Salesforce Artifact | API Name | Data Stored | Sensitivity |
| :--- | :--- | :--- | :--- |
| Lightning App & Page | `MeterWard_FinOps`, `FinOps_Command_Center` | 1-click SLDS 2 / Cosmos Light & Dark executive shell (0 external assets) | UI Metadata Only |
| Prebuilt Autolaunched Flow | `MeterWard_Budget_Check_Subflow` | Declarative Flow wrapper invoking `FinOpsGuardrailService.evaluateGuardrail` (`0` HTTP callouts) | Flow Metadata Only |
| Native Custom Notification | `MeterWard_FinOps_Alert` | Desktop/Mobile Salesforce Bell alert definition dispatched via `FinOpsAlertDispatcher` (`0` external webhooks) | Notification Metadata |
| Custom Metadata | `FinOps_Budget_Policy__mdt` | Daily/hourly credit caps, Bot API names, cost-center labels, `MONITOR_ONLY` default, `Is_Allowlisted__c` | Operational Config (Non-PII) |
| Custom Metadata | `Flex_Credit_Rate_Card__mdt` | Winter '27 contractual unit credit rates (USD) and multipliers (`20`/`16`/`30`/`24` cr) | Operational Config (Non-PII) |
| Hierarchy Custom Setting | `FinOps_Circuit_State__c` | Circuit tripped boolean, reason code, timestamp, hourly/daily numeric counter snapshots (initialized Observe-Only by `FinOpsPostInstallHandler`) | Operational State (Non-PII) |
| Provider Free Platform Cache | `local.FinOpsGuard` (3 MB) | Sub-50 ms transient numeric counters keyed by SHA-256 alphanumeric hash | Transient Numeric Counter |
| Platform Events | `FinOps_Usage_Pulse__e`, `FinOps_Circuit_Trip__e` | Async usage increment & circuit-trip trigger signals (`PublishImmediately`) | Operational Event (Non-PII) |
| Scheduled Jobs | `FinOpsAnomalyWatchdogScheduler`, `FinOpsStorageRetentionScheduler` | 15-min Zero-Touch anomaly scan over unwrapped agents (`MeterWard_Watchdog_*`) & nightly storage pruning (`MeterWard_Nightly_Storage_Retention`) | On-Platform Schedulable |
| Custom Objects (`Private` OWD) | `FinOps_Audit_Log__c`, `FinOps_Chargeback_Snapshot__c`, `FinOps_Invoice_Discrepancy__c` | Immutable kill-switch & Watchdog logs (auto-retained via `FinOpsStorageRetentionBatch`), BU USD rollups, SHA-256 Order Form variance logs | Internal FinOps Telemetry |
| Data 360 DLO (Read-Only) | `TenantEnrichedUsageEvent__dll` | Unmetered read-only aggregate consumption query (`sfsqlquery` / `computeConsumption`) | Native Salesforce Billing Telemetry |

---

## 5. Pre-Answered SIG-Lite / InfoSec Questionnaire (15 Most Frequent Questions)

| # | InfoSec / Procurement Question | Direct Technical Answer |
| :-: | :--- | :--- |
| **1** | **Does any customer data, metadata, or telemetry leave our Salesforce org?** | **No — 0 bytes.** MeterWard `v2.5.0` contains zero Remote Site Settings, zero outbound Named Credentials, zero External Client Apps, and zero Apex/Flow/LWC outbound HTTP callouts. Even real-time alerts use native Salesforce Bell (`Messaging.CustomNotification`) and internal Email (`Messaging.SingleEmailMessage`). |
| **2** | **Do you maintain a SOC 2 Type II or ISO 27001 certification, and is an external DAST required?** | MeterWard is a 100% On-Platform Salesforce 2GP with zero vendor-hosted servers or external endpoints. Runtime execution inherits 100% of Salesforce's SOC 2 Type II, ISO 27001, and Hyperforce trust controls, and qualifies for **AppExchange's full BYO-DAST exemption**. Security assurance is backed by official Salesforce Code Analyzer v5 reports (`0` SFGE, `0` Sev-1/2) and Checkmarx SAST documentation. |
| **3** | **Please list all sub-processors and fourth-party vendors that touch customer data.** | **None for runtime data processing.** Customer org data is never transmitted to any sub-processor, webhook relay, analytics beacon, or third-party cloud. (Standard B2B invoicing/billing contact details are handled separately outside the product.) |
| **4** | **How are authentication, SSO, MFA, and session timeouts handled?** | **100% delegated to the customer's Salesforce org.** Users authenticate exclusively through the customer's existing Identity Provider (Okta, Entra ID, Ping, etc.), Salesforce MFA policies, IP Login Ranges, and Session Security Settings. MeterWard introduces zero separate logins or passwords. |
| **5** | **How is data encrypted in transit and at rest?** | All UI/API transport uses Salesforce's enforced **TLS 1.2+/1.3**. All stored FinOps configuration and audit records reside natively inside Salesforce and are fully compatible with **Salesforce Shield Platform Encryption** and Hyperforce disk encryption. |
| **6** | **How are Role-Based Access Control (RBAC), CRUD/FLS, and Sharing enforced?** | Every production Apex class uses explicit `with sharing`, executes queries/DML in `WITH USER_MODE` / `AccessLevel.USER_MODE`, and applies `Security.stripInaccessible`. Custom objects default to `Private` OWD. Access is segmented across three least-privilege Permission Sets (`FinOps_Guard_Admin`, read-only `FinOps_Guard_Auditor`, publish-only `FinOps_Guard_Runtime_User`), and Bot deactivation verifies native `Manage Bots`. |
| **7** | **Does the vendor retain persistent login access or a backdoor into our org?** | **Never.** Clock & Comet Studio LLC has zero access to customer orgs by default. Support visibility occurs only if a customer Administrator explicitly grants time-bounded Salesforce Subscriber Support Login Access and can be revoked immediately at any time. |
| **8** | **What static and dynamic application security testing (SAST/DAST) is performed before release?** | Every release runs automated CI gates executing **Salesforce Code Analyzer v5** (`AppExchange`, `Recommended:Security`, `pmd:Apex`, `sfge`, `flow`, `eslint`, `retire-js`, `regex`), `@salesforce-ux/slds-linter` (SLDS 2 / Cosmos), LWC Jest coverage (`>= 99%`), and Apex unit/security tests under least-privilege `System.runAs` personas. External DAST is exempt under Zero-Egress BYO-DAST criteria. |
| **9** | **Does the product send prompts to external LLMs or train AI models on our data?** | **No.** MeterWard performs zero external LLM API calls, ingests zero customer prompts or conversation transcripts, and performs zero AI/ML model training. It operates purely on numeric Flex Credit counters, metadata policies, and aggregate billing telemetry. |
| **10** | **Do you collect or store PII, PHI, or PCI data? How is retention managed?** | **No PII, PHI, or PCI data is collected or stored.** Only numeric Flex Credit counts, Bot API names, department cost-center labels, and SHA-256 billing variance hashes are stored inside customer-owned Custom Objects. `FinOpsPostInstallHandler` automatically schedules `FinOpsStorageRetentionBatch`, which purges `INFO`/`WARN` telemetry after 30 days (emptying the Recycle Bin immediately) while keeping `CRITICAL` logs 365 days. |
| **11** | **How are security vulnerabilities, patches, and upgrades delivered?** | Managed 2GP upgrades are cryptographically signed and distributed via Salesforce's native package upgrade pipeline. Customers retain full change-control governance (test in Sandbox first before deploying to Production). Critical security advisories carry a `<24-hour` triage and hotfix target. |
| **12** | **What is the fail-safe behavior if Platform Cache experiences contention or an agent is not wrapped in Layer 1?** | All shipped policies default to non-blocking **`MONITOR_ONLY`** (`Auto_Kill_Enabled__c = false`), and critical flows can be protected with **`Is_Allowlisted__c = true`**. Layer 1 (`<50 ms` via `FinOpsGuardrailService` or `MeterWard_Budget_Check_Subflow`) reads Provider Free Platform Cache (`local.FinOpsGuard`) with automatic fallback to `FinOps_Circuit_State__c`. Additionally, v2.5.0's `FinOpsAnomalyWatchdogScheduler` scans **all active agents every 15 minutes** to catch even unwrapped Flows/Prompts without touching caller transactions. |
| **13** | **Does the package support enterprise audit logging and SIEM integration?** | **Yes.** Every budget breach, allowlist bypass, Watchdog anomaly, circuit-breaker trip, storage purge, and automated Bot deactivation writes an immutable audit trail to `FinOps_Audit_Log__c` (actor, timestamp, BotVersion ID, threshold, reason), which customers can stream into Splunk, Datadog, or Microsoft Sentinel via native Salesforce Event Monitoring / Shield connectors. |
| **14** | **Can our security team test the diagnostic and package safely before Production?** | **Yes.** Teams can inspect the client-side browser simulator ([https://joey7809.github.io/meterward-simulator/](https://joey7809.github.io/meterward-simulator/)), run the MIT open-source `sf-credit-leak-scanner.mjs` locally (`0` network imports, `0` org writes) or `FinOpsLeakInspector.apex` (read-only Anonymous Apex, `0` DML), and validate the 2GP package inside a Sandbox first. |
| **15** | **What happens upon contract termination or package uninstallation?** | Standard Salesforce 2GP uninstallation removes all packaged code and metadata cleanly from the org (with optional standard Salesforce data export beforehand). Because zero data ever leaves Salesforce, there is zero residual vendor data to purge or certify for destruction. |

---

## 6. InfoSec Verification Artifacts Included in Repository

- **Salesforce Code Analyzer v5 Evidence Logs:** `docs/CLOUD_BUILD_VERIFICATION_EVIDENCE_v2.4.md` *(plus `v2.3` & `v2.2` — 0 Severity 1/2 findings, 0 SFGE, 0 SLDS 2)*
- **Checkmarx & Code Analyzer v5 False-Positive Guide (`FP-01`–`FP-08`):** `docs/CHECKMARX_FALSE_POSITIVE_GUIDE.md` (covering v2.5.0 native alerting, `InstallHandler`, and all 11 PMD `ProtectSensitiveData` naming heuristics)
- **Legal Terms, Zero-Egress Privacy Policy & Liability Boundary:** `docs/LEGAL_TERMS_AND_ZERO_EGRESS_PRIVACY.md`
- **3-to-15-Minute Installation & `PlatformEventSubscriberConfig` Guide:** `docs/INSTALL_GUIDE_15MIN.md`
- **Open-Source MIT Diagnostic Source Code:** `scripts/sf-credit-leak-scanner.mjs` and `scripts/FinOpsLeakInspector.apex`

---

*Legal & Billing Entity Notice: **MeterWard** / **MeterWard FinOps Guard** is an independent B2B software division of **Clock & Comet Studio LLC**, a Limited Liability Company organized in the **Commonwealth of Puerto Rico, United States** (US LLC). Salesforce, AppExchange, Agentforce, Data 360, Data Cloud, Digital Wallet, Lightning, Apex, Hyperforce, Shield, and MuleSoft are trademarks of Salesforce, Inc. MeterWard is not affiliated with, sponsored by, or endorsed by Salesforce, Inc.*

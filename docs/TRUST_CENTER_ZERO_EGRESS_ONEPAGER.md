# Trust Center: Zero-Egress Security Architecture One-Pager

**Document Purpose:** Executive InfoSec, Privacy & Procurement Security Brief for Mid-Market Salesforce Customers  
**Product Architecture:** Independent 100% On-Platform Salesforce 2GP FinOps Firewall, Pre-Deploy CI/CD Gate & Billing Auditor (`API v65.0`, Managed 2GP Namespace `fgd`)  
**Classification:** Customer-Shareable Security Overview

---

## 1. Executive Summary: The Zero-Egress Architectural Guarantee

Most FinOps, AI observability, and SaaS spend-management tools require exporting Salesforce metadata, usage logs, or conversation telemetry to an external multi-tenant cloud database via OAuth Connected Apps, Remote Site Settings, or API tokens. That architecture immediately triggers a 6-to-16-week InfoSec vendor risk review, Data Processing Agreement (DPA) negotiations, sub-processor audits, and a mandatory **SOC 2 Type II** vendor gate.

**Our architecture eliminates that entire attack surface by design.**

Our Salesforce Second-Generation Managed Package (2GP) executes **100% natively inside the customer's own Salesforce org** on Salesforce Hyperforce infrastructure. **Zero bytes of customer data, metadata, PII, prompts, or billing telemetry ever leave the customer's Salesforce trust boundary.**

| Security Dimension | Traditional External FinOps SaaS | Our 100% On-Platform 2GP (Zero-Egress) |
| :--- | :--- | :--- |
| **Data Egress Outside Salesforce** | Continuous API extraction to vendor cloud | **0 bytes** (strictly in-org execution) |
| **Remote Site Settings** | Required for outbound HTTPS callouts | **0** (`*.remoteSite-meta.xml` absent) |
| **Outbound Named / External Credentials** | Required for vendor API authentication | **0** (no outbound credentials packaged) |
| **External Client Apps (ECA) / OAuth Backdoors** | Often required for background polling | **0** (zero external OAuth endpoints) |
| **External Databases / Sub-Processors** | AWS/GCP/Snowflake + AI/logging sub-processors | **0** (zero external runtime infrastructure) |
| **Data Kit Lock-In** | Often requires heavy Data Cloud schemas | **0** (pure Platform 2GP; read-only DLO query) |
| **Compliance Inheritance** | Vendor must separately prove SOC 2 / ISO | **100% inherits customer's Salesforce trust boundary** |

---

## 2. Verifiable Zero-Egress Proof (Auditable by Customer InfoSec in 2 Minutes)

Rather than asking InfoSec teams to trust marketing assertions, every Zero-Egress claim can be verified deterministically inside Salesforce Setup and via static analysis before installing into Production:

1. **Zero Outbound Network Surface:**
   - **Setup -> Security -> Remote Site Settings:** `0` entries introduced by the package.
   - **Setup -> Security -> Named Credentials / External Credentials:** `0` outbound endpoints introduced by the package.
   - **Apex Callout Verification:** Zero references to `Http`, `HttpRequest`, `HttpResponse`, `WebServiceCallout`, or external `fetch()` endpoints anywhere in packaged Apex or Lightning Web Components (LWC).
2. **Independent Automated Code Security Verification:**
   - Validated continuously via **Salesforce Code Analyzer v5** (`AppExchange`, `Recommended:Security`, `sfge` Graph Engine, and `flow` rule selectors) plus `@salesforce-ux/slds-linter` (SLDS 2 / Cosmos compliance) with **0 Critical/High security findings**.
   - Target **AppExchange Security Review** compliance (Checkmarx SAST, OWASP Top 10, CRUD/FLS enforcement, and strict Lightning Locker / LWS isolation).
3. **Strict Least-Privilege On-Platform Apex & Data Access:**
   - Every Apex class enforces `with sharing`, `WITH USER_MODE` / `AccessLevel.USER_MODE`, and `Security.stripInaccessible(...)`.
   - Zero SOQL or DML inside loops; asynchronous telemetry aggregation via Platform Events (`FinOps_Usage_Pulse__e`, `FinOps_Circuit_Trip__e`) to avoid row locks (`UNABLE_TO_LOCK_ROW`) and mixed DML errors.
   - Two cleanly separated Permission Sets:
     - `FinOps_Guard_Admin`: Policy configuration (`FinOps_Budget_Policy__mdt`, `Flex_Credit_Rate_Card__mdt`) and automated Bot deactivation (explicitly checks standard `Manage Bots` permission before executing `ConnectApi.BotVersionActivation.updateVersionStatus`).
     - `FinOps_Guard_Auditor`: Strictly **read-only** visibility into dashboards, CFO chargeback snapshots, and invoice discrepancy reports.

---

## 3. Why Zero-Egress Removes the Classic Mid-Market SOC 2 Type II Blocker

Mid-market InfoSec teams rightly require **SOC 2 Type II** when a third-party SaaS vendor *hosts, stores, processes, or transmits customer data on vendor-controlled servers*. A SOC 2 Type II report audits the vendor's cloud infrastructure, server patching, production database access controls, backup encryption, and external network perimeter.

Because our 2GP has **no external runtime infrastructure, no vendor cloud database, and zero network egress**:

1. **No Customer Data Processor Infrastructure Exists to Audit:** All runtime computation, storage, encryption, authentication, and auditing execute exclusively inside the customer's already-approved Salesforce org.
2. **Complete Compliance Boundary Inheritance:** All records created by the package (`FinOps_Audit_Log__c`, `FinOps_Chargeback_Snapshot__c`, `FinOps_Invoice_Discrepancy__c`, `FinOps_Circuit_State__c`) reside natively inside the customer's Salesforce Hyperforce instance and automatically inherit:
   - Salesforce's **SOC 1 / SOC 2 Type II / SOC 3** attestations
   - **ISO 27001 / 27017 / 27018** certifications
   - Regional **Hyperforce Data Residency** (US, EU, UK, APAC, Canada, etc.)
   - **Salesforce Shield Platform Encryption** (at rest) and **TLS 1.2+/1.3** (in transit)
   - **Salesforce Event Monitoring** and org-native **SSO / MFA / IP Restrictions**
3. **Rapid Sandbox-First Evaluation:** Security and Architecture teams can run our MIT open-source **60-Second Credit Leak Scanner** locally (`0` org writes) or install the 2GP into an isolated **Developer/Full Sandbox** first to verify zero outbound connections before approving Production rollout.

---

## 4. In-Org Data Footprint Inventory (Zero PII / PHI / PCI)

The package stores **strictly operational FinOps metadata and aggregate consumption telemetry** — zero customer PII, zero end-user chat transcripts, zero LLM prompts, and zero payment card or health records:

| Salesforce Artifact | API Name | Data Stored | Sensitivity |
| :--- | :--- | :--- | :--- |
| Custom Metadata | `FinOps_Budget_Policy__mdt` | Daily/hourly credit caps, Bot API names, cost-center labels, action mode | Operational Config (Non-PII) |
| Custom Metadata | `Flex_Credit_Rate_Card__mdt` | Contractual unit credit rates (USD) and multipliers | Operational Config (Non-PII) |
| Hierarchy Custom Setting | `FinOps_Circuit_State__c` | Circuit tripped boolean, reason code, timestamp, hourly counter snapshot | Operational State (Non-PII) |
| Provider Free Platform Cache | `local.FinOpsGuard` (3 MB) | Sub-50ms transient hourly usage counters for Layer-1 guardrail | Transient Numeric Counter |
| Platform Events | `FinOps_Usage_Pulse__e`, `FinOps_Circuit_Trip__e` | Async usage increment & circuit-trip trigger signals | Operational Event (Non-PII) |
| Custom Objects | `FinOps_Audit_Log__c`, `FinOps_Chargeback_Snapshot__c`, `FinOps_Invoice_Discrepancy__c` | Immutable kill-switch logs, department USD rollups, Order Form variance logs | Internal FinOps Telemetry |
| Data 360 DLO (Read-Only) | `TenantEnrichedUsageEvent__dll` | Read-only aggregate consumption query (`sfsqlquery` / `computeConsumption`) | Native Salesforce Billing Telemetry |

---

## 5. Pre-Answered SIG-Lite / InfoSec Questionnaire (15 Most Frequent Questions)

| # | InfoSec / Procurement Question | Direct Technical Answer |
| :-: | :--- | :--- |
| **1** | **Does any customer data, metadata, or telemetry leave our Salesforce org?** | **No — 0 bytes.** The package contains zero Remote Site Settings, zero outbound Named Credentials, zero External Client Apps, and zero Apex/LWC outbound HTTP callouts. All processing occurs 100% inside the customer's Salesforce org. |
| **2** | **Do you maintain a SOC 2 Type II or ISO 27001 certification?** | Because the software is a 100% On-Platform Salesforce 2GP with zero external cloud servers or data storage, there is no vendor-hosted runtime infrastructure holding customer data. Runtime execution inherits 100% of Salesforce's SOC 2 Type II, ISO 27001, and Hyperforce trust controls. Independent security assurance is provided via Salesforce Code Analyzer v5 reports and the Salesforce AppExchange Security Review. |
| **3** | **Please list all sub-processors and fourth-party vendors that touch customer data.** | **None for runtime data processing.** Customer org data is never transmitted to any sub-processor, analytics beacon, or third-party cloud. (Standard B2B invoicing/billing contact details are handled separately outside the product.) |
| **4** | **How are authentication, SSO, MFA, and session timeouts handled?** | **100% delegated to the customer's Salesforce org.** Users authenticate exclusively through the customer's existing Identity Provider (Okta, Entra ID, Ping, etc.), Salesforce MFA policies, IP Login Ranges, and Session Security Settings. The package introduces zero separate logins or passwords. |
| **5** | **How is data encrypted in transit and at rest?** | All UI/API transport uses Salesforce's enforced **TLS 1.2+/1.3**. All stored FinOps configuration and audit records reside natively inside Salesforce and are fully compatible with **Salesforce Shield Platform Encryption** and Hyperforce disk encryption. |
| **6** | **How are Role-Based Access Control (RBAC), CRUD/FLS, and Sharing enforced?** | Every Apex class uses `with sharing`, executes queries/DML in `WITH USER_MODE` / `AccessLevel.USER_MODE`, and applies `Security.stripInaccessible`. Access is segmented via two least-privilege Permission Sets (`FinOps_Guard_Admin` vs read-only `FinOps_Guard_Auditor`). Bot deactivation strictly verifies Salesforce's native `Manage Bots` permission. |
| **7** | **Does the vendor retain persistent login access or a backdoor into our org?** | **Never.** The vendor has zero access to customer orgs by default. Support visibility occurs only if a customer Administrator explicitly grants time-bounded Salesforce Subscriber Support Login Access and can be revoked immediately at any time. |
| **8** | **What static and dynamic application security testing (SAST/DAST) is performed before release?** | Every commit runs automated CI gates executing **Salesforce Code Analyzer v5** (`AppExchange`, `Recommended:Security`, `sfge`, `flow`), `@salesforce-ux/slds-linter`, LWC Jest tests, and Apex unit/security tests with `>90%` coverage under least-privilege `System.runAs` personas, aligned to Salesforce AppExchange Security Review standards. |
| **9** | **Does the product send prompts to external LLMs or train AI models on our data?** | **No.** The package performs zero external LLM API calls, ingests zero customer prompts or conversation text, and performs zero AI/ML model training. It operates purely on numeric credit counters, metadata policies, and aggregate billing telemetry. |
| **10** | **Do you collect or store PII, PHI, or PCI data? How is retention managed?** | **No PII, PHI, or PCI data is collected or required.** Only numeric usage metrics, Bot API names, department cost-center labels, and FinOps audit entries are stored inside customer-owned Custom Objects. Data retention, archival, and deletion are 100% controlled by the customer's native Salesforce policies. |
| **11** | **How are security vulnerabilities, patches, and upgrades delivered?** | Managed 2GP upgrades are cryptographically signed and distributed via Salesforce's native package upgrade pipeline. Customers retain full change-control governance (test in Sandbox first before deploying to Production). Critical security advisories carry a `<24-hour` triage and hotfix target. |
| **12** | **What is the fail-safe behavior if Platform Cache or a component experiences contention?** | The Layer-1 `<50ms` guardrail (`FinOpsGuardrailService`) reads Salesforce Provider Free Platform Cache (`local.FinOpsGuard`) with automatic fallback to the `FinOps_Circuit_State__c` Hierarchy Custom Setting, and publishes usage asynchronously via Platform Events to prevent row locking (`UNABLE_TO_LOCK_ROW`) or mixed DML (`MIXED_DML_OPERATION`). Admins configure fail-open vs fail-closed policy per agent. |
| **13** | **Does the package support enterprise audit logging and SIEM integration?** | **Yes.** Every budget breach, circuit-breaker trip, and automated Bot deactivation writes an immutable audit trail to `FinOps_Audit_Log__c` (actor, timestamp, BotVersion ID, threshold, reason), which customers can stream into Splunk, Datadog, or Microsoft Sentinel via their existing Salesforce Event Monitoring / Shield connectors. |
| **14** | **Can our security team test the diagnostic and package safely before Production?** | **Yes.** Teams can first run the MIT open-source `sf-credit-leak-scanner.mjs` locally (read-only CLI) or `FinOpsLeakInspector.apex` (read-only Anonymous Apex, 0 DML) in a Sandbox, then validate the 2GP package in a Sandbox org to inspect every permission and confirm zero outbound network traffic. |
| **15** | **What happens upon contract termination or package uninstallation?** | Standard Salesforce 2GP uninstallation removes all packaged code and metadata cleanly from the org (with optional standard Salesforce data export beforehand). Because zero data ever leaves Salesforce, there is zero residual vendor data to purge or certify for destruction. |

---

## 6. InfoSec Verification Artifacts Available Upon Request

- Latest **Salesforce Code Analyzer v5** SARIF / HTML security scan report (`AppExchange` + `sfge` rulesets)
- **Checkmarx False-Positive & Security Architecture Documentation** detailing every `WITH USER_MODE` and `Security.stripInaccessible` boundary
- Complete **Package Component Manifest** proving `0` Remote Site Settings, `0` Named Credentials, and `0` External Client Apps
- Open-source **MIT License** source code for the local `sf-credit-leak-scanner.mjs` CLI and `FinOpsLeakInspector.apex` diagnostic

---

*Legal & Billing Entity Note: Commercial FinOps 2GP licensing is operated under our dedicated B2B FinOps division (`[Brand Name] — a B2B software division of Clock & Comet Studio LLC`, registered US LLC).*

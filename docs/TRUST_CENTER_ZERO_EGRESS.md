# MeterWard FinOps Guard — Security Architecture, Operational Data Perimeter & Trust Brief

**Document Purpose:** Technical InfoSec, Privacy & Architecture Review Brief for Salesforce Customers and Consultants  
**Product:** **MeterWard FinOps Guard `v2.5.1-rc1`** — Independent On-Platform Salesforce 2GP FinOps Governance, Observe-Only Guardrail Framework, Scheduled Watchdog, Pre-Deploy CI/CD Estimator & Billing Variance Toolkit (`API v65.0`, Namespace `fgd`, Lightning App `MeterWard_FinOps`)  
**Provider:** **MeterWard**, a B2B software division of **Clock & Comet Studio LLC** (Commonwealth of Puerto Rico, United States)  
**Interactive Browser Demo (Illustrative Synthetic Data, CSP `connect-src 'none'`):** [https://joey7809.github.io/meterward-simulator/](https://joey7809.github.io/meterward-simulator/)  
**Classification:** Customer-Shareable Technical Overview (Pre-AppExchange Security Review Candidate)

> **Compliance & Review Transparency Notice:**
> - **AppExchange Security Review, Checkmarx SAST, and DAST Scope:** **PENDING** formal submission and determination via the Salesforce Partner Security Portal. This document does **not** claim AppExchange approval, certified security clearance, or a pre-granted BYO-DAST exemption.
> - **Vendor Attestations:** Clock & Comet Studio LLC does **not** independently hold a SOC 2 Type II or ISO 27001 certification and does **not** claim "inherited SOC 2" vendor certification. Customer data stored in MeterWard custom objects remains inside the customer's Salesforce org under Salesforce's own infrastructure controls and customer agreements.
> - **Live Org Validation:** Static/JS checks completed in CI Run #7 (`99.39%` LWC JS Jest statements, `0` Sev-1/Sev-2 Code Analyzer findings with `42` Sev-3/Sev-4 notices); live-org Apex compilation, Apex test coverage (`PENDING_LIVE_ORG`), and role-based runtime verification remain pending authorized org execution.

---

## 1. Architectural Perimeter: Zero Outbound HTTP Callouts in Packaged Core + Explicit Operational Destinations (`MW-21`)

Traditional external FinOps SaaS platforms continuously extract Salesforce metadata, usage logs, or conversation telemetry to vendor-operated cloud databases via OAuth Connected Apps, Remote Site Settings, and external APIs.

**MeterWard FinOps Guard `v2.5.1-rc1` avoids operating an external vendor cloud backend.** Its packaged Apex, Flow, and LWC runtime (`force-app/`) contains **zero outbound HTTP callouts** and **zero vendor-hosted runtime servers**.

To support an accurate, complete InfoSec threat model, the table below separates the **packaged on-platform core** from **five distinct operational destinations** where metadata, notifications, exports, or support files may travel under customer control:

| Perimeter Component / Data Flow | Outbound HTTP Callouts to Vendor? | Actual Destination & Customer Controls |
| :--- | :---: | :--- |
| **1. Packaged Apex, Flow & LWC Core (`force-app/`)** | **0 (None)** | Executes strictly inside the subscriber's Salesforce org. `0` Remote Site Settings, `0` outbound Named/External Credentials, `0` CSP Trusted Sites, `0` External Client Apps, `0` `Http`/`HttpRequest`/`fetch()` calls. |
| **2. Native Salesforce Email & Push Notifications (`FinOpsAlertDispatcher`)** | **0 to Vendor** | Uses Salesforce's native `Messaging.SingleEmailMessage` (routed through Salesforce email relays to recipient corporate mail servers) and `Messaging.CustomNotification` (delivered to Salesforce desktop/mobile push channels, including Apple APNs / Google FCM via Salesforce Mobile). Payloads are minimized to operational bot identifiers and numeric thresholds (zero CRM PII, zero chat prompts). |
| **3. User-Initiated Browser Exports (CSV / JSON / Markdown / Print-to-PDF)** | **0 to Vendor** | When an authorized user downloads an Estimated Cost Allocation CSV, Potential Discrepancy Review Pack, or copies an Executive Brief, exported bytes leave Salesforce to the user's workstation and any downstream ERP, spreadsheet, email, or ticketing system chosen by the user. |
| **4. Local Developer CLI & CI/CD Runners (`scripts/*.mjs` — MIT)** | **0 to Vendor** | Standalone MIT Node.js scripts (`sf-credit-leak-scanner.mjs`, `cicd-credit-diff.mjs`) execute on the customer's workstation or CI/CD runner (GitHub Actions, GitLab CI, Google Cloud Build, etc.). In `--target-org` mode, the local `sf` CLI communicates directly with Salesforce APIs under the customer's session. Generated HTML/JSON/Markdown reports reside in customer CI logs or PR comments. |
| **5. Public Web Simulator (`meterward-simulator`)** | **Static Assets Only** | Hosted on GitHub Pages with strict CSP `connect-src 'none'`. Standard web/CDN HTTP access logs apply when a browser loads static HTML/CSS/JS; all calculations execute client-side using synthetic/illustrative fixtures (never connect production org data). |
| **6. Future Commercial Support, Contracting & Billing** | **Separate Corporate Channel** | Voluntary support tickets, shared anonymized logs/screenshots, time-bounded Salesforce Subscriber Support Login Access, or commercial billing emails with Clock & Comet Studio LLC flow through standard corporate email/support/accounting systems outside the packaged runtime. |

---

## 2. Verifiable Static Controls & Security Review Posture

InfoSec teams can independently verify the packaged metadata in a Sandbox or repository clone prior to evaluation:

1. **Zero Outbound Callout Surface in Packaged Metadata (`force-app/`):**
   - **Remote Site Settings / Named Credentials / External Credentials / CSP Trusted Sites / External Client Apps:** `0` files packaged.
   - **Apex / Flow / LWC Network APIs:** `0` references to `Http`, `HttpRequest`, `HttpResponse`, `WebServiceCallout`, `callout:`, `fetch()`, `XMLHttpRequest`, or `WebSocket`.
2. **AppExchange Security Review, Checkmarx & DAST Scope (Pending):**
   - Because the packaged 2GP core contains zero off-platform endpoints, external APIs, or vendor cloud infrastructure, external-endpoint DAST may not apply to the on-platform package core.
   - **Formal Confirmation Required:** Final DAST scoping, Checkmarx SAST review, and AppExchange Security Review approval remain **pending Salesforce Partner Security Portal review**.
   - Pre-submission CI runs **Salesforce Code Analyzer v5** (`AppExchange`, `Recommended:Security`, `pmd`, `sfge`, `flow`, `eslint`, `retire-js`, `regex`) and `@salesforce-ux/slds-linter`. Note that `0` SFGE rows indicates no violations surfaced on analyzed entry points and does **not** constitute mathematical proof of 100% path coverage; all 42 Run #7 Sev-3/Sev-4 notices are tracked individually in `docs/CHECKMARX_FALSE_POSITIVE_GUIDE.md`.
3. **On-Platform Access Control & Safe Defaults:**
   - Production Apex classes declare explicit `with sharing`, execute SOQL/DML with `WITH USER_MODE` / `AccessLevel.USER_MODE`, and apply `Security.stripInaccessible(...)`.
   - All three custom objects (`FinOps_Audit_Log__c`, `FinOps_Chargeback_Snapshot__c`, `FinOps_Invoice_Discrepancy__c`) deploy with `Private` OWD.
   - Shipped `FinOps_Budget_Policy__mdt` records default strictly to non-blocking **`MONITOR_ONLY`** (`Auto_Kill_Enabled__c = false`) with **`Is_Allowlisted__c`** critical-workflow exemptions.
   - Three least-privilege Permission Sets (zero `ModifyAllRecords` / `ViewAllRecords`):
     - **`FinOps_Guard_Admin`:** App access, policy configuration, circuit management, Watchdog controls, storage retention, and alert recipient eligibility.
     - **`FinOps_Guard_Auditor`:** Read-only access to dashboards, Estimated Cost Allocation CSVs, and Potential Discrepancy Review Packs.
     - **`FinOps_Guard_Runtime_User`:** Least-privilege runtime guardrail/telemetry access separated from privileged Bot deactivation authority (`MW-06`).
4. **Data Storage Governance (`2 KB/Record`):**
   - `FinOpsStorageRetentionBatch` + `FinOpsStorageRetentionScheduler` prune aged `INFO`/`WARN` records and invoke `Database.emptyRecycleBin()`, with close-period and dispute-hold protections so active billing evidence is not prematurely deleted (`MW-18`).

---

## 3. Infrastructure Residency & Compliance Clarification (No "Inherited SOC 2" Claim)

Because Clock & Comet Studio LLC does not operate a multi-tenant cloud backend for MeterWard's 2GP runtime:

1. **Data Remains in Customer's Salesforce Org:** Operational FinOps configuration and telemetry records stored in MeterWard's custom objects reside exclusively inside the customer's Salesforce org, subject to the customer's existing Salesforce Master Subscription Agreement, Hyperforce data residency, Salesforce Shield Platform Encryption (if licensed by customer), TLS transport, SSO/MFA, and org IP restrictions.
2. **No Vendor SOC 2 Type II Attestation:** Clock & Comet Studio LLC does **not** hold a SOC 2 Type II or ISO 27001 certification, and customers should **not** treat Salesforce's infrastructure attestations as a vendor SOC 2 report for Clock & Comet Studio LLC's software development lifecycle or future support operations.
3. **Evaluation Path:** Security teams should validate the standalone MIT CLI locally (no org credentials required) and test the 2GP source/beta in an isolated Sandbox with `MONITOR_ONLY` enabled before any broader assessment.

---

## 4. In-Org Data Footprint Inventory

MeterWard is designed to store strictly operational FinOps metadata and aggregate consumption telemetry — no customer CRM PII, end-user chat transcripts, LLM prompts, credentials, or payment/health records:

| Salesforce Artifact | API Name | Data Stored | Sensitivity / Notes |
| :--- | :--- | :--- | :--- |
| Lightning App & Page | `MeterWard_FinOps`, `FinOps_Command_Center` | SLDS 2 UI shell (zero external JS/CSS assets) | UI Metadata Only |
| Prebuilt Flow | `MeterWard_Budget_Check_Subflow` | Declarative Flow wrapper over `FinOpsGuardrailService.evaluateGuardrail` | Flow Metadata Only |
| Native Notification | `MeterWard_FinOps_Alert` | Desktop/Mobile Salesforce Bell definition (routed via Salesforce push channels) | Notification Metadata |
| Custom Metadata | `FinOps_Budget_Policy__mdt` | Credit caps, `Target_Bot_Api_Name__c`, cost-center labels, `MONITOR_ONLY` default, `Is_Allowlisted__c` | Operational Config |
| Custom Metadata | `Flex_Credit_Rate_Card__mdt` | Configurable contractual/list Flex Credit rates and unit multipliers | Operational Config |
| Hierarchy Custom Setting | `FinOps_Circuit_State__c` | Circuit tripped flag, reason code, timestamp, counter snapshots | Operational State |
| Platform Cache | `FinOpsGuard` | Transient numeric counters keyed by SHA-256 hash (capacity must be provisioned/verified in target org) | Transient Numeric Cache |
| Platform Events | `FinOps_Usage_Pulse__e`, `FinOps_Circuit_Trip__e` | Async usage pulse and circuit-trip signaling (`PlatformEventSubscriberConfig` required) | Operational Events |
| Scheduled Jobs | `FinOpsAnomalyWatchdogScheduler`, `FinOpsStorageRetentionScheduler` | 15-min scheduled telemetry scan (subject to upstream Wallet latency) & nightly storage retention | On-Platform Schedulable |
| Custom Objects (`Private` OWD) | `FinOps_Audit_Log__c`, `FinOps_Chargeback_Snapshot__c`, `FinOps_Invoice_Discrepancy__c` | Governance/Watchdog logs, BU estimated allocations, potential billing variance records with SHA-256 field checksums | Internal FinOps Telemetry |
| Data 360 DLO (Read-Only) | `TenantEnrichedUsageEvent__dll` | Read-only aggregate consumption query (live schema/edition validation pending authorized org) | Salesforce Billing Telemetry |

---

## 5. Pre-Answered Technical InfoSec Questionnaire (15 Frequent Questions)

| # | InfoSec / Procurement Question | Direct, Honest Technical Answer |
| :-: | :--- | :--- |
| **1** | **Does the packaged 2GP make outbound HTTP callouts to a vendor backend?** | **No.** The packaged Apex/Flow/LWC core contains `0` outbound HTTP callouts, `0` Remote Site Settings, `0` outbound Named Credentials, and `0` External Client Apps. Separate operational channels (Salesforce native email/push, user browser exports, local CLI/CI runners, and voluntary support tickets) are documented in Section 1. |
| **2** | **Do you have SOC 2 Type II / ISO 27001, and has the app passed AppExchange Security Review / BYO-DAST exemption?** | **Not yet.** Clock & Comet Studio LLC does not independently hold SOC 2 Type II or ISO 27001. AppExchange Security Review, Checkmarx SAST review, and final DAST scoping remain **PENDING** Salesforce Partner Security Portal review. Runtime data in custom objects resides inside the customer's Salesforce org under Salesforce's own controls. |
| **3** | **What sub-processors touch customer org data during normal runtime?** | **No vendor-operated runtime sub-processors.** Runtime execution occurs inside the customer's Salesforce org. Native email/push notifications use Salesforce's own messaging/push infrastructure; commercial billing, support email, or contracting workflows (if a customer engages Clock & Comet Studio LLC) use separate standard business services disclosed in our Privacy/Data Flow Addendum. |
| **4** | **How are authentication, SSO, MFA, and session timeouts handled?** | **Delegated to the customer's Salesforce org.** Users authenticate through the customer's existing Identity Provider, Salesforce MFA, IP Login Ranges, and Session Security Settings. |
| **5** | **How is data encrypted in transit and at rest?** | Transport and storage within Salesforce use the customer's Salesforce TLS 1.2+/1.3 and Hyperforce / Shield Platform Encryption configuration. Local CLI artifacts and user-downloaded exports are governed by the customer's endpoint and CI/CD security controls. |
| **6** | **How are RBAC, CRUD/FLS, and Sharing enforced?** | Production Apex uses explicit `with sharing`, `WITH USER_MODE` / `AccessLevel.USER_MODE`, and `Security.stripInaccessible(...)`. Custom objects use `Private` OWD across 3 Permission Sets (`FinOps_Guard_Admin`, `FinOps_Guard_Auditor`, `FinOps_Guard_Runtime_User`) with zero `ModifyAllRecords` / `ViewAllRecords`. Live negative-role org tests remain pending authorized org access. |
| **7** | **Does the vendor retain persistent access to our org?** | **No.** Clock & Comet Studio LLC has zero access to customer orgs unless an Administrator explicitly grants time-bounded Salesforce Subscriber Support Login Access, which can be revoked at any time. |
| **8** | **What SAST / automated checks are performed before release?** | CI runs Salesforce Code Analyzer v5 (`AppExchange`, `Recommended:Security`, `pmd`, `sfge`, `flow`, `eslint`, `retire-js`, `regex`), `@salesforce-ux/slds-linter`, LWC Jest (`99.39%` JS statements in Run #7), and CLI tests. Checkmarx SAST and live-org Apex coverage (`PENDING_LIVE_ORG`) are required prior to commercial release. |
| **9** | **Does MeterWard send prompts to external LLMs or train AI models?** | **No.** MeterWard makes zero LLM API calls, ingests zero customer chat transcripts or prompts, and performs zero AI/ML training. |
| **10** | **Does the package collect PII, PHI, or PCI data?** | **Not by design.** Only numeric Flex Credit metrics, Bot API names, department cost-center labels, operational alert reasons (minimized), and SHA-256 field checksums are stored in customer-owned custom objects. Customer administrators remain responsible for not entering PII into custom metadata labels or reason fields. |
| **11** | **How are upgrades and patches delivered?** | Managed 2GP upgrades follow Salesforce's standard package upgrade pipeline so customers retain Sandbox-first change control. |
| **12** | **What is the fail-safe behavior if cache fails, telemetry lags, or an error occurs?** | All shipped policies default to **`MONITOR_ONLY`** (`Auto_Kill_Enabled__c = false`) and support **`Is_Allowlisted__c = true`**. Observe-Only paths are designed never to block business workflows; when upstream Digital Wallet / Data 360 telemetry fails or is stale, automated enforcement must suspend and report an unknown/degraded state rather than acting on false zeros. |
| **13** | **Can audit logs feed our enterprise SIEM?** | Governance and anomaly events are stored in `FinOps_Audit_Log__c` inside Salesforce and can be ingested into external SIEM tools using the customer's existing Salesforce Event Monitoring / Shield integrations. |
| **14** | **How can Security evaluate MeterWard before Production?** | Inspect the open-source MIT CLI (`scripts/sf-credit-leak-scanner.mjs`, `LICENSE-MIT-CLI.txt`) locally on a repo or anonymized sample (`0` org writes), review the synthetic web simulator, and deploy `v2.5.1-rc1` strictly in an isolated Sandbox in `MONITOR_ONLY` mode. |
| **15** | **What happens upon uninstallation or termination?** | Standard Salesforce 2GP uninstallation removes packaged metadata from the org (customers can export desired records beforehand). No production CRM records reside on MeterWard servers; any support tickets or commercial billing records held by Clock & Comet Studio LLC are governed by the customer's MSA/Privacy Addendum retention terms. |

---

## 6. Related Technical Artifacts in Repository

- **Checkmarx & Code Analyzer v5 Preparation Guide (`FP-01`–`FP-08` & 42 Run #7 Notices):** `docs/CHECKMARX_FALSE_POSITIVE_GUIDE.md`
- **Legal Terms, Data-Flow Policy & Liability Boundary:** `docs/LEGAL_TERMS_AND_ZERO_EGRESS_PRIVACY.md`
- **15–30-Minute Guided Setup & `PlatformEventSubscriberConfig` Guide:** `docs/INSTALL_GUIDE_15MIN.md`
- **Standalone MIT CLI Source & License:** `LICENSE-MIT-CLI.txt`, `scripts/sf-credit-leak-scanner.mjs`, `scripts/cicd-credit-diff.mjs`, `scripts/FinOpsLeakInspector.apex`

---

*Legal & Billing Entity Notice: **MeterWard** / **MeterWard FinOps Guard** is an independent B2B software division of **Clock & Comet Studio LLC**, a Limited Liability Company organized in the **Commonwealth of Puerto Rico, United States**. Salesforce, AppExchange, Agentforce, Data 360, Data Cloud, Digital Wallet, Lightning, Apex, Hyperforce, Shield, and MuleSoft are trademarks of Salesforce, Inc. MeterWard is not affiliated with, sponsored by, or endorsed by Salesforce, Inc.*

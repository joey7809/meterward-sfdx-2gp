# MeterWard FinOps Guard — Legal Terms, Operational Data-Flow Policy & Liability Boundary

**Effective Date:** December 29, 2026  
**Product Version:** MeterWard FinOps Guard `v2.5.1-rc1` (Salesforce 2GP Source Candidate, Namespace `fgd`, API v65.0)  
**Provider:** **MeterWard**, a B2B software division of **Clock & Comet Studio LLC** (a Limited Liability Company organized under the laws of the Commonwealth of Puerto Rico, United States) ("Provider")  
**Applies To:** MeterWard FinOps Guard `v2.5.1-rc1` 2GP source candidate (`force-app/`), standalone MIT CLI utilities (`scripts/sf-credit-leak-scanner.mjs`, `scripts/cicd-credit-diff.mjs`, `scripts/FinOpsLeakInspector.apex` governed by `LICENSE-MIT-CLI.txt`), and the illustrative MeterWard Web Simulator ([https://joey7809.github.io/meterward-simulator/](https://joey7809.github.io/meterward-simulator/)).

> **Important Pre-Commercial & Legal Counsel Notice:** MeterWard `v2.5.1-rc1` is a pre-AppExchange Security Review release candidate. Prior to any paid commercial subscription or Production enforcement, terms must be governed by a mutually executed Master Subscription Agreement (MSA), Order Form, and Privacy/Data Flow Addendum reviewed by qualified legal counsel. Nothing in this document constitutes legal advice or guarantees enforceability of any clause in any specific jurisdiction.

---

## 1. Operational Data-Flow & Privacy Policy (`MW-21`)

MeterWard FinOps Guard `v2.5.1-rc1` is architected to avoid operating a vendor-hosted runtime SaaS backend, while transparently distinguishing its packaged on-platform core from separate operational destinations:

1. **Packaged Apex / Flow / LWC Core (`force-app/` — Zero Outbound HTTP Callouts):**
   - The packaged Salesforce 2GP core contains **0 Apex HTTP callouts**, **0 Remote Site Settings**, **0 outbound Named or External Credentials**, **0 CSP Trusted Sites**, **0 External Client Apps**, and **0 vendor-hosted runtime servers**.
   - Provider does not receive, proxy, or host customer CRM records, chat transcripts, LLM prompts, or Flex Credit telemetry from the packaged 2GP runtime.
2. **Separate Operational Destinations Outside the Core Runtime:**
   - **Salesforce Native Messaging & Push:** `FinOpsAlertDispatcher` uses Salesforce's native `Messaging.SingleEmailMessage` (routed via Salesforce email relays to recipient mail servers) and `Messaging.CustomNotification` (`MeterWard_FinOps_Alert`, routed via Salesforce desktop/mobile push channels including APNs/FCM). Payloads are minimized to operational bot identifiers and threshold metadata (no CRM PII or prompts).
   - **User-Initiated Exports:** When an authorized user exports an Estimated Cost Allocation CSV, Potential Discrepancy Review Pack (JSON/Markdown), or copies an Executive Brief, those files leave Salesforce to the user's local browser/workstation and any downstream tool the user selects.
   - **Local Developer CLI & CI/CD Runners (`LICENSE-MIT-CLI.txt`):** The MIT Node.js utilities run locally on customer workstations or CI/CD runners; in `--target-org` mode, the customer's `sf` CLI communicates directly with Salesforce APIs under the customer's own credentials.
   - **Public Interactive Web Simulator:** Hosted statically on GitHub Pages with Content Security Policy `connect-src 'none'`, zero analytics cookies, and synthetic/illustrative datasets. Standard web/CDN HTTP access logs apply when fetching static assets.
   - **Future Commercial Support, Contracting & Billing:** If a customer contacts Provider for support, submits anonymized diagnostic files, grants temporary Salesforce Subscriber Support Login Access, or executes billing/contracting communications, Provider processes only the business contact and support information voluntarily supplied, strictly for support, contracting, and legal/tax compliance.
3. **Security Review & Compliance Accuracy:**
   - **AppExchange Security Review, Checkmarx SAST, and DAST Scope:** Currently **PENDING** Salesforce Partner Security Portal review. While the absence of external endpoints in the packaged core means external-endpoint DAST may not apply, final DAST scope is determined exclusively by Salesforce.
   - **No "Inherited SOC 2" Claim:** Clock & Comet Studio LLC does not independently hold a SOC 2 Type II or ISO 27001 certification. Customer data stored in MeterWard custom objects resides within the customer's Salesforce org under Salesforce's own security and compliance terms with the customer.
4. **In-Org Data Retention Governance:**
   - Subscribers control retention of custom object records (`FinOps_Audit_Log__c`, `FinOps_Chargeback_Snapshot__c`, `FinOps_Invoice_Discrepancy__c`). `FinOpsStorageRetentionBatch` supports scheduled pruning and Recycle Bin emptying; subscribers must configure retention windows and dispute/close holds so accounting or billing-dispute evidence is not prematurely purged.

---

## 2. Administrative Control, Scope Limits & Informational Disclaimers

- **Observe-Only Default Posture:** Shipped `FinOps_Budget_Policy__mdt` records default strictly to **`MONITOR_ONLY`** (`Auto_Kill_Enabled__c = false`), and `FinOpsPostInstallHandler` initializes `FinOps_Circuit_State__c` in non-tripped state. Automated throttling, hard stopping, or asynchronous `BotVersion` deactivation activates **only** when explicitly configured and armed by an authorized subscriber Salesforce Administrator.
- **Scope & Timing Limitations:**
  - Inline guardrail latency, concurrent reservation accuracy under multi-transaction load, and asynchronous `BotVersion` deactivation latency depend on org configuration, Platform Cache capacity, and Salesforce queue depth, and must be validated in an isolated Sandbox before Production use.
  - `FinOpsAnomalyWatchdogScheduler` executes on a 15-minute cron schedule, but upstream Salesforce Digital Wallet / Data 360 usage feeds can lag by hours; Watchdog alerts cannot guarantee 15-minute detection or cancel already-queued Data 360 transforms.
  - **No Maximum-Bill Guarantee:** MeterWard is a governance and telemetry tool; Provider does **not** guarantee a maximum Salesforce invoice amount, guaranteed cost savings, or prevention of all consumption overages (including overages from unwrapped Flows/Apex, concurrency races, upstream telemetry delays, or misconfigured permissions).
- **Informational Estimates, Allocations & Variance Reviews:**
  - CI/CD Credit-Diff projections, simulator outputs, **Estimated Cost Allocation CSVs**, and **Potential Discrepancy Review Packs** rely on configurable rate cards, user-supplied volume assumptions, and available telemetry.
  - Exported CSVs are **not** warranted to satisfy formal FOCUS 1.0 conformance or unattended ERP import without customer validation.
  - Variance reports represent **possible discrepancies pending human and contractual review**; SHA-256 checksums verify field-set integrity across selected fields and do **not** establish invoice authenticity, legal proof, or vendor fault. Actual vendor billing is governed solely by Subscriber's Order Form and agreements with Salesforce, Inc.
- **No Review-Conditioned Incentives:** Provider does not condition any discount, credit, or pricing term on publishing a favorable review on AppExchange or any third-party platform.

---

## 3. Licensing Separation, Limitation of Liability & Governing Law

- **MIT Open-Source CLI Utilities (`LICENSE-MIT-CLI.txt`):** `scripts/sf-credit-leak-scanner.mjs`, `scripts/cicd-credit-diff.mjs`, and `scripts/FinOpsLeakInspector.apex` are licensed separately under the **MIT License**, strictly "AS IS" without warranty of any kind, express or implied.
- **Evaluation & Commercial Liability Boundary (Subject to Executed MSA & Mandatory Law):**
  - Unless superseded by a mutually executed MSA, Pilot Agreement, or Order Form, and **to the maximum extent permitted by applicable law**, neither party shall be liable for indirect, incidental, special, consequential, punitive, or lost-profit damages, or for third-party vendor consumption charges caused by subscriber misconfiguration, unguarded custom workflows, disabled policies, upstream Salesforce telemetry lag, or missing `PlatformEventSubscriberConfig` configuration.
  - For unpaid Sandbox evaluations or pre-commercial pilots, Provider's proposed aggregate liability cap is **USD 500**; for commercial subscriptions, Provider's baseline proposed cap is fees paid in the preceding twelve (12) months — subject in every case to negotiation in an executed MSA and to non-waivable statutory exceptions under applicable law.
  - **Mandatory Puerto Rico Statutory Carve-Out:** Nothing in these terms purports to waive or limit liability in advance for **willful misconduct / fraud (*dolo*)** or any other liability that cannot lawfully be excluded or limited under the Civil Code of Puerto Rico (including Articles 1158, 1163, 1164, 1167, 1168, and 1536, as applicable) or other mandatory law.
- **Governing Law & Entity Jurisdiction:** Provider is **Clock & Comet Studio LLC**, organized under the laws of the **Commonwealth of Puerto Rico, United States**. Unless otherwise agreed in a signed commercial MSA, these terms are governed by applicable federal laws of the United States and the laws of the Commonwealth of Puerto Rico, without regard to conflict-of-laws principles.

---

## 4. Independent Software & Trademark Non-Affiliation Notice

**MeterWard** and **MeterWard FinOps Guard** are independent B2B software products created by **Clock & Comet Studio LLC** (Commonwealth of Puerto Rico, United States). Salesforce, AppExchange, Agentforce, Data 360, Data Cloud, Digital Wallet, Lightning, Apex, Einstein, Hyperforce, Salesforce Shield, and MuleSoft are registered trademarks or trademarks of Salesforce, Inc. **MeterWard is not affiliated with, sponsored by, or endorsed by Salesforce, Inc.**

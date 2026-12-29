# MeterWard FinOps Guard — Legal Terms, Zero-Egress Privacy Policy & Liability Boundary

**Effective Date:** December 29, 2026  
**Product Version:** MeterWard FinOps Guard `v2.5.0` (Salesforce 2GP Managed Package, Namespace `fgd`, API v65.0)  
**Provider:** **MeterWard**, a B2B software division of **Clock & Comet Studio LLC** (a Puerto Rico / United States Limited Liability Company) ("Provider")  
**Applies To:** MeterWard FinOps Guard `v2.5.0` 2GP Managed Package (`MeterWard_FinOps` Lightning App, `MeterWard_Budget_Check_Subflow`, `FinOpsAlertDispatcher`, `FinOpsAnomalyWatchdogScheduler`, `FinOpsPostInstallHandler`, and Apex/LWC suite), `sf-credit-leak-scanner.mjs` (MIT), `cicd-credit-diff.mjs`, `FinOpsLeakInspector.apex`, and the MeterWard Interactive Web Simulator ([https://joey7809.github.io/meterward-simulator/](https://joey7809.github.io/meterward-simulator/)).

---

## 1. Zero-Egress Privacy Policy & AppExchange BYO-DAST Attestation

MeterWard FinOps Guard `v2.5.0` is engineered under a strict, verifiable **100% On-Platform Zero-Egress** architecture:

- **Zero Customer Data Collection:** Neither the Salesforce 2GP Managed Package nor the local Node.js CLI tools transmit, copy, log, proxy, or store customer CRM records, PII, PHI, PCI, LLM prompts, credentials, or Flex Credit telemetry to any server owned or operated by Clock & Comet Studio LLC or any third party.
- **Zero Outbound Network Surface (Preserved in v2.5.0):** The 2GP package contains **0 Apex HTTP callouts**, **0 Remote Site Settings**, **0 Named Credentials**, **0 External Credentials**, **0 CSP Trusted Sites**, and **0 External Client Apps**. Real-time notifications (`FinOpsAlertDispatcher`) execute strictly through Salesforce's native on-platform `Messaging.CustomNotification` (`MeterWard_FinOps_Alert`) and internal `Messaging.SingleEmailMessage` to org-authorized `FinOps_Guard_Admin` recipients — zero external webhooks or off-platform relays.
- **Salesforce AppExchange BYO-DAST Exemption:** Because MeterWard has zero external web applications, zero external API endpoints, zero outbound HTTP callouts, and zero third-party cloud backends processing subscriber org data, the 2GP Managed Package qualifies for **Salesforce AppExchange Security Review's native On-Platform / BYO-DAST exemption**. All security verification is performed via static, Flow, and graph analysis (Checkmarx SAST + Salesforce Code Analyzer v5 `AppExchange` / `Recommended:Security` / `sfge` / `flow` rulesets) and least-privilege `System.runAs` Apex/LWC testing.
- **Interactive Web Simulator Privacy:** The public browser simulator at [https://joey7809.github.io/meterward-simulator/](https://joey7809.github.io/meterward-simulator/) executes 100% client-side with zero cookies, zero tracking pixels, zero analytics beacons, zero external CDN requests, and strict Content Security Policy `connect-src 'none'`.
- **GDPR / CCPA / HIPAA / SOC 2 Alignment:** Because Provider never receives, accesses, hosts, or acts as a sub-processor of subscriber production data, 100% of subscriber records remain exclusively inside the subscriber's existing Salesforce Hyperforce Trust Boundary — automatically inheriting Salesforce Shield Platform Encryption, SOC 2 Type II, ISO 27001, Private OWD, `with sharing`, and `WITH USER_MODE` CRUD/FLS controls.
- **Automated Post-Install & Storage Retention Governance:** Data retention inside the subscriber org is 100% controlled by the subscriber, supported by `FinOpsPostInstallHandler` (which initializes safe Observe-Only defaults and schedules nightly retention on fresh install) and `FinOpsStorageRetentionBatch` + `FinOpsStorageRetentionScheduler` (default 30-day Recycle-Bin-free purge for `INFO`/`WARN` telemetry and 365-day preservation for `CRITICAL` governance logs).

---

## 2. Administrative Control & Safe-by-Default Operational Boundary

- **Observe-Only Default Posture:** Every shipped `FinOps_Budget_Policy__mdt` template defaults strictly to **`MONITOR_ONLY`** (`Auto_Kill_Enabled__c = false`), and `FinOpsPostInstallHandler` initializes `FinOps_Circuit_State__c` in non-tripped Observe-Only mode. Automated enforcement (Soft Throttle, Hard Cap, 15-Minute Watchdog auto-trip via `FinOpsAnomalyWatchdogScheduler`, or Layer 2 Bot Version Deactivation via `ConnectApi.BotVersionActivation`) activates **only** when explicitly configured and armed by an authorized subscriber Salesforce System Administrator holding `FinOps_Guard_Admin`, `FinOps_Guard_Emergency_Kill`, and Salesforce's native `Manage Bots` permission.
- **Mission-Critical Workflow Safeguards:** Subscribers can designate critical checkout, clinical, emergency, or SLA-bound agents with **`Is_Allowlisted__c = true`** so both Layer 1 (`FinOpsGuardrailService` / `MeterWard_Budget_Check_Subflow`) and the 15-minute Zero-Touch Watchdog log warnings and send native alerts without ever halting live operations.
- **Subscriber Responsibility:** Subscriber retains sole administrative control over custom metadata budget thresholds, Allowlist exemptions, Watchdog scheduling, `PlatformEventSubscriberConfig` integration user assignments, scheduled retention policies, and commercial invoice or contract negotiations with Salesforce, Inc.
- **Informational Estimates, Forecasters & Rate Cards:** Pre-deploy CI/CD Credit-Diff estimates, What-If Budget Forecasts, ROI models, and Invoice Dispute Audit Packs rely on publicly published Salesforce Winter '27 Flex Credit rate cards (e.g., USD 500 per 100,000 Flex Credits; 20 cr Production / 16 cr Sandbox / 30 cr Production Voice / 24 cr Sandbox Voice) and subscriber-entered contract parameters. Actual vendor invoicing is governed solely by Subscriber's Order Form with Salesforce, Inc.

---

## 3. Limitation of Liability, Warranty Disclaimer & Governing Law

- **As-Is MIT Open-Source Utilities:** The standalone open-source `sf-credit-leak-scanner.mjs` CLI and `FinOpsLeakInspector.apex` read-only diagnostic script are provided under the **MIT License**, strictly "AS IS" without warranty of any kind, express or implied.
- **Commercial 2GP Subscription Cap:** Unless superseded by a mutually executed Master Subscription Agreement (MSA) or Design Partner Order Form, Provider's aggregate cumulative liability for any claim arising out of or relating to the commercial software shall not exceed the subscription fees actually paid by Subscriber during the twelve (12) months preceding the claim (or **USD 500** during any unpaid Pilot, Sandbox Evaluation, or NFR period). In no event shall Provider be liable for indirect, incidental, special, consequential, punitive, or lost-profit damages, or for third-party vendor consumption charges caused by subscriber misconfiguration, unguarded custom Flows/Apex, disabled circuit-breaker or Watchdog policies, or missing `PlatformEventSubscriberConfig` permissions.
- **Governing Law & Entity Jurisdiction:** Provider is **Clock & Comet Studio LLC**, a Limited Liability Company organized under the laws of the **Commonwealth of Puerto Rico, United States** (US LLC). Unless otherwise agreed in writing in an enterprise MSA, these terms are governed by the applicable federal laws of the United States and the laws of the Commonwealth of Puerto Rico, without regard to conflict-of-laws principles.

---

## 4. Independent Software & Trademark Non-Affiliation Notice

**MeterWard** and **MeterWard FinOps Guard** are independent B2B software products created by **Clock & Comet Studio LLC** (Puerto Rico / US LLC). Salesforce, AppExchange, Agentforce, Data 360, Data Cloud, Digital Wallet, Lightning, Apex, Einstein, Hyperforce, Salesforce Shield, and MuleSoft are registered trademarks or trademarks of Salesforce, Inc. **MeterWard is not affiliated with, sponsored by, or endorsed by Salesforce, Inc.**

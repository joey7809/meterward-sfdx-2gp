# MeterWard FinOps Guard — Legal Terms, Zero-Egress Privacy Policy & Liability Boundary

**Effective Date:** December 29, 2026  
**Provider:** MeterWard, a division of **Clock & Comet Studio LLC** ("Provider")  
**Applies To:** MeterWard FinOps Guard 2GP Managed Package (`fgd`), `sf-credit-leak-scanner.mjs` (MIT), `cicd-credit-diff.mjs`, and the MeterWard Interactive Web Simulator.

---

## 1. Zero-Egress Privacy Policy (Data Processing Attestation)

MeterWard FinOps Guard is engineered under a strict **Zero-Egress** architecture:
- **Zero Customer Data Collection:** Neither the Salesforce 2GP Managed Package nor the local Node.js CLI tools transmit, copy, log, or store customer CRM records, PII, prompts, credentials, or Flex Credit usage telemetry to any server owned or operated by Clock & Comet Studio LLC or any third party.
- **Zero Outbound Network Surface:** The 2GP package contains **0 HTTP callouts**, **0 Remote Site Settings**, **0 Named Credentials**, **0 External Credentials**, and **0 External Client Apps**.
- **Web Simulator Privacy:** The public interactive simulator (`meterward-simulator`) executes 100 % locally in the visitor's browser with zero cookies, zero tracking pixels, zero analytics beacons, and strict CSP `connect-src 'none'`.
- **GDPR / CCPA / HIPAA / SOC 2 Alignment:** Because Provider never receives, accesses, or acts as a sub-processor of subscriber production data, all subscriber records remain 100 % inside the subscriber's existing Salesforce Trust Boundary (inheriting Salesforce Shield, SOC 2, ISO 27001, Private OWD, and FLS controls).

---

## 2. Administrative Control & Safe Operational Boundary

- **Safe-by-Default Observe-Only Mode:** All shipped budget policies default to `MONITOR_ONLY` (`Auto_Kill_Enabled__c = false`). Enforcement actions (Soft Throttle, Hard Cap, or Layer 2 Bot Deactivation) activate **only** when explicitly configured and armed by an authorized Salesforce System Administrator holding `FinOps_Guard_Admin` and `FinOps_Guard_Emergency_Kill` permissions.
- **Subscriber Responsibility:** Subscriber retains exclusive administrative control over custom metadata budget thresholds, Allowlist exemptions (`Is_Allowlisted__c`), `PlatformEventSubscriberConfig` integration user permissions, and contract/invoice negotiations with Salesforce, Inc.
- **Informational Estimates & Rate Cards:** Pre-deploy CI/CD Credit-Diff estimates, What-If Forecasts, and ROI calculators rely on publicly published Salesforce Flex Credit rate cards (e.g., USD 500 per 100,000 Flex Credits) and subscriber-entered assumptions. Actual vendor invoicing is governed solely by Subscriber's Order Form with Salesforce, Inc.

---

## 3. Limitation of Liability & Warranty Disclaimer

- **As-Is MIT Open-Source Tools:** The standalone open-source `sf-credit-leak-scanner.mjs` CLI and `FinOpsLeakInspector.apex` diagnostic script are provided under the **MIT License**, strictly "AS IS" without warranty of any kind.
- **Commercial 2GP Subscription Cap:** Unless superseded by a mutually executed Master Subscription Agreement (MSA), Provider's aggregate cumulative liability for any claim arising out of or relating to the commercial software shall not exceed the subscription fees actually paid by Subscriber during the twelve (12) months preceding the claim (or USD 500 during any unpaid Pilot/Evaluation period). In no event shall Provider be liable for indirect, incidental, consequential, punitive, or lost-profit damages, or for third-party vendor consumption charges caused by subscriber misconfiguration, unguarded custom flows, or disabled circuit-breaker policies.

---

## 4. Independent Software & Trademark Non-Affiliation Notice

**MeterWard** is an independent software product created by **Clock & Comet Studio LLC**. Salesforce, AppExchange, Agentforce, Data 360, Data Cloud, Lightning, Apex, Einstein, and MuleSoft are registered trademarks or trademarks of Salesforce, Inc. MeterWard is **not affiliated with, sponsored by, or endorsed by Salesforce, Inc.**

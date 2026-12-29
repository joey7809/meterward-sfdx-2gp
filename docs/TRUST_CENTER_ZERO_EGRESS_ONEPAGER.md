# MeterWard FinOps Guard — Executive One-Page Security & Data Perimeter Brief

**Product:** **MeterWard FinOps Guard `v2.5.1-rc1`** (Salesforce 2GP Source Candidate — API v65.0, Namespace `fgd`)  
**Provider:** **MeterWard**, a B2B software division of **Clock & Comet Studio LLC** (Commonwealth of Puerto Rico, United States)  
**Full Technical Trust Brief & 15-Question SIG-Lite Packet:** `docs/TRUST_CENTER_ZERO_EGRESS.md`  
**Illustrative Browser Demo (Synthetic Data, CSP `connect-src 'none'`):** [https://joey7809.github.io/meterward-simulator/](https://joey7809.github.io/meterward-simulator/)

---

## 1. Honest Architectural Perimeter (At a Glance)

**Packaged 2GP Core (`force-app/`):**
- **0 outbound HTTP callouts** (`Http`, `HttpRequest`, `WebServiceCallout`, `fetch()`, `XMLHttpRequest`)
- **0 Remote Site Settings**, **0 outbound Named/External Credentials**, **0 CSP Trusted Sites**, **0 External Client Apps**
- **0 vendor-hosted runtime backends or runtime sub-processors**
- **`Private` OWD** on all 3 custom objects (`FinOps_Audit_Log__c`, `FinOps_Chargeback_Snapshot__c`, `FinOps_Invoice_Discrepancy__c`), explicit `with sharing`, `WITH USER_MODE`, `Security.stripInaccessible(...)`, and **3 least-privilege Permission Sets** (zero `ModifyAllRecords` / `ViewAllRecords`)
- **Safe-by-default `MONITOR_ONLY`** policies (`Auto_Kill_Enabled__c = false`) + `Is_Allowlisted__c` critical-workflow protection

**Separate Operational Destinations Explicitly Disclosed (`MW-21`):**
1. **Salesforce Native Email & Push Notifications:** `Messaging.SingleEmailMessage` and `Messaging.CustomNotification` (`MeterWard_FinOps_Alert`) traverse Salesforce's native email relays and desktop/mobile push channels (e.g., APNs/FCM via Salesforce Mobile) with minimized non-PII operational payloads.
2. **User-Initiated Exports:** Browser downloads of Estimated Cost Allocation CSVs, Potential Discrepancy Review Packs (JSON/Markdown), or copied Executive Briefs move to the user's local device and chosen downstream systems.
3. **Local Developer CLI & CI/CD Runners (`LICENSE-MIT-CLI.txt`):** `sf-credit-leak-scanner.mjs` and `cicd-credit-diff.mjs` run on customer workstations or CI runners (authenticated `sf` CLI calls in `--target-org` mode communicate directly with customer Salesforce orgs).
4. **Public Static Web Simulator:** Served via GitHub Pages (`connect-src 'none'`); standard web/CDN asset access logs apply; uses synthetic fixtures only.
5. **Future Support & Commercial Contracting:** Voluntary support tickets, anonymized diagnostics, time-bounded Salesforce Subscriber Support Login Access, and commercial invoicing occur through standard business channels outside the 2GP runtime.

---

## 2. Current Verification & Compliance Status (Zero Overstatements)

| Gate / Attestation | Current Honest Status (`v2.5.1-rc1`) |
| :--- | :--- |
| **AppExchange Security Review & Checkmarx SAST** | **PENDING** Partner Security Portal submission and review (not yet approved for commercial Production AppExchange distribution). |
| **AppExchange DAST Scope** | **PENDING** Salesforce confirmation (zero external APIs in packaged core means external-endpoint DAST may not apply, but no exemption is guaranteed in advance). |
| **Vendor SOC 2 Type II / ISO 27001** | **Not held** by Clock & Comet Studio LLC. Customer records stored inside Salesforce remain under the customer's Salesforce org controls — **no "inherited SOC 2" claim** is made. |
| **Salesforce Code Analyzer v5 (Run #7 Baseline)** | `0` Sev-1, `0` Sev-2, `29` Sev-3, `13` Sev-4 (`42` notices classified individually in `docs/CHECKMARX_FALSE_POSITIVE_GUIDE.md`). `0` SFGE findings does **not** prove 100% path coverage. |
| **Automated Test Coverage** | LWC JavaScript Jest: **`99.39%` statements** (Run #7). **Apex test coverage: `PENDING_LIVE_ORG`** (must be verified in an authorized Salesforce org). |
| **Guided Sandbox Setup Time** | **15–30 minutes guided setup** (`FinOpsPostInstallHandler` automates initial org defaults & nightly retention; manual admin setup required for Permission Sets, Sharing Rules, `PlatformEventSubscriberConfig`, policy calibration, and optional Watchdog/Subflow wiring). |

---

## 3. Recommended InfoSec Evaluation Sequence (Zero Risk to Production)

1. **Inspect Standalone MIT CLI (`0` org writes):** Audit `scripts/sf-credit-leak-scanner.mjs` and `scripts/cicd-credit-diff.mjs` locally on an SFDX repository or anonymized fixture.
2. **Deploy `v2.5.1-rc1` Strictly in an Isolated Sandbox:** Keep all `FinOps_Budget_Policy__mdt` records in **`MONITOR_ONLY`**, bind `PlatformEventSubscriberConfig` to a dedicated integration user, and validate negative-role permissions (`Admin` vs. `Auditor` vs. `Runtime_User`).
3. **Verify Live Telemetry & Latency Before Any Enforcement:** Confirm real Digital Wallet / Data 360 DLO reconciliation, concurrent reservation behavior, end-to-end latency (p50/p95/p99), and alert delivery inside the target Sandbox before considering Production rollout post-Security Review.

---

*Independent Software Notice: **MeterWard** / **MeterWard FinOps Guard** is an independent B2B software division of **Clock & Comet Studio LLC** (Commonwealth of Puerto Rico, United States). Salesforce, AppExchange, Agentforce, Data 360, Data Cloud, Digital Wallet, Lightning, Apex, Hyperforce, Shield, and MuleSoft are trademarks of Salesforce, Inc. MeterWard is not affiliated with, sponsored by, or endorsed by Salesforce, Inc.*

# MeterWard FinOps Guard (Salesforce 2GP — API v65.0)

**Independent Salesforce Agentforce & Data 360 FinOps Firewall, Storage-Safe Telemetry Engine, Pre-Deploy CI/CD Credit-Diff Gate & 60-Second Zero-Egress Leak Scanner.**

- **100 % Native On-Platform Zero-Egress:** Zero Remote Site Settings, zero outbound Named Credentials, zero HTTP callouts (`connect-src 'none'`). Qualifies for **full BYO-DAST exemption** in Salesforce AppExchange Security Review.
- **Safe-by-Default Operational Posture:** All shipped `FinOps_Budget_Policy__mdt` templates ship in **`MONITOR_ONLY` (Observe & Alert Only)** with `Auto_Kill_Enabled__c = false` and support **`Is_Allowlisted__c`** critical-workflow protection.
- **Winter '27 Rate Card & Sandbox Leak Guard:** Auto-detects Sandbox orgs via zero-SOQL `DomainParser` (`16` credits/action standard, `24` credits/action voice draining the production pool) alongside Production (`20` / `30` cr) and Data 360 multipliers (`60` / `75,000` / `250,000` cr/1M).
- **2 KB/Record Salesforce Storage Protection:** `FinOpsStorageRetentionBatch` + `FinOpsStorageRetentionScheduler` prune `INFO` telemetry after `30` days (preserving `CRITICAL` governance logs `365` days) and immediately invoke `Database.emptyRecycleBin()` to prevent Recycle Bin bloat.

## Repository Layout
- `force-app/main/default/classes/` — Layer 1 Inline Guardrail (`<50ms`, 0 extra Flex Credits), Layer 2 Autonomous Kill-Switch (`~1-3s`), Layer 3 Forensic Telemetry & Invoice Auditor, CFO Chargeback Queueable, Storage Retention Batch/Scheduler, and Apex Unit Tests.
- `force-app/main/default/lwc/` — 4 SLDS 2 Lightning Web Components (`finOpsCommandCenter`, `agentCircuitBreakerCard`, `cfoChargebackMatrix`, `invoiceDisputeAuditor`) + Jest suites.
- `scripts/sf-credit-leak-scanner.mjs` — Open-source MIT 60-second Zero-Egress credit leak scanner (generates offline executive HTML + JSON reports).
- `scripts/cicd-credit-diff.mjs` — Zero-Egress Pre-Deploy GitHub PR Credit-Diff Gate (`PASS` / `WARN` / `BLOCK`).
- `scripts/static-security-audit.mjs` & `scripts/test-cli-tools.mjs` — Automated AppExchange Security Review pre-flight & CLI test harness.
- `scripts/deploy-and-verify-org.ps1` — 1-click free Salesforce Developer Edition org deploy & live Apex test runner.
- `docs/` — 15-Minute Installation Guide (`INSTALL_GUIDE_15MIN.md`), InfoSec Zero-Egress Trust Center (`TRUST_CENTER_ZERO_EGRESS_ONEPAGER.md`), Legal Terms & Privacy (`LEGAL_TERMS_AND_ZERO_EGRESS_PRIVACY.md`), and Live Cloud Build Evidence (`CLOUD_BUILD_VERIFICATION_EVIDENCE_v2.2.md`).
- `cloudbuild.yaml` — USD 0/month Google Cloud Build pipeline executing all security, ESLint, SLDS 2, Jest Coverage, CLI Regression, and official **Salesforce Code Analyzer v5 (PMD + SFGE + AppExchange)** gates in the cloud.

## Local Verification Commands (USD 0)
```bash
npm install
npm run security:audit
npm run lint
npm run lint:slds
npm run test:unit:coverage
npm run test:cli
```

## Google Cloud Build CI/CD Verification (USD 0/mo Free Tier — 2,500 min/mo)
```powershell
gcloud builds submit . --config=cloudbuild.yaml --project=clock-and-comet-android-qa --region=global
```

## Live Salesforce Developer Edition Deploy (1-Click, USD 0)
```powershell
.\scripts\deploy-and-verify-org.ps1 -OrgAlias meterward-dev -ScheduleRetention
```

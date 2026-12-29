# MeterWard FinOps Guard v2.5.0 — Direct HTTPS Audit Index (Zero-Intermediary Access)

**Publisher:** Clock & Comet Studio LLC (Puerto Rico / US LLC)  
**Product:** MeterWard FinOps Guard `v2.5.0` — 100 % Native Salesforce 2GP Zero-Egress Agentforce & Data 360 FinOps Firewall  
**GitHub Monorepo (Public Read-Only for Independent Audit):** https://github.com/joey7809/meterward-sfdx-2gp  
**Live Interactive Simulator (GitHub Pages):** https://joey7809.github.io/meterward-simulator/  
**Simulator Source Repo:** https://github.com/joey7809/meterward-simulator  
**Google Drive Full Project Folder (Viewer / Anyone with Link):** https://drive.google.com/drive/folders/1h1BdvdiH6vzh783V67yMcjeyporcWg4c  
**Google Cloud Build Run #7 (`900cce2e-fba3-45c7-844f-97a6caf713fd`, `SUCCESS`, `11m 24s`, `USD 0`):** Mirrored verbatim below in `docs/cloudbuild-run7/` so external auditors can read every artifact directly over plain HTTPS without Google Cloud Console login.

---

## 1. Direct Raw HTTPS Links — Google Cloud Build Run #7 Evidence (Official Salesforce Code Analyzer v5)

- **Code Analyzer v5 Summary & Violations JSON:** https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/docs/cloudbuild-run7/code-analyzer-results.json
- **Code Analyzer v5 Exit Code (`0`):** https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/docs/cloudbuild-run7/code-analyzer-exit-code.txt
- **Static Security Audit Log (`0 violations across 238 files`):** https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/docs/cloudbuild-run7/static-security-audit.log
- **Salesforce SLDS 2 Linter Log (`0 errors, 0 warnings`):** https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/docs/cloudbuild-run7/slds-linter.log
- **LWC Jest Coverage Log (`99.39% Stmts / 97.62% Branches / 25/25 PASS`):** https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/docs/cloudbuild-run7/jest-coverage.log
- **CLI & Red-Team Test Log (`10/10 PASS`):** https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/docs/cloudbuild-run7/cli-tests.log
- **CI/CD Pre-Deploy Credit-Diff Report (`46/46 PROTECTED`):** https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/docs/cloudbuild-run7/cloudbuild-credit-diff.md
- **Executive Cloud Build v2.5 Verification Doc:** https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/docs/CLOUD_BUILD_VERIFICATION_EVIDENCE_v2.5.md

---

## 2. Direct Raw HTTPS Links — Core Apex 2GP, Flow & Permission Sets (`force-app/main/default/`)

### Layer 1–3 Circuit Breaker, Telemetry, Chargeback & Forensic Audit
- `FinOpsGuardrailService.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/FinOpsGuardrailService.cls
- `FinOpsGuardrailEvaluator.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/FinOpsGuardrailEvaluator.cls
- `FinOpsGuardrailDecisionHelper.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/FinOpsGuardrailDecisionHelper.cls
- `FinOpsGuardrailCacheHelper.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/FinOpsGuardrailCacheHelper.cls
- `FinOpsGuardrailControlHelper.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/FinOpsGuardrailControlHelper.cls
- `FinOpsGuardrailPolicyHelper.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/FinOpsGuardrailPolicyHelper.cls
- `FinOpsGuardrailRuntimeHelper.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/FinOpsGuardrailRuntimeHelper.cls
- `AgentKillSwitchQueueable.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/AgentKillSwitchQueueable.cls
- `ConnectApiBotActivationGateway.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/ConnectApiBotActivationGateway.cls
- `DigitalWalletTelemetryService.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/DigitalWalletTelemetryService.cls
- `DefaultSqlQueryGateway.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/DefaultSqlQueryGateway.cls
- `CfoChargebackQueueable.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/CfoChargebackQueueable.cls
- `InvoiceDisputeAuditService.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/InvoiceDisputeAuditService.cls
- `FinOpsCommandController.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/FinOpsCommandController.cls
- `FinOpsStorageRetentionBatch.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/FinOpsStorageRetentionBatch.cls

### v2.5.0 Zero-Touch Add-Ons (Native Alerts, 15m Watchdog, InstallHandler & Prebuilt Subflow)
- `FinOpsAlertDispatcher.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/FinOpsAlertDispatcher.cls
- `FinOpsAlertDeliveryHelper.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/FinOpsAlertDeliveryHelper.cls
- `FinOpsAnomalyWatchdogScheduler.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/FinOpsAnomalyWatchdogScheduler.cls
- `FinOpsWatchdogHelper.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/FinOpsWatchdogHelper.cls
- `FinOpsPostInstallHandler.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/FinOpsPostInstallHandler.cls
- `MeterWard_Budget_Check_Subflow.flow-meta.xml`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/flows/MeterWard_Budget_Check_Subflow.flow-meta.xml
- `MeterWard_FinOps_Alert.notiftype-meta.xml`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/notificationtypes/MeterWard_FinOps_Alert.notiftype-meta.xml
- `FinOpsV25AddonsTest.cls`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/classes/FinOpsV25AddonsTest.cls

### Permission Sets & LWC SLDS 2 Components
- `FinOps_Guard_Admin`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/permissionsets/FinOps_Guard_Admin.permissionset-meta.xml
- `FinOps_Guard_Auditor`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/permissionsets/FinOps_Guard_Auditor.permissionset-meta.xml
- `FinOps_Guard_Runtime_User`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/permissionsets/FinOps_Guard_Runtime_User.permissionset-meta.xml
- `finOpsCommandCenter.js`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/lwc/finOpsCommandCenter/finOpsCommandCenter.js
- `agentCircuitBreakerCard.js`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/lwc/agentCircuitBreakerCard/agentCircuitBreakerCard.js
- `cfoChargebackMatrix.js`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/lwc/cfoChargebackMatrix/cfoChargebackMatrix.js
- `invoiceDisputeAuditor.js`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/force-app/main/default/lwc/invoiceDisputeAuditor/invoiceDisputeAuditor.js

---

## 3. Direct Raw HTTPS Links — CLI Tools, CI/CD, Security & Legal Docs

- `README.md`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/README.md
- `cloudbuild.yaml`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/cloudbuild.yaml
- `scripts/sf-credit-leak-scanner.mjs`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/scripts/sf-credit-leak-scanner.mjs
- `scripts/cicd-credit-diff.mjs`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/scripts/cicd-credit-diff.mjs
- `scripts/static-security-audit.mjs`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/scripts/static-security-audit.mjs
- `scripts/deploy-and-verify-org.ps1`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/scripts/deploy-and-verify-org.ps1
- `docs/TRUST_CENTER_ZERO_EGRESS.md`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/docs/TRUST_CENTER_ZERO_EGRESS.md
- `docs/LEGAL_TERMS_AND_ZERO_EGRESS_PRIVACY.md`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/docs/LEGAL_TERMS_AND_ZERO_EGRESS_PRIVACY.md
- `docs/CHECKMARX_FALSE_POSITIVE_GUIDE.md`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/docs/CHECKMARX_FALSE_POSITIVE_GUIDE.md
- `docs/INSTALL_GUIDE_15MIN.md`: https://raw.githubusercontent.com/joey7809/meterward-sfdx-2gp/main/docs/INSTALL_GUIDE_15MIN.md

---

## 4. Direct Google Drive Viewer Links (Read-Only, Anyone with Link)

- **Root Project Folder:** https://drive.google.com/drive/folders/1h1BdvdiH6vzh783V67yMcjeyporcWg4c
- **GTM, AppExchange Listing, Battlecard & 15 Outreach Messages:** https://drive.google.com/drive/folders/1kVW8D4R_a-R8Bny4WM3uJc7W1kWFfNqg
- **AppExchange HD Media Pack (`1 PDF + 8 PNGs`):** https://drive.google.com/drive/folders/1GHYzr4HpWeVuPnlGg17CgrlqRCOtc4bZ
- **Prospect Lists, SF Dev Setup Guide, PR Legal Checklist & Verified ZIP:** https://drive.google.com/drive/folders/1CAxLqOlvnyT5YlMDH3RTM7h9LCFy7SGq
- **Executive One-Pager Brochure PDF (`v2.5.0`):** https://drive.google.com/file/d/18OWpoX1X9RTPJrn3LXUTOlXhcFX7-Ezp/view
- **Monorepo Verified ZIP (`v2.5.0`):** https://drive.google.com/file/d/1l6m08ND1zs0q_4KaCqheRbJb0BaacWLm/view

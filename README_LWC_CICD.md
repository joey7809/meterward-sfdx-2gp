# MeterWard v2 — SLDS 2 / Cosmos LWC Suite, Jest Tests, Security Review CI/CD & Pre-Deploy Credit-Diff Gate

**Architecture:** 100% On-Platform Salesforce 2GP (`fgd` namespace placeholder, API `v65.0`, Zero-Egress — zero external callouts, zero Named Credentials, zero Remote Site Settings) + Pure Node.js Pre-Deploy CI/CD FinOps Gate (Anti-Sherlocking Moat #1).

---

## 1. Delivered Components (SLDS 2 / Cosmos Compliant)

All 4 Lightning Web Components strictly use SLDS 2 global styling hooks (`--slds-g-*`), modern single-underscore utility classes (`slds-p-around_medium`), zero deprecated SLDS 1 (`--lwc-*`) tokens, zero `.slds-*` class overrides, zero `innerHTML`/`lwc:dom="manual"`, and OWASP CSV formula injection neutralization.

| Component | Purpose | Apex Controller Contract (`FinOpsCommandController`) |
| :--- | :--- | :--- |
| **`finOpsCommandCenter`** | Executive KPI dashboard (live burn rate in Flex Credits & USD/hr, daily cap utilization, projected monthly spend, Digital Wallet balance), 3-Layer Circuit-Breaker health strip, timeframe selector (`24H`/`7D`/`30D`/`QTD`), active alerts, and embedded Agentforce fleet grid. | `getCommandCenterSummary(timeframe)`, `getAgentCircuitCards()` |
| **`agentCircuitBreakerCard`** | Per-agent `BotDefinition` quota card (hourly actions & daily Flex Credits), honest latency badges (`<50ms` inline guardrail / `~1-3s` bot deactivation), accessible confirmation modal for 1-click Emergency Kill-Switch & Re-Arm. | `getAgentCircuitCards()`, `triggerEmergencyKillSwitch(botApiName, botVersionId, reason)`, `resetCircuitBreaker(botApiName, justification)` |
| **`cfoChargebackMatrix`** | Interactive Department/BU cost allocation table, annualized contract comparator (**Flex Credits PayGo vs Data 360 Profile Pricing vs AELA**), and OWASP-safe NetSuite / SAP FOCUS 1.0 CSV export. | `getChargebackMatrix(billingPeriod)`, `exportChargebackCsv(billingPeriod)`, `runChargebackNow(billingPeriod)` |
| **`invoiceDisputeAuditor`** | Forensic ledger comparing invoiced Flex Credits vs Order Form terms, automated **CXI / Data 360 Double-Billing anomaly detection banner**, and 1-click SHA-256 Forensic Dispute Evidence Packet generator (`.md` + `.json` download). | `getInvoiceDiscrepancies(invoicePeriod)`, `generateDisputeEvidencePacket(discrepancyIds, orderFormRef)` |

---

## 2. Jest Unit Test Suite (`@salesforce/sfdx-lwc-jest`)

Located in `force-app/main/default/lwc/<component>/__tests__/*.test.js` with `package.json`, `jest.config.js` (85% coverage gate), and `.eslintrc.json`:
- `finOpsCommandCenter.test.js`: KPI rendering, 3-layer honest latency strip, timeframe wire updates, `refreshApex` orchestration, healthy empty state, Apex error handling.
- `agentCircuitBreakerCard.test.js`: Quota bars, honest `<50ms` / `~1-3s` badges, Emergency Kill-Switch modal + `circuitaction` event, Re-Arm flow, `Manage Bots` permission guard, standalone wire loading, error alerts.
- `cfoChargebackMatrix.test.js`: Pricing comparator (`PROFILE_PRICING` highlight), search filter, OWASP CSV formula neutralization (`=Sales Ops` -> `'=Sales Ops`), `runChargebackNow`, wire errors.
- `invoiceDisputeAuditor.test.js`: CXI/Data 360 double-billing banner detection, severity filter, Forensic Dispute Packet generation + Markdown/JSON download verification, error handling.

Run locally:
```bash
npm ci
npm run lint:slds
npm run lint
npm test -- --coverage
```

---

## 3. GitHub Actions CI/CD Security Review Workflow (USD 0/month)

File: `.github/workflows/ci-security-review.yml`

1. **`code-analyzer-v5`**: Runs `forcedotcom/run-code-analyzer@v2` with `--rule-selector AppExchange --rule-selector Recommended:Security --rule-selector sfge --rule-selector flow`, outputs SARIF + HTML evidence for AppExchange Security Review, uploads SARIF to GitHub Code Scanning.
2. **`slds2-linter`**: Runs `@salesforce-ux/slds-linter` + `@salesforce/eslint-config-lwc` to verify Cosmos / SLDS 2 readiness.
3. **`lwc-jest-tests`**: Runs `sfdx-lwc-jest --ci --coverage` and uploads coverage artifacts.
4. **`finops-credit-diff-gate`**: Runs `node scripts/cicd-credit-diff.mjs` on PR diffs (`--git-diff origin/<base>`), automatically posts/updates an executive FinOps Credit-Diff Markdown comment on the Pull Request, and **BLOCKS merge (`exit 1`)** if unmitigated Flex Credit burn exceeds policy.
5. **`org-deploy-test` (Conditional USD 0/month)**: Automatically activates the moment `SFDX_AUTH_URL` of a free Salesforce Developer Edition org is added to repository secrets (`sf project deploy start --test-level RunLocalTests --dry-run` on PRs, full deploy on `main`).

---

## 4. Pre-Deploy CI/CD Credit-Diff Estimator (`scripts/cicd-credit-diff.mjs`)

Pure Node.js (`>= 20`) zero-dependency, **100% Zero-Egress** CLI executable today on GitHub Actions, Gearset, Copado, GitLab CI, or local developer machines.

### Rules Detected Pre-Deploy
- **`RULE-01-TRIGGER-TRAP-10X`**: Detects `@InvocableMethod`, Record-Triggered Flows, Triggers, and `GenAiFunction` targets cascading DML/Flows that jump metering from **2 Flex Credits (USD 0.01)** to **20 Flex Credits (USD 0.10)** (10x multiplier).
- **`RULE-02-ASYNC-RECURSION-LOOP`**: Detects Flow `<loops>` invoking `generatePromptResponse`/Apex, `Queueable` self-chaining, `System.enqueueJob` / `EventBus.publish` inside loops, and unbounded `PromptTemplate` grounding.
- **`RULE-03-AGGRESSIVE-DATASTREAM`**: Detects Data 360 `DataStream` schedules (`EVERY_5_MINUTES` / `EVERY_15_MINUTES` / `HOURLY`) running `FULL_REFRESH` 24/7 burning idle credits.
- **`RULE-04-MISSING-FINOPS-GUARDRAIL`**: Verifies credit-bearing Apex/Flows/Triggers invoke `FinOpsGuardrailService.checkBudget()` (or Flow action `evaluateGuardrail`) for Layer 1 `<50ms` protection at 0 extra Flex Credits.

### Quick Start
```bash
# Run on included realistic PR fixtures (returns exit code 1 -> BLOCK)
node scripts/cicd-credit-diff.mjs --dir samples --output SAMPLE_PR_CREDIT_DIFF_REPORT.md

# Verify a properly guarded Apex action (returns exit code 0 -> PASS)
node scripts/cicd-credit-diff.mjs --files samples/safe-wrapped-action.cls

# Run on a live GitHub Pull Request diff
node scripts/cicd-credit-diff.mjs --git-diff origin/main --output pr-credit-diff.md --json pr-credit-diff.json
```

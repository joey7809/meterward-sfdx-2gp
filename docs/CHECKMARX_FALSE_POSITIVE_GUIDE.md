# AppExchange Security Review — Checkmarx & Code Analyzer v5 Evidence & False-Positive Preparation Guide

**Package:** MeterWard FinOps Guard Core `v2.5.1-rc1` (2GP Source Candidate, Namespace `fgd`, API v65.0)  
**Provider:** **MeterWard**, a B2B software division of **Clock & Comet Studio LLC** (Commonwealth of Puerto Rico, United States)  
**Review Status:** **PRE-SUBMISSION PREPARATION** — AppExchange Security Review, Checkmarx SAST review, and DAST scope determination are **PENDING** formal submission through the Salesforce Partner Security Portal. This document does **not** represent Salesforce approval, certification, or a granted DAST exemption.  
**Scanners Covered:** Checkmarx SAST (Partner Security Portal — pending submission), Salesforce Code Analyzer v5 (`AppExchange`, `Recommended:Security`, `pmd`, `sfge`, `flow`, `eslint`, `retire-js`, `regex`)

---

## 1. Executive Security & Data Perimeter Summary (`MW-21`)

MeterWard FinOps Guard Core `v2.5.1-rc1` executes its packaged Apex, Flow, and LWC business logic inside the subscriber's Salesforce org with **zero outbound HTTP callouts** and **zero vendor-hosted runtime backends**. At the same time, the full operational perimeter distinguishes the packaged runtime core from separate customer-controlled channels:

| Security / Perimeter Domain | Current Verification Status | Technical Evidence & Scope Boundary |
| :--- | :--- | :--- |
| **Packaged Core Outbound HTTP Callouts** | **0 Detected (Static Audit)** | Zero references to `Http`, `HttpRequest`, `HttpResponse`, `WebServiceCallout`, `callout:`, `fetch()`, `XMLHttpRequest`, or `WebSocket` across packaged Apex classes, Flows (`MeterWard_Budget_Check_Subflow`), and LWCs in `force-app/`. |
| **Remote Site Settings / Named Credentials / ECA** | **0 Packaged** | No `remoteSiteSettings`, `namedCredentials`, `externalCredentials`, `cspTrustedSites`, `connectedApps`, or `extlClntApp*` metadata exists in `force-app/`. |
| **Separate Operational Destinations (`MW-21`)** | **Explicitly Documented** | Separate from packaged HTTP callouts, data can traverse: (1) Salesforce native email (`Messaging.SingleEmailMessage`) and desktop/mobile push notifications (`Messaging.CustomNotification`) routed via Salesforce messaging relays; (2) user-initiated browser exports (CSV, JSON, Markdown, Print-to-PDF); (3) local developer CLI / CI/CD runners (`scripts/*.mjs` and customer `sf` CLI sessions); (4) GitHub Pages static web hosting for the illustrative public simulator; and (5) voluntary future support tickets or subscriber support login grants. |
| **DAST Scope Determination** | **PENDING Partner Security Portal** | Because the packaged 2GP core contains zero off-platform web apps, zero external APIs, and zero outbound HTTP callouts, external-endpoint DAST may not apply to the on-platform package core. **Final DAST scoping must be confirmed by Salesforce during Partner Security Portal intake** — this guide does not claim a pre-approved or guaranteed BYO-DAST exemption. |
| **Sharing Model** | **Explicit `with sharing`** | Production Apex classes explicitly declare `with sharing` (with `InstallHandler` visibility aligned to 2GP managed package compilation requirements under `MW-03`). |
| **Object OWD Sharing** | **`Private` OWD** | `FinOps_Audit_Log__c`, `FinOps_Chargeback_Snapshot__c`, and `FinOps_Invoice_Discrepancy__c` deploy with `<sharingModel>Private</sharingModel>` and `<externalSharingModel>Private</externalSharingModel>`. |
| **Safe-by-Default Operational Posture** | **`MONITOR_ONLY` Default** | Shipped `FinOps_Budget_Policy__mdt` records deploy with `Action_Mode__c = MONITOR_ONLY` and `Auto_Kill_Enabled__c = false`, plus `Is_Allowlisted__c` exemptions. |
| **CRUD / FLS Enforcement** | **Defense-in-Depth** | Explicit `Schema.sObjectType` / field checks, `WITH USER_MODE` / `AccessLevel.USER_MODE`, and `Security.stripInaccessible(...)`. Live negative-role verification across `Runtime`, `Auditor`, and `Admin` personas is **PENDING_LIVE_ORG**. |
| **Least-Privilege RBAC** | **3 Permission Sets (0 ModifyAll/ViewAll)** | `FinOps_Guard_Admin`, read-only `FinOps_Guard_Auditor`, and least-privilege `FinOps_Guard_Runtime_User` (zero `ModifyAllRecords` or `ViewAllRecords`). |
| **Static Scan & Test Coverage Honesty** | **Historical Run #7 Baseline (`main`) / Candidate CI Verified (`fix/mw-audit-remediation`) / Live Org Pending** | Historical `v2.5.0` Run #7 baseline (`main` `5facf300`, Code Analyzer v5 `0.54.0`, `sfge 0.26.0`, `--severity-threshold 2`): `0` Sev-1, `0` Sev-2, `29` Sev-3, `13` Sev-4 (`42` total notices). Candidate `v2.5.1-rc1` static scans (`cloudbuild.yaml`) re-verify `0` Sev-1/Sev-2, ESLint, SLDS 2, LWC Jest, and CLI suites on every remediation commit. **Note:** `0` SFGE rows does **not** prove 100% path exploration. LWC Jest coverage measures **JavaScript only**; **Apex test coverage is `PENDING_LIVE_ORG`**. |

---

## 2. Class & Flow Security Control Inventory

| Apex / Flow Artifact | Sharing | SOQL / DML Security Controls | Operational Controls & Notes |
| :--- | :--- | :--- | :--- |
| `FinOpsGuardrailService.cls` | `with sharing` | Zero-SOQL metadata reads (`getAll()` on `__mdt`); administrative reset/control methods enforce `FeatureManagement.checkPermission('FinOps_Guard_Emergency_Kill')`, `Schema` CRUD checks, `Security.stripInaccessible`, and `AccessLevel.USER_MODE`. | Platform Cache keys hashed with SHA-256 into deterministic alphanumeric keys. Flow `@InvocableMethod` contracts and public/global 2GP surface verified under `MW-02` / `MW-03`. |
| `MeterWard_Budget_Check_Subflow.flow-meta.xml` | Inherited / Apex `with sharing` | Zero direct SOQL/DML in Flow; delegates to `@InvocableMethod FinOpsGuardrailService.evaluateGuardrail`. | Autolaunched Flow (API v65.0). Fault handling must preserve non-blocking Observe-Only posture (`MW-04`) and avoid exposing raw technical fault text to end users. |
| `FinOpsAlertDispatcher.cls` & `FinOpsAlertDeliveryHelper.cls` | `with sharing` | Queries `CustomNotificationType` and `PermissionSetAssignment` (`FinOps_Guard_Admin`) with `WITH USER_MODE` + `Security.stripInaccessible`; zero HTTP callouts. | Dispatches native `Messaging.CustomNotification` (`MeterWard_FinOps_Alert`) and optional `Messaging.SingleEmailMessage`. Payload minimized to operational thresholds/bot identifiers (no PII or prompts). Requires authorized `PlatformEventSubscriberConfig` user (default `Automated Process` does not support trigger email delivery). |
| `FinOpsAnomalyWatchdogScheduler.cls` & `FinOpsWatchdogHelper.cls` | `with sharing` | Queries `CronTrigger` `WITH USER_MODE` for idempotent scheduling (`MeterWard_Watchdog_00/_15/_30/_45`); audit inserts guarded by `Schema.isCreateable()` + `Security.stripInaccessible` + `AccessLevel.USER_MODE`. | Scheduled every 15 minutes (actual detection lag depends on upstream Digital Wallet / Data 360 freshness). Respects `MONITOR_ONLY` and `Is_Allowlisted__c`; suspends enforcement if upstream telemetry fails. |
| `FinOpsPostInstallHandler.cls` | `with sharing` *(2GP `InstallHandler`)* | Initializes `FinOps_Circuit_State__c` org default (`Is_Tripped__c = false`) with `Schema` CRUD checks + `Security.stripInaccessible` + `AccessLevel.USER_MODE`; schedules `FinOpsStorageRetentionScheduler`. | Wired via `sfdx-project.json` `postInstallScript` (`MW-03`); reports partial/degraded setup truthfully rather than masking failed DML or scheduling; zero outbound calls. |
| `ConnectApiBotActivationGateway.cls` | `with sharing` | Permission lookup uses `Database.queryWithBinds(..., AccessLevel.USER_MODE)` with strict bind map (`:targetUserId`), fail-closed on exception. | Invokes native `ConnectApi.BotVersionActivation.updateVersionStatus` only when authorized. Must verify pre/post `BotVersion` state via query (`MW-11`); live org verification pending. |
| `AgentKillSwitchQueueable.cls` | `with sharing` | Bulk `FinOps_Audit_Log__c` insert and durable state updates guarded by `Schema` checks, `Security.stripInaccessible`, and `AccessLevel.USER_MODE` outside loops; implements `System.Finalizer`. | Must independently revalidate policy mode, allowlist status, active `BotVersion`, and authorization before acting (`MW-06`). Logs `BOT_DEACTIVATION_SKIPPED` if permission or authorization is absent. |
| `FinOpsCircuitTripTriggerHandler.cls` | `with sharing` | Zero SOQL/DML; deduplicates events before enqueuing `AgentKillSwitchQueueable` guarded by `Limits.getQueueableJobs()`, then triggers `FinOpsAlertDispatcher`. | Must run under an authorized `PlatformEventSubscriberConfig` integration user and track partial enqueue/publish failures (`MW-12`). |
| `FinOpsUsagePulseTriggerHandler.cls` | `with sharing` | Checks `Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()`, aggregates batch in memory, executes bulk `Security.stripInaccessible` + `Database.insert(..., false, AccessLevel.USER_MODE)`. | Separates telemetry logging from privileged deactivation orders (`MW-06`, `MW-12`). |
| `DefaultSqlQueryGateway.cls` | `with sharing` | Native on-platform Data Cloud / Digital Wallet query invocation; zero external HTTP callouts. | `validateReadOnlyTelemetrySql` enforces single `SELECT ... FROM TenantEnrichedUsageEvent__dll` and rejects 13 DDL/DML/comment/union tokens. `isSafeIdentifier` validates `[A-Za-z0-9_\-]{1,80}`. Live API contract & DLO schema validation pending authorized Data 360 org (`MW-07`). |
| `DigitalWalletTelemetryService.cls` | `with sharing` | Delegates queries through `ISqlQueryGateway`. | Uses strongly typed `Date` ISO formatting (`YYYY-MM-DD`) and `isSafeIdentifier` filter validation. Must distinguish zero measured consumption from API error, missing permission, or stale telemetry (`MW-07`, `MW-08`). |
| `CfoChargebackQueueable.cls` | `with sharing` | Fallback SOQL and upsert enforce `Schema` checks, `WITH USER_MODE`, and `Security.stripInaccessible`; implements `System.Finalizer`. | `generateFocusCsv` neutralizes OWASP CSV Formula Injection (`=`, `+`, `-`, `@`, `\t`, `\r`) via leading `'` and applies RFC 4180 escaping. Output labeled **Estimated Cost Allocation CSV** until full FOCUS 1.0 & ERP import validation completes (`MW-19`). |
| `InvoiceDisputeAuditService.cls` | `with sharing` | Discrepancy persistence and packet queries enforce `Schema` checks, `WITH USER_MODE`, and `Security.stripInaccessible`. | Computes SHA-256 field-set digest (`Evidence_Hash__c`) via `Crypto.generateDigest('SHA-256', ...)`. Output labeled **Potential Discrepancy Pending Human & Contractual Review** (`MW-20`). |
| `FinOpsCommandController.cls` | `with sharing` | Every SOQL/mutation enforces `Schema` checks, `WITH USER_MODE`, `Security.stripInaccessible`, and `FinOps_Guard_Emergency_Kill` for control actions. | Top-level LWC DTO serialization (`MW-22`); all exceptions sanitized via `buildSafeAuraException` without exposing raw stack traces. |
| `FinOpsStorageRetentionBatch.cls` & `FinOpsStorageRetentionScheduler.cls` | `with sharing` | Selective `CreatedDate` query with `WITH USER_MODE`; `Database.delete(..., false, AccessLevel.USER_MODE)` + `Database.emptyRecycleBin(...)` guarded by `Schema.isDeletable()` and `FinOps_Guard_Emergency_Kill`. | Protects 2 KB/record Data Storage while safeguarding unclosed accounting periods and active dispute holds (`MW-18`). |

---

## 3. Ready-to-Paste False-Positive & Notice Justifications (Partner Security Portal)

Submit the following technical justifications alongside fresh Checkmarx SAST and Salesforce Code Analyzer v5 reports generated against the final 2GP candidate commit.

### FP-01: Dynamic SOQL Flag in `ConnectApiBotActivationGateway.hasManageBotsPermission`
- **Flagged Rule:** `ApexSOQLInjection` / `SOQL Injection` (Checkmarx heuristic on `Database.queryWithBinds`)
- **File & Method:** `ConnectApiBotActivationGateway.cls`, method `hasManageBotsPermission(Id userId)`
- **Technical Justification:**
  1. The query string is a **compile-time constant literal** with zero string concatenation:
     `'SELECT Id FROM PermissionSetAssignment WHERE AssigneeId = :targetUserId AND PermissionSet.PermissionsManageBots = true LIMIT 1'`.
  2. Dynamic `Database.queryWithBinds` is required solely so the package compiles and installs in orgs where the Einstein Bots schema field `PermissionSet.PermissionsManageBots` is not provisioned; field existence is verified first via `Schema.SObjectType.PermissionSet.fields.getMap().containsKey('permissionsmanagebots')`.
  3. The only runtime input (`userId`) is strongly typed as `Id`, bound via `:targetUserId`, and executed in `AccessLevel.USER_MODE`.

### FP-02: Read-Only Telemetry SQL Construction in `DigitalWalletTelemetryService.getUsageTelemetryFromDlo`
- **Flagged Rule:** `SQL Injection` / `ApexSOQLInjection` (Checkmarx string-concatenation heuristic)
- **File & Method:** `DigitalWalletTelemetryService.cls`, method `getUsageTelemetryFromDlo(Date, Date, String)`
- **Technical Justification:**
  1. Start and end dates are strongly typed Apex `Date` primitives serialized via `String.valueOf(Date)` (`YYYY-MM-DD`), eliminating quote or operator injection.
  2. Any optional `botApiNameFilter` is rejected with `SqlSecurityException` unless it matches `DefaultSqlQueryGateway.isSafeIdentifier(trimmedFilter)` (`[A-Za-z0-9_\-]{1,80}`, zero spaces, quotes, semicolons, or SQL punctuation).
  3. `DefaultSqlQueryGateway.validateReadOnlyTelemetrySql(ansiSql)` enforces a single `SELECT ... FROM TenantEnrichedUsageEvent__dll` allowlist and rejects 13 DDL/DML/comment/union tokens prior to native on-platform query invocation.

### FP-03: Public Visibility on Hierarchy Custom Setting `FinOps_Circuit_State__c`
- **Flagged Rule:** `Custom Setting Visibility` / `Sensitive Data in Public Custom Setting`
- **File:** `objects/FinOps_Circuit_State__c/FinOps_Circuit_State__c.object-meta.xml`
- **Technical Justification:**
  1. `FinOps_Circuit_State__c` stores **zero credentials, API keys, tokens, or PII** — strictly non-sensitive operational circuit-breaker state (`Is_Tripped__c`, `Tripped_Reason__c`, `Tripped_At__c`, `Hourly_Counter_Snapshot__c`, `Last_Bot_Version_Id__c`, `Daily_Credits_Snapshot__c`, `Active_Bot_Api_Name__c`).
  2. `Public` visibility allows subscriber System Administrators to inspect or clear emergency state from **Setup -> Custom Settings** if Lightning UI or Platform Cache is degraded.
  3. All Apex writes enforce administrative permissions, `Schema.isCreateable()/isUpdateable()`, `Security.stripInaccessible`, and `AccessLevel.USER_MODE`.

### FP-04: CRUD / FLS Heuristic on Custom Metadata Types (`FinOps_Budget_Policy__mdt`, `Flex_Credit_Rate_Card__mdt`)
- **Flagged Rule:** `ApexCRUDViolation` (scanners flagging `getAll()` without `WITH USER_MODE`)
- **Files:** `FinOpsGuardrailService.cls`, `FinOpsAnomalyWatchdogScheduler.cls`, `CfoChargebackQueueable.cls`, `FinOpsCommandController.cls`
- **Technical Justification:**
  1. `.getAll()` reads subscriber-configured Custom Metadata records directly from the Salesforce application cache.
  2. Custom Metadata access is explicitly provisioned via `<customMetadataTypeAccesses>` across the packaged Permission Sets (`FinOps_Guard_Admin`, `FinOps_Guard_Auditor`, `FinOps_Guard_Runtime_User`).
  3. Neither Custom Metadata Type contains customer PII, secrets, or credentials.

### FP-05: Platform Event Publication (`EventBus.publish`)
- **Flagged Rule:** `ApexCRUDViolation` / `Unchecked Event Publish`
- **Files:** `FinOpsGuardrailService.cls`, `FinOpsAnomalyWatchdogScheduler.cls`
- **Technical Justification:**
  1. `EventBus.publish(...)` enforces Salesforce Platform Event create permissions for the running user, and publisher helpers verify `isCreateable()` before publishing.
  2. Privileged control paths verify `FeatureManagement.checkPermission('FinOps_Guard_Emergency_Kill')`, and consumers independently revalidate authorization and active policy state (`MW-06`).
  3. Partial `Database.SaveResult` failures are captured and surfaced rather than silently discarded (`MW-12`).

### FP-06: CSV Export Neutralization (`CfoChargebackQueueable` & `FinOpsCommandController`)
- **Flagged Rule:** `CSV Injection` / `Client-Side Formula Injection`
- **File & Methods:** `CfoChargebackQueueable.cls` (`generateFocusCsv`, `escapeCsvCell`) and `cfoChargebackMatrix.js`
- **Technical Justification:**
  1. Every exported text cell passes through formula-injection neutralization: line breaks (`\r`, `\n`) are normalized, leading formula triggers (`=`, `+`, `-`, `@`, `\t`) are prefixed with a single apostrophe (`'`), and embedded quotes are RFC 4180 doubled (`""`).
  2. Verified in unit tests (`=CMD|SALES_INJECTION` -> `"'=CMD|SALES_INJECTION"`) and aligned between Apex and LWC exports (`MW-19`).

### FP-07: `pmd:ProtectSensitiveData` Naming Heuristics on 11 Non-Sensitive Flex Credit & SHA-256 Metadata Fields (Run #7 Individual Verification)
- **Flagged Rule:** `pmd:ProtectSensitiveData` (Salesforce Code Analyzer v5 Severity 3 XML metadata field-naming regex heuristic: *"potential auth token in a custom object / public visibility object"*)
- **Exact 11 Flagged Fields Inspected Individually in Run #7 (`code-analyzer-results.json`):**

| # | Salesforce Object / Metadata | Field API Name | XML Type | Substring Matched | Actual Non-Sensitive Data Stored |
| :-: | :--- | :--- | :---: | :---: | :--- |
| **1** | `FinOps_Audit_Log__c` (`Private` OWD) | `Credit_Cap__c` | `Number(16,4)` | `cred` | Numeric daily/hourly Flex Credit threshold (e.g., `50000`). |
| **2** | `FinOps_Audit_Log__c` (`Private` OWD) | `Credits_Observed__c` | `Number(16,4)` | `cred` | Numeric Flex Credit count observed during evaluation. |
| **3** | `FinOps_Budget_Policy__mdt` (Public CMDT) | `Daily_Credit_Cap__c` | `Number(18,0)` | `cred` | Admin-configured numeric daily Flex Credit budget cap. |
| **4** | `FinOps_Chargeback_Snapshot__c` (`Private` OWD) | `Focus_Export_Key__c` | `Text(120)` External ID | `Key` | Non-secret composite ERP grouping key (`YYYY-MM\|CostCenter\|BotApiName`). |
| **5** | `FinOps_Chargeback_Snapshot__c` (`Private` OWD) | `Total_Flex_Credits__c` | `Number(18,4)` | `cred` | Numeric monthly aggregate Flex Credits for a Business Unit. |
| **6** | `FinOps_Circuit_State__c` (Public Hierarchy CS) | `Daily_Credits_Snapshot__c` | `Number(18,2)` | `cred` | Numeric fallback counter snapshot of daily Flex Credits. |
| **7** | `FinOps_Invoice_Discrepancy__c` (`Private` OWD) | `Billed_Credits__c` | `Number(18,4)` | `cred` | Numeric Flex Credits billed on the customer invoice. |
| **8** | `FinOps_Invoice_Discrepancy__c` (`Private` OWD) | `Contracted_Credits__c` | `Number(18,4)` | `cred` | Numeric expected Flex Credits derived from Order Form rates. |
| **9** | `FinOps_Invoice_Discrepancy__c` (`Private` OWD) | `Evidence_Hash__c` | `Text(64)` | `Hash` | One-way SHA-256 checksum over selected variance fields (non-secret; not a password hash). |
| **10** | `FinOps_Invoice_Discrepancy__c` (`Private` OWD) | `Variance_Credits__c` | `Number(18,4)` | `cred` | Numeric difference (`Billed_Credits__c - Contracted_Credits__c`). |
| **11** | `Flex_Credit_Rate_Card__mdt` (Public CMDT) | `Credits_Per_Unit__c` | `Number(12,4)` | `cred` | Contractual/list Flex Credit unit rate (e.g., `20`, `16`, `30`, `24`). |

- **Technical Justification:**
  1. Nine (9) of the 11 fields are strictly `Number` fields — structurally incapable of storing OAuth tokens, passwords, or string credentials — representing Salesforce's own consumption unit (**Flex Credits**).
  2. The two `Text` fields (`Focus_Export_Key__c` and `Evidence_Hash__c`) reside on `Private` OWD Custom Objects and store respectively a non-secret composite ERP grouping identifier and a one-way SHA-256 field checksum — neither is a secret key, password hash, PCI card number, or PII.
  3. All three Custom Objects enforce `Private` OWD, `with sharing`, `WITH USER_MODE`, and `Security.stripInaccessible(...)`.

### FP-08: `InstallHandler` Visibility (`FinOpsPostInstallHandler`) & Native On-Platform Messaging (`FinOpsAlertDispatcher`)
- **Flagged Rules (Informational):** `AvoidGlobalModifier` on `FinOpsPostInstallHandler` (when `global` is required for 2GP `InstallHandler`) and informational messaging review on `Messaging.CustomNotification` / `Messaging.SingleEmailMessage`.
- **Files:** `FinOpsPostInstallHandler.cls`, `FinOpsAlertDispatcher.cls`, `FinOpsAlertDeliveryHelper.cls`
- **Technical Justification:**
  1. **2GP `InstallHandler` Requirement:** Managed 2GP packages wiring `postInstallScript` require `global with sharing` on the class implementing `System.InstallHandler`. `FinOpsPostInstallHandler` restricts initialization to fresh installs, enforces CRUD/FLS + `USER_MODE`, and reports degraded initialization truthfully (`MW-03`).
  2. **Native Salesforce Messaging (Operational Perimeter Disclosed):** `FinOpsAlertDispatcher` uses exclusively Salesforce's native `Messaging.CustomNotification` (`MeterWard_FinOps_Alert`) and internal `Messaging.SingleEmailMessage` addressed to `FinOps_Guard_Admin` users (`WITH USER_MODE`). It performs zero outbound HTTP callouts or external webhooks; email/push transport uses Salesforce's native messaging infrastructure with minimized non-PII operational payloads. Final DAST scope confirmation remains subject to Salesforce Partner Security Portal review.

---

## 4. Transparent Accounting of Non-Blocking Run #7 Notices (`42` Total)

In Google Cloud Build Run #7 (`code-analyzer 0.54.0`, `sfge 0.26.0`, `--severity-threshold 2`), `0` Sev-1 and `0` Sev-2 findings were reported alongside `42` Sev-3/Sev-4 notices:
- **11x `pmd:ProtectSensitiveData` (Sev-3):** Analyzed individually in `FP-07` above.
- **16x `pmd:AvoidBooleanMethodParameters` (Sev-3):** 15 implicit setters on `@AuraEnabled public Boolean { get; set; }` DTO properties (3 of which on `GuardrailDecision` are directly affected by the `MW-02` Flow/UI split, and 8 on `FinOpsCommandController` inner DTOs affected by `MW-22`), plus **1 actual `Boolean` method parameter** (`InvoiceDisputeAuditService.auditPeriodAgainstOrderForm(..., Boolean persistResult)` at line 128).
- **2x `pmd:ExcessivePublicCount` (Sev-3):** Flat LWC DTO wrappers (`CommandCenterSummary`, 25 public attrs; `AgentCircuitCard`, 21 public attrs — reviewed under `MW-22`).
- **13x `flow:MissingDescription` (Sev-4):** Parameter binding elements inside `MeterWard_Budget_Check_Subflow.flow-meta.xml` (`<inputParameters>` / `<outputParameters>` nodes, where Salesforce Flow Metadata API XSD does not permit `<description>` child tags).

*(A full item-by-item 42-row traceability register for the historical `v2.5.0` Run #7 baseline — plus updated notice reconciliation for the latest `v2.5.1-rc1` Cloud Build candidate run — is maintained in private verification records while live-org Apex execution remains `PENDING_LIVE_ORG`.)*

---

## 5. Pre-Submission Checklist (Required Before Partner Security Portal Upload)

1. Run **Salesforce Code Analyzer v5** on the final release-candidate commit SHA and archive full unmodified SARIF/JSON/HTML outputs, engine versions, rule selectors, and exit code (`0` Sev-1, `0` Sev-2):
   ```bash
   sf code-analyzer run --rule-selector AppExchange --rule-selector Recommended:Security --rule-selector sfge --rule-selector flow --output-file MeterWard-code-analyzer-v5.html
   ```
2. Verify zero external endpoint metadata exists in `force-app/`:
   ```bash
   # Expected output: 0 files
   find force-app -type f \( -name "*.remoteSite-meta.xml" -o -name "*.namedCredential-meta.xml" -o -name "*.externalCredential-meta.xml" -o -name "*.cspTrustedSite-meta.xml" -o -name "*.extlClntApp*" -o -name "*.connectedApp-meta.xml" \)
   ```
3. Execute **live Salesforce org** deployment, 2GP Beta (`04t`) installation, upgrade testing, and `RunLocalTests` verifying **Apex test coverage `>= 75%` (target `>= 90%`)** including negative-role `System.runAs` tests (`FinOps_Guard_Admin`, `FinOps_Guard_Auditor`, `FinOps_Guard_Runtime_User`) — currently **`PENDING_LIVE_ORG`**.
4. Run **Checkmarx SAST** via Salesforce Partner Security Portal and confirm **DAST scoping** directly with the Salesforce Security Review team prior to paying the USD 999 submission fee.
5. Attach the archived Code Analyzer v5 report, live Apex test coverage summary, `docs/TRUST_CENTER_ZERO_EGRESS.md`, and this `CHECKMARX_FALSE_POSITIVE_GUIDE.md` to the Partner Security Portal case.

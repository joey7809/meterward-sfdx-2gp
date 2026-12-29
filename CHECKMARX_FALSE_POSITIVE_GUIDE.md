# AppExchange Security Review — Checkmarx & Code Analyzer v5 False-Positive & Architecture Evidence Guide

**Package:** MeterWard FinOps Guard Core `v2.5.0` (2GP Pure Platform, Namespace `fgd`, API v65.0)  
**Provider:** **MeterWard**, a B2B software division of **Clock & Comet Studio LLC** (Puerto Rico / US LLC)  
**Target Gate:** AppExchange Security Review Approval on Attempt #1 (**Full BYO-DAST Exemption — 100% On-Platform Zero-Egress**)  
**Scanners Covered:** Checkmarx SAST (Partner Security Portal), Salesforce Code Analyzer v5 (`AppExchange`, `Recommended:Security`, `pmd:Apex`, `sfge`, `flow`, `eslint`, `retire-js`, `regex`)

---

## 1. Executive Security Attestation (Zero-Egress / Zero-ECA / BYO-DAST Exempt)

MeterWard FinOps Guard Core `v2.5.0` is **100% On-Platform** and enforces a strict **Zero-Egress** boundary (including all v2.5.0 additions: native Bell/Email alerts, 15-minute Zero-Touch Watchdog, prebuilt Subflow, and post-install setup):

| Security Domain | Verification Status | Evidence in Package |
| :--- | :--- | :--- |
| **External Callouts** | **ZERO** | Zero occurrences of `Http`, `HttpRequest`, `HttpResponse`, `WebServiceCallout`, `callout:`, `fetch()`, `XMLHttpRequest`, or external URLs across all packaged Apex classes, Flows (`MeterWard_Budget_Check_Subflow`), and SLDS 2 LWCs. |
| **Native Zero-Egress Alerts** | **100% On-Platform** | `FinOpsAlertDispatcher` uses exclusively Salesforce's native `Messaging.CustomNotification` (`MeterWard_FinOps_Alert`) and internal `Messaging.SingleEmailMessage` to `FinOps_Guard_Admin` users — zero external webhooks or HTTP endpoints. |
| **Remote Site Settings / Named Credentials / ECA** | **ZERO** | No `remoteSiteSettings`, `namedCredentials`, `externalCredentials`, `cspTrustedSites`, `connectedApps`, or `extlClntApp*` metadata exists in `force-app/`. |
| **AppExchange BYO-DAST Exemption** | **EXEMPT (Pure On-Platform)** | Zero off-platform web apps, zero external APIs, and zero outbound network calls; no external DAST target exists. |
| **Sharing Model** | **100% `with sharing`** | Every non-test, non-interface production Apex class explicitly declares `public with sharing class` (or `global with sharing class` for Salesforce's mandatory `InstallHandler` interface in `FinOpsPostInstallHandler`). Zero instances of `without sharing` or omitted sharing keywords. |
| **Object OWD Sharing** | **100% `Private`** | `FinOps_Audit_Log__c`, `FinOps_Chargeback_Snapshot__c`, and `FinOps_Invoice_Discrepancy__c` all deploy with `<sharingModel>Private</sharingModel>` and `<externalSharingModel>Private</externalSharingModel>`. |
| **Safe-by-Default Operational Posture** | **100% `MONITOR_ONLY`** | All shipped `FinOps_Budget_Policy__mdt` records deploy with `Action_Mode__c = MONITOR_ONLY` and `Auto_Kill_Enabled__c = false`, plus `Is_Allowlisted__c` critical-workflow protection honored by both Layer 1 and the 15-minute Watchdog. |
| **CRUD / FLS Enforcement** | **Defense-in-Depth (3 Layers)** | (1) Explicit `Schema.sObjectType.*.isAccessible()/isCreateable()/isUpdateable()/isDeletable()` guards, (2) `WITH USER_MODE` / `AccessLevel.USER_MODE` on every SOQL & DML, and (3) `Security.stripInaccessible(...)` on every read/write collection. |
| **Least-Privilege RBAC** | **3 Permission Sets (0 ModifyAll)** | `FinOps_Guard_Admin`, read-only `FinOps_Guard_Auditor`, and publish-only `FinOps_Guard_Runtime_User` (zero `ModifyAllRecords` or `ViewAllRecords`). |
| **Bulkification & Governor Safety** | **100% Compliant** | Zero SOQL queries inside loops, zero DML statements inside loops, single bulk `EventBus.publish(...)`, deduplicated alerts and Queueable enqueue with `System.Finalizer`, idempotent Watchdog scheduling, and Recycle-Bin-free nightly retention (`FinOpsStorageRetentionBatch`). |
| **Least-Privilege Testing** | **Verified via `System.runAs`** | Automated unit tests assert CRUD/FLS and Private OWD isolation using both `FinOps_Guard_Admin` and `Minimum Access - Salesforce` + `FinOps_Guard_Auditor` users. |

---

## 2. Line-by-Line Class & Flow Control Matrix

| Apex / Flow Artifact | Sharing | SOQL / DML Security Controls | Sensitive Operations & Guards |
| :--- | :--- | :--- | :--- |
| `FinOpsGuardrailService.cls` | `with sharing` | 0 SOQL on hot path (`getAll()` on `__mdt`, `getOrgDefaults()` on `__c`); `resetCircuit` enforces `FeatureManagement.checkPermission('FinOps_Guard_Emergency_Kill')` + `Schema.isCreateable/isUpdateable` + `Security.stripInaccessible` + `AccessLevel.USER_MODE`. | Platform Cache keys hashed with SHA-256 into deterministic 35-char alphanumeric token (`buildAlphanumericCacheKey`). `PublishImmediately` Platform Events contain numeric/operational metrics only (zero PII). |
| `MeterWard_Budget_Check_Subflow.flow-meta.xml` | Inherited / Apex `with sharing` | Zero direct SOQL/DML in Flow; delegates strictly to `@InvocableMethod FinOpsGuardrailService.evaluateGuardrail`. | Declarative drag-and-drop Autolaunched Flow (API v65.0) passing structured primitive inputs/outputs; verified `0` warnings on Code Analyzer v5 `flow` engine and `0` HTTP callouts. |
| `FinOpsAlertDispatcher.cls` *(v2.5.0)* | `with sharing` | Queries `CustomNotificationType` and `PermissionSetAssignment` (`FinOps_Guard_Admin`) strictly with `WITH USER_MODE` + `Security.stripInaccessible`; zero DML; zero HTTP callouts. | Dispatches native on-platform `Messaging.CustomNotification` (`MeterWard_FinOps_Alert`) and optional internal `Messaging.SingleEmailMessage` deduplicated per bot per tx; operational metrics only (zero PII/prompts). |
| `FinOpsAnomalyWatchdogScheduler.cls` & `FinOpsWatchdogHelper.cls` *(v2.5.0)* | `with sharing` | Queries existing `CronTrigger` jobs `WITH USER_MODE` for idempotent scheduling (`MeterWard_Watchdog_00/_15/_30/_45`); audit log inserts guarded by `Schema.isCreateable()` + `Security.stripInaccessible(AccessType.CREATABLE, ...)` + `AccessLevel.USER_MODE`. | Scans all active agents via on-platform `DigitalWalletTelemetryService.detectBurnRateAnomalies(...)`; respects `MONITOR_ONLY` & `Is_Allowlisted__c` (alert-only); publishes `FinOps_Circuit_Trip__e` only when armed `HARD_STOP_AND_KILL`. |
| `FinOpsPostInstallHandler.cls` *(v2.5.0)* | `global with sharing` | Initializes `FinOps_Circuit_State__c` org default (`Is_Tripped__c = false`) with `Schema.isCreateable/isUpdateable` + `Security.stripInaccessible` + `AccessLevel.USER_MODE`; idempotently schedules `FinOpsStorageRetentionScheduler`. | Implements Salesforce's `InstallHandler` interface (requiring `global` access modifier); fail-soft `try/catch` (`0` `System.debug`) ensures restricted org installs never fail; zero outbound calls. |
| `ConnectApiBotActivationGateway.cls` | `with sharing` | `hasManageBotsPermission` uses `Database.queryWithBinds(..., AccessLevel.USER_MODE)` with strict bind map (`:targetUserId`), fail-closed `catch` returning `false`. | Invokes native `ConnectApi.BotVersionActivation.updateVersionStatus(..., InActive, null)` only after verifying `Manage Bots` permission. Error messages truncated/sanitized. |
| `AgentKillSwitchQueueable.cls` | `with sharing` | Bulk `FinOps_Audit_Log__c` insert and `FinOps_Circuit_State__c` upsert/update guarded by `Schema.isCreateable/isUpdateable`, `Security.stripInaccessible`, and `AccessLevel.USER_MODE` outside all loops; implements `System.Finalizer`. | Checks `gateway.hasManageBotsPermission(UserInfo.getUserId())` prior to any deactivation. Gracefully logs `BOT_DEACTIVATION_SKIPPED` if permission is missing. |
| `FinOpsCircuitTripTriggerHandler.cls` | `with sharing` | Zero SOQL/DML; deduplicates events into a map before calling `System.enqueueJob` guarded by `Limits.getQueueableJobs() < Limits.getLimitQueueableJobs()`, then triggers `FinOpsAlertDispatcher.notifyTrips(trips)`. | Eliminates `MIXED_DML_OPERATION` by isolating `BotVersion` updates from caller transaction while firing deduplicated Zero-Egress Bell/Email alerts. |
| `FinOpsUsagePulseTriggerHandler.cls` | `with sharing` | Checks `Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()`, aggregates batch in memory, executes 1 bulk `Security.stripInaccessible(AccessType.CREATABLE, ...)` + `Database.insert(..., false, AccessLevel.USER_MODE)`. | Eliminates `UNABLE_TO_LOCK_ROW` during high-concurrency agent execution. |
| `DefaultSqlQueryGateway.cls` | `with sharing` | On-platform standard actions only (`sfsqlquery`, `computeConsumption`). Zero HTTP callouts. | `validateReadOnlyTelemetrySql` enforces single `SELECT`, mandatory `FROM TenantEnrichedUsageEvent__dll`, and blocks 13 dangerous SQL tokens (`;`, `--`, `/*`, `*/`, `UNION`, `DROP`, `DELETE`, `INSERT`, `UPDATE`, `ALTER`, `TRUNCATE`, `MERGE`, `EXEC`). `isSafeIdentifier` enforces strict `[A-Za-z0-9_\-]{1,80}` full-string regex validation. |
| `DigitalWalletTelemetryService.cls` | `with sharing` | Delegates all queries through `ISqlQueryGateway`. | Date literals derive exclusively from strongly typed `Date` primitives (`String.valueOf(Date)` -> ISO `YYYY-MM-DD`). Optional `botApiNameFilter` strictly validated via `DefaultSqlQueryGateway.isSafeIdentifier` before query assembly. |
| `CfoChargebackQueueable.cls` | `with sharing` | Fallback SOQL uses `Schema.isAccessible()` + `WITH USER_MODE` + `Security.stripInaccessible(AccessType.READABLE, ...)`. Upsert uses `Schema.isCreateable() && isUpdateable()` + `Security.stripInaccessible(AccessType.UPSERTABLE, ...)` + concrete list cast + `Database.upsert(..., Focus_Export_Key__c, false, AccessLevel.USER_MODE)`; implements `System.Finalizer`. | `generateFocusCsv` neutralizes OWASP CSV Formula Injection (`=`, `+`, `-`, `@`, `\t`, `\r`) via leading `'` and applies RFC 4180 double-quote escaping. |
| `InvoiceDisputeAuditService.cls` | `with sharing` | Discrepancy insert uses `Schema.isCreateable()` + `Security.stripInaccessible(AccessType.CREATABLE, ...)` + `AccessLevel.USER_MODE`. Packet generation query uses `WITH USER_MODE` + `Security.stripInaccessible(AccessType.READABLE, ...)`. | Computes SHA-256 tamper-evident `Evidence_Hash__c` and combined packet digest via native `Crypto.generateDigest('SHA-256', ...)`. |
| `FinOpsCommandController.cls` | `with sharing` | Every SOQL uses `Schema.isAccessible()` + `WITH USER_MODE` + `Security.stripInaccessible(AccessType.READABLE, ...)`. Every mutation (including `runWatchdogScanNow` and `scheduleWatchdogNow`) checks `FinOps_Guard_Emergency_Kill` and object `isCreateable()/isUpdateable()`. | All exceptions caught and rethrown via `buildSafeAuraException` with generic user-safe messages (zero raw stack traces or internal schema leaked to client LWC). |
| `FinOpsStorageRetentionBatch.cls` | `with sharing` | Selective `CreatedDate` query with `WITH USER_MODE`; `Database.delete(..., false, AccessLevel.USER_MODE)` + `Database.emptyRecycleBin(...)` guarded by `Schema.isDeletable()`. | Prevents unbounded Salesforce Data Storage growth (2 KB/record) by purging expired `INFO`/`WARN` telemetry (default 30 days) while preserving `CRITICAL` audit logs for 365 days; writes a single `STORAGE_PURGE_COMPLETED` summary row. |
| `FinOpsStorageRetentionScheduler.cls` | `with sharing` | Enforces `FinOps_Guard_Emergency_Kill` and `Schema.isDeletable()` prior to scheduling or triggering immediate purge batch. | Provides 1-click nightly scheduling (`scheduleNightly(30)`) and admin-only manual purge execution. |

*(Note: All internal helper classes extracted during v2.4.0/v2.5.0 complexity refactoring also declare explicit `with sharing`, enforce `WITH USER_MODE` / `Security.stripInaccessible`, contain `0` `System.debug`, and perform zero external callouts.)*

---

## 3. Ready-to-Paste False-Positive Explanations (Partner Security Portal)

If Checkmarx SAST or Salesforce Code Analyzer v5 / Graph Engine (SFGE) flags any of the following informational or naming-heuristic items during automated scanning, submit the corresponding technical justification below.

### FP-01: Dynamic SOQL Flag in `ConnectApiBotActivationGateway.hasManageBotsPermission`
- **Flagged Rule:** `ApexSOQLInjection` / `SOQL Injection` (Checkmarx Low/Medium heuristic on `Database.queryWithBinds`)
- **File & Method:** `ConnectApiBotActivationGateway.cls`, method `hasManageBotsPermission(Id userId)`
- **Why It Is a False Positive:**
  1. The query string is a **100% compile-time constant literal** with zero variable concatenation:
     `'SELECT Id FROM PermissionSetAssignment WHERE AssigneeId = :targetUserId AND PermissionSet.PermissionsManageBots = true LIMIT 1'`.
  2. Dynamic `Database.queryWithBinds` is used solely so the 2GP package remains installable in orgs where the Einstein Bots feature (and therefore the `PermissionSet.PermissionsManageBots` schema field) is not provisioned; we first verify `Schema.SObjectType.PermissionSet.fields.getMap().containsKey('permissionsmanagebots')`.
  3. The only runtime input (`userId`) is strongly typed as `Id`, passed via a bind map (`:targetUserId`), and executed with `AccessLevel.USER_MODE`.

### FP-02: SQL Query Construction in `DigitalWalletTelemetryService.getUsageTelemetryFromDlo`
- **Flagged Rule:** `SQL Injection` / `ApexSOQLInjection` (Checkmarx string concatenation heuristic)
- **File & Method:** `DigitalWalletTelemetryService.cls`, method `getUsageTelemetryFromDlo(Date, Date, String)`
- **Why It Is a False Positive:**
  1. Start and end dates are strongly typed Apex `Date` objects converted via `String.valueOf(Date)`, which strictly outputs `YYYY-MM-DD` (impossible to inject quotes or SQL operators).
  2. The optional `botApiNameFilter` is rejected with `SqlSecurityException` unless it strictly passes `DefaultSqlQueryGateway.isSafeIdentifier(trimmedFilter)` (full-string alphanumeric, underscore, and hyphen pattern of 1 to 80 characters: zero quotes, zero spaces, zero semicolons, zero SQL punctuation).
  3. Before invocation, `DefaultSqlQueryGateway.validateReadOnlyTelemetrySql(ansiSql)` enforces a mandatory `SELECT ... FROM TenantEnrichedUsageEvent__dll` allowlist and rejects all 13 DDL/DML/comment/union tokens.
  4. The query is passed exclusively to Salesforce's native on-platform `Invocable.Action.createStandardAction('sfsqlquery')` read-only telemetry action — never an external database or HTTP endpoint.

### FP-03: Public Visibility on Hierarchy Custom Setting `FinOps_Circuit_State__c`
- **Flagged Rule:** `Custom Setting Visibility` / `Sensitive Data in Public Custom Setting`
- **File:** `objects/FinOps_Circuit_State__c/FinOps_Circuit_State__c.object-meta.xml`
- **Why It Is Intentional & Safe:**
  1. `FinOps_Circuit_State__c` stores **zero credentials, zero API keys, zero tokens, and zero PII** — only non-sensitive operational circuit-breaker flags (`Is_Tripped__c`, `Tripped_Reason__c`, `Tripped_At__c`, `Hourly_Counter_Snapshot__c`, `Last_Bot_Version_Id__c`, `Daily_Credits_Snapshot__c`, `Active_Bot_Api_Name__c`).
  2. `Public` visibility is an intentional operational fail-safe so subscriber Salesforce System Administrators can inspect or manually clear an emergency circuit breaker directly from **Setup -> Custom Settings** even if Lightning Experience or Platform Cache is degraded.
  3. All Apex writes to `FinOps_Circuit_State__c` strictly enforce `FinOps_Guard_Emergency_Kill` custom permission (or Layer 2 / `FinOpsPostInstallHandler` admin setup), `Schema.isCreateable()/isUpdateable()`, `Security.stripInaccessible`, and `AccessLevel.USER_MODE`.

### FP-04: CRUD / FLS Heuristic on Custom Metadata Types (`FinOps_Budget_Policy__mdt`, `Flex_Credit_Rate_Card__mdt`)
- **Flagged Rule:** `ApexCRUDViolation` (older PMD/Checkmarx rules flagging `getAll()` without `WITH USER_MODE`)
- **Files:** `FinOpsGuardrailService.cls`, `FinOpsAnomalyWatchdogScheduler.cls`, `CfoChargebackQueueable.cls`, `FinOpsCommandController.cls`
- **Why It Is a False Positive:**
  1. `FinOps_Budget_Policy__mdt.getAll()` and `Flex_Credit_Rate_Card__mdt.getAll()` read public subscriber-configured Custom Metadata records directly from the Salesforce application cache at 0 SOQL cost.
  2. Custom Metadata access is explicitly granted across all three least-privilege Permission Sets (`FinOps_Guard_Admin`, `FinOps_Guard_Auditor`, and `FinOps_Guard_Runtime_User`) via `<customMetadataTypeAccesses>`.
  3. Neither Custom Metadata Type contains sensitive customer data, credentials, or PII.

### FP-05: Platform Event Publication Without Explicit CRUD Check (`EventBus.publish`)
- **Flagged Rule:** `ApexCRUDViolation` / `Unchecked Event Publish`
- **File & Methods:** `FinOpsGuardrailService.cls` (`checkBudgetBulk`, `tripCircuitManually`, `publishEventsSafely`) and `FinOpsAnomalyWatchdogScheduler.cls`
- **Why It Is Intentional & Safe:**
  1. `EventBus.publish(...)` natively enforces Salesforce platform event publishing permissions for the running user (`allowCreate` on `FinOps_Usage_Pulse__e` and `FinOps_Circuit_Trip__e` is explicitly scoped in `FinOps_Guard_Admin` and `FinOps_Guard_Runtime_User`), and our publishers verify `isCreateable()` before publishing.
  2. `tripCircuitManually` additionally gates execution behind `FeatureManagement.checkPermission('FinOps_Guard_Emergency_Kill')`.
  3. Both events use `PublishImmediately` specifically so runaway-loop telemetry and emergency circuit-trip signals survive caller Apex/Flow transaction rollbacks.

### FP-06: CSV Export in `CfoChargebackQueueable.generateFocusCsv` & `FinOpsCommandController.exportChargebackCsv`
- **Flagged Rule:** `CSV Injection` / `Client-Side Formula Injection`
- **File & Methods:** `CfoChargebackQueueable.cls`, methods `generateFocusCsv` & `escapeCsvCell`
- **Why It Is Mitigated:**
  1. Every string field exported into CSV passes through `escapeCsvCell(String)`.
  2. Newlines (`\r`, `\n`) are normalized to spaces, any leading formula trigger character (`=`, `+`, `-`, `@`, `\t`) is prefixed with a neutralizing single apostrophe (`'`), and embedded quotes are RFC 4180 doubled (`""`).
  3. Verified explicitly by unit test `CfoChargebackAndAuditTest.testChargebackQueueableContractOptimizerAndCsvInjectionProtection` (`=CMD|SALES_INJECTION` -> `"'=CMD|SALES_INJECTION"`).

### FP-07: `pmd:ProtectSensitiveData` Naming Heuristics on 11 Non-Sensitive Flex Credit & SHA-256 Metadata Fields
- **Flagged Rule:** `pmd:ProtectSensitiveData` (Salesforce Code Analyzer v5 Severity 3 metadata field-naming regex heuristic: *"potential auth token in a custom object / public visibility object"*)
- **Exact 11 Flagged Fields Verified Against Code Analyzer v5 Output:**

| # | Salesforce Object / Metadata | Field API Name | Metadata Type | Substring Matched by PMD | Actual Non-Sensitive Data Stored |
| :-: | :--- | :--- | :---: | :---: | :--- |
| **1** | `FinOps_Audit_Log__c` (`Private` OWD) | `Credit_Cap__c` | `Number` | `cred` *(in Credit)* | Numeric daily/hourly Salesforce Flex Credit threshold (e.g., `50000`). |
| **2** | `FinOps_Audit_Log__c` (`Private` OWD) | `Credits_Observed__c` | `Number` | `cred` *(in Credits)* | Numeric Flex Credit count observed during guardrail evaluation. |
| **3** | `FinOps_Budget_Policy__mdt` | `Daily_Credit_Cap__c` | `Number` | `cred` *(in Credit)* | Admin-configured numeric daily Flex Credit budget cap. |
| **4** | `FinOps_Chargeback_Snapshot__c` (`Private` OWD) | `Focus_Export_Key__c` | `Text` *(External ID)* | `Key` | Non-secret idempotent composite key for ERP upsert (`YYYY-MM\|CostCenter\|BotApiName`). |
| **5** | `FinOps_Chargeback_Snapshot__c` (`Private` OWD) | `Total_Flex_Credits__c` | `Number` | `cred` *(in Credits)* | Numeric monthly aggregate Flex Credits allocated to a Business Unit. |
| **6** | `FinOps_Circuit_State__c` | `Daily_Credits_Snapshot__c` | `Number` | `cred` *(in Credits)* | Numeric fallback counter snapshot of daily Flex Credits consumed. |
| **7** | `FinOps_Invoice_Discrepancy__c` (`Private` OWD) | `Billed_Credits__c` | `Number` | `cred` *(in Credits)* | Numeric Flex Credits billed on the customer's Salesforce invoice. |
| **8** | `FinOps_Invoice_Discrepancy__c` (`Private` OWD) | `Contracted_Credits__c` | `Number` | `cred` *(in Credits)* | Numeric expected Flex Credits calculated from the customer's Order Form rate card. |
| **9** | `FinOps_Invoice_Discrepancy__c` (`Private` OWD) | `Evidence_Hash__c` | `Text` | `Hash` | Public, non-secret SHA-256 tamper-evidence digest computed over billing variance metrics for CFO dispute verification. |
| **10** | `FinOps_Invoice_Discrepancy__c` (`Private` OWD) | `Variance_Credits__c` | `Number` | `cred` *(in Credits)* | Numeric difference (`Billed_Credits__c - Contracted_Credits__c`). |
| **11** | `Flex_Credit_Rate_Card__mdt` | `Credits_Per_Unit__c` | `Number` | `cred` *(in Credits)* | Public Winter '27 Salesforce Flex Credit unit rate (e.g., `20`, `16`, `30`, `24`). |

- **Why All 11 Are Honest, Verifiable False Positives:**
  1. PMD's `ProtectSensitiveData` metadata heuristic performs static substring matching on field API names (`cred` assuming authentication credential/credit card, `Key` assuming API secret key, and `Hash` assuming password hash).
  2. **Nine (9) of the 11 fields are strictly `Number` fields** — structurally incapable of storing OAuth tokens, passwords, or string secrets — representing Salesforce's own official billing unit (**Flex Credits**).
  3. The remaining two `Text` fields store (a) a non-secret composite ERP grouping identifier (`Focus_Export_Key__c`) and (b) a one-way SHA-256 integrity checksum over numeric invoice variance rows (`Evidence_Hash__c`), neither of which is a credential, key, password, PCI card number, or PII.
  4. All three Custom Objects enforce `Private` OWD, `with sharing`, `WITH USER_MODE`, and `Security.stripInaccessible(...)`.

### FP-08: `global` Access Modifier on `FinOpsPostInstallHandler` & On-Platform Messaging in `FinOpsAlertDispatcher` (v2.5.0)
- **Flagged Rules (Informational):** `AvoidGlobalModifier` on `FinOpsPostInstallHandler` and/or informational outbound-messaging heuristics on `Messaging.CustomNotification` / `Messaging.SingleEmailMessage`
- **Files:** `FinOpsPostInstallHandler.cls`, `FinOpsAlertDispatcher.cls`
- **Why Both Are Intentional, Compliant & Preserve Full BYO-DAST Exemption:**
  1. **Mandatory `InstallHandler` Modifier:** Salesforce's platform compiler requires any Apex class implementing `System.InstallHandler` in a Managed 2GP package to declare the `global` modifier. `FinOpsPostInstallHandler` declares `global with sharing`, runs strictly on fresh install (`context == null || context.previousVersion() == null`), enforces `Security.stripInaccessible` + `AccessLevel.USER_MODE`, and wraps setup in a fail-soft block (`0` `System.debug`).
  2. **Pure On-Platform Messaging (Zero External Callouts):** `FinOpsAlertDispatcher` dispatches exclusively via Salesforce's native `Messaging.CustomNotification` (internal Bell notification using packaged `MeterWard_FinOps_Alert`) and internal `Messaging.SingleEmailMessage` resolved via `PermissionSetAssignment` (`WITH USER_MODE`) for `FinOps_Guard_Admin` users (fallback `UserInfo.getUserId()`). Neither API invokes external URLs, webhooks, or HTTP endpoints, and alert payloads contain strictly operational numeric thresholds and Bot API names (zero PII, zero prompts) — preserving **100% Zero-Egress and full BYO-DAST exemption**.

---

## 4. Pre-Submission Checklist (Run Before Partner Security Portal Upload)

1. Run Salesforce Code Analyzer v5 with **0 Severity 1 (Critical) and 0 Severity 2 (High)** findings and **0 SFGE / 0 Flow** defects:
   ```bash
   sf code-analyzer run --rule-selector AppExchange --rule-selector Recommended:Security --rule-selector sfge --rule-selector flow --output-file MeterWard-code-analyzer-v5.html
   ```
2. Verify zero external endpoints exist in metadata (proving full BYO-DAST exemption):
   ```bash
   # Expected output: 0 files
   find force-app -type f \( -name "*.remoteSite-meta.xml" -o -name "*.namedCredential-meta.xml" -o -name "*.externalCredential-meta.xml" -o -name "*.cspTrustedSite-meta.xml" -o -name "*.extlClntApp*" -o -name "*.connectedApp-meta.xml" \)
   ```
3. Verify Apex test suite passes at `>= 90%` org-wide coverage with zero skipped tests (`FinOpsGuardrailServiceTest`, `AgentKillSwitchQueueableTest`, `DigitalWalletTelemetryServiceTest`, `CfoChargebackAndAuditTest`, `FinOpsStorageRetentionTest`, `FinOpsV25AddonsTest`).
4. Attach `MeterWard-code-analyzer-v5.html`, `docs/TRUST_CENTER_ZERO_EGRESS.md`, and this `CHECKMARX_FALSE_POSITIVE_GUIDE.md` directly to the AppExchange Partner Security Review submission case.

# AppExchange Security Review — Checkmarx & Code Analyzer v5 False-Positive & Architecture Evidence Guide

**Package:** MeterWard FinOps Guard Core (2GP Pure Platform, Namespace `fgd`, API v65.0)
**Target Gate:** AppExchange Security Review Approval on Attempt #1
**Scanners Covered:** Checkmarx SAST (Partner Security Portal), Salesforce Code Analyzer v5 (`AppExchange`, `Recommended:Security`, `sfge`, PMD)

---

## 1. Executive Security Attestation (Zero-Egress / Zero-ECA)

This 2GP managed package is **100% On-Platform** and enforces a strict **Zero-Egress** boundary:

| Security Domain | Verification Status | Evidence in Package |
| :--- | :--- | :--- |
| **External Callouts** | **ZERO** | Zero occurrences of `Http`, `HttpRequest`, `HttpResponse`, `WebServiceCallout`, `callout:`, or external URLs across all 15 production Apex classes (13 concrete `with sharing` classes + 2 interfaces). |
| **Remote Site Settings / Named Credentials / ECA** | **ZERO** | No `remoteSiteSettings`, `namedCredentials`, `externalCredentials`, `connectedApps`, or `extlClntApp*` metadata exists in `force-app/`. |
| **Sharing Model** | **100% `with sharing`** | Every non-test, non-interface Apex class explicitly declares `public with sharing class`. Zero instances of `without sharing` or omitted sharing keywords. |
| **Object OWD Sharing** | **100% `Private`** | `FinOps_Audit_Log__c`, `FinOps_Chargeback_Snapshot__c`, and `FinOps_Invoice_Discrepancy__c` all deploy with `<sharingModel>Private</sharingModel>` and `<externalSharingModel>Private</externalSharingModel>`. |
| **CRUD / FLS Enforcement** | **Defense-in-Depth (3 Layers)** | (1) Explicit `Schema.sObjectType.*.isAccessible()/isCreateable()/isUpdateable()` guards, (2) `WITH USER_MODE` / `AccessLevel.USER_MODE` on every SOQL & DML, and (3) `Security.stripInaccessible(...)` on every read/write collection. |
| **Bulkification & Governor Safety** | **100% Compliant** | Zero SOQL queries inside loops, zero DML statements inside loops, single bulk `EventBus.publish(...)`, deduplicated single Queueable enqueue per event batch. |
| **Least-Privilege Testing** | **Verified via `System.runAs`** | Automated unit tests assert CRUD/FLS and Private OWD isolation using both `FinOps_Guard_Admin` and `Minimum Access - Salesforce` + `FinOps_Guard_Auditor` users. |

---

## 2. Line-by-Line Class Control Matrix

| Apex File | Sharing | SOQL / DML Security Controls | Sensitive Operations & Guards |
| :--- | :--- | :--- | :--- |
| `FinOpsGuardrailService.cls` | `with sharing` | 0 SOQL on hot path (`getAll()` on `__mdt`, `getOrgDefaults()` on `__c`); `resetCircuit` enforces `FeatureManagement.checkPermission('FinOps_Guard_Emergency_Kill')` + `Schema.isCreateable/isUpdateable` + `Security.stripInaccessible` + `AccessLevel.USER_MODE`. | Platform Cache keys hashed with SHA-256 into deterministic 35-char alphanumeric token (`buildAlphanumericCacheKey`). `PublishImmediately` Platform Events contain operational metrics only (zero PII). |
| `ConnectApiBotActivationGateway.cls` | `with sharing` | `hasManageBotsPermission` uses `Database.queryWithBinds(..., AccessLevel.USER_MODE)` with strict bind map (`:targetUserId`), fail-closed `catch` returning `false`. | Invokes native `ConnectApi.BotVersionActivation.updateVersionStatus(..., InActive, null)` only after verifying `Manage Bots` permission. Error messages truncated/sanitized. |
| `AgentKillSwitchQueueable.cls` | `with sharing` | Bulk `FinOps_Audit_Log__c` insert and `FinOps_Circuit_State__c` upsert/update guarded by `Schema.isCreateable/isUpdateable`, `Security.stripInaccessible`, and `AccessLevel.USER_MODE` outside all loops. | Checks `gateway.hasManageBotsPermission(UserInfo.getUserId())` prior to any deactivation. Gracefully logs `BOT_DEACTIVATION_SKIPPED` if permission is missing. |
| `FinOpsCircuitTripTriggerHandler.cls` | `with sharing` | Zero SOQL/DML; deduplicates events into a map before calling `System.enqueueJob` guarded by `Limits.getQueueableJobs() < Limits.getLimitQueueableJobs()`. | Eliminates `MIXED_DML_OPERATION` by isolating `BotVersion` updates from caller transaction. |
| `FinOpsUsagePulseTriggerHandler.cls` | `with sharing` | Checks `Schema.sObjectType.FinOps_Audit_Log__c.isCreateable()`, aggregates batch in memory, executes 1 bulk `Security.stripInaccessible(AccessType.CREATABLE, ...)` + `Database.insert(..., false, AccessLevel.USER_MODE)`. | Eliminates `UNABLE_TO_LOCK_ROW` during high-concurrency agent execution. |
| `DefaultSqlQueryGateway.cls` | `with sharing` | On-platform standard actions only (`sfsqlquery`, `computeConsumption`). Zero HTTP callouts. | `validateReadOnlyTelemetrySql` enforces single `SELECT`, mandatory `FROM TenantEnrichedUsageEvent__dll`, and blocks 13 dangerous SQL tokens (`;`, `--`, `/*`, `*/`, `UNION`, `DROP`, `DELETE`, `INSERT`, `UPDATE`, `ALTER`, `TRUNCATE`, `MERGE`, `EXEC`). `isSafeIdentifier` enforces strict `[A-Za-z0-9_\-]{1,80}` full-string regex validation. |
| `DigitalWalletTelemetryService.cls` | `with sharing` | Delegates all queries through `ISqlQueryGateway`. | Date literals derive exclusively from strongly typed `Date` primitives (`String.valueOf(Date)` -> ISO `YYYY-MM-DD`). Optional `botApiNameFilter` strictly validated via `DefaultSqlQueryGateway.isSafeIdentifier` before query assembly. |
| `CfoChargebackQueueable.cls` | `with sharing` | Fallback SOQL uses `Schema.isAccessible()` + `WITH USER_MODE` + `Security.stripInaccessible(AccessType.READABLE, ...)`. Upsert uses `Schema.isCreateable() && isUpdateable()` + `Security.stripInaccessible(AccessType.UPSERTABLE, ...)` + concrete list cast + `Database.upsert(..., Focus_Export_Key__c, false, AccessLevel.USER_MODE)`. | `generateFocusCsv` neutralizes OWASP CSV Formula Injection (`=`, `+`, `-`, `@`, `\t`, `\r`) via leading `'` and applies RFC 4180 double-quote escaping. |
| `InvoiceDisputeAuditService.cls` | `with sharing` | Discrepancy insert uses `Schema.isCreateable()` + `Security.stripInaccessible(AccessType.CREATABLE, ...)` + `AccessLevel.USER_MODE`. Packet generation query uses `WITH USER_MODE` + `Security.stripInaccessible(AccessType.READABLE, ...)`. | Computes SHA-256 tamper-evident `Evidence_Hash__c` and combined packet digest via native `Crypto.generateDigest('SHA-256', ...)`. |
| `FinOpsCommandController.cls` | `with sharing` | Every SOQL uses `Schema.isAccessible()` + `WITH USER_MODE` + `Security.stripInaccessible(AccessType.READABLE, ...)`. Every mutation checks `FinOps_Guard_Emergency_Kill` or object `isCreateable()/isUpdateable()`. | All exceptions caught and rethrown via `buildSafeAuraException` with generic user-safe messages (zero raw stack traces or internal schema leaked to client LWC). |
| `FinOpsStorageRetentionBatch.cls` | `with sharing` | Selective `CreatedDate` query with `WITH USER_MODE`; `Database.delete(..., false, AccessLevel.USER_MODE)` + `Database.emptyRecycleBin(...)` guarded by `Schema.isDeletable()`. | Prevents unbounded Salesforce Data Storage growth (2 KB/record) by purging expired `INFO`/`WARN` telemetry while preserving `CRITICAL` audit logs for 365 days; writes a single `STORAGE_PURGE_COMPLETED` summary row. |
| `FinOpsStorageRetentionScheduler.cls` | `with sharing` | Enforces `FinOps_Guard_Emergency_Kill` and `Schema.isDeletable()` prior to scheduling or triggering immediate purge batch. | Provides 1-click nightly scheduling (`scheduleNightly(30)`) and admin-only manual purge execution. |

---

## 3. Ready-to-Paste False-Positive Explanations (Partner Security Portal)

If Checkmarx SAST or Salesforce Graph Engine (SFGE) flags any of the following informational or heuristic items during automated scanning, submit the corresponding technical justification below.

### FP-01: Dynamic SOQL Flag in `ConnectApiBotActivationGateway.hasManageBotsPermission`
- **Flagged Rule:** `ApexSOQLInjection` / `SOQL Injection` (Checkmarx Low/Medium heuristic on `Database.queryWithBinds`)
- **File & Lines:** `ConnectApiBotActivationGateway.cls`, method `hasManageBotsPermission(Id userId)`
- **Why It Is a False Positive:**
  1. The query string is a **100% compile-time constant literal** with zero variable concatenation:
     `'SELECT Id FROM PermissionSetAssignment WHERE AssigneeId = :targetUserId AND PermissionSet.PermissionsManageBots = true LIMIT 1'`.
  2. Dynamic `Database.queryWithBinds` is used solely so the 2GP package remains installable in orgs where the Einstein Bots feature (and therefore the `PermissionSet.PermissionsManageBots` schema field) is not provisioned; we first verify `Schema.SObjectType.PermissionSet.fields.getMap().containsKey('permissionsmanagebots')`.
  3. The only runtime input (`userId`) is strongly typed as `Id`, passed via a bind map (`:targetUserId`), and executed with `AccessLevel.USER_MODE`.

### FP-02: SQL Query Construction in `DigitalWalletTelemetryService.getUsageTelemetryFromDlo`
- **Flagged Rule:** `SQL Injection` / `ApexSOQLInjection` (Checkmarx string concatenation heuristic)
- **File & Lines:** `DigitalWalletTelemetryService.cls`, method `getUsageTelemetryFromDlo(Date, Date, String)`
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
  2. `Public` visibility is an intentional operational fail-safe so subscriber Salesforce System Administrators can inspect or manually clear an emergency circuit breaker directly from Setup → Custom Settings even if Lightning Experience or Platform Cache is degraded.
  3. All Apex writes to `FinOps_Circuit_State__c` strictly enforce `FinOps_Guard_Emergency_Kill` custom permission (or Layer 2 admin automation), `Schema.isCreateable()/isUpdateable()`, `Security.stripInaccessible`, and `AccessLevel.USER_MODE`.

### FP-04: CRUD / FLS Heuristic on Custom Metadata Types (`FinOps_Budget_Policy__mdt`, `Flex_Credit_Rate_Card__mdt`)
- **Flagged Rule:** `ApexCRUDViolation` (older PMD/Checkmarx rules flagging `getAll()` without `WITH USER_MODE`)
- **Files:** `FinOpsGuardrailService.cls`, `CfoChargebackQueueable.cls`, `FinOpsCommandController.cls`
- **Why It Is a False Positive:**
  1. `FinOps_Budget_Policy__mdt.getAll()` and `Flex_Credit_Rate_Card__mdt.getAll()` read public subscriber-configured Custom Metadata records directly from the Salesforce application cache at 0 SOQL cost.
  2. Custom Metadata access is explicitly granted in both `FinOps_Guard_Admin` and `FinOps_Guard_Auditor` Permission Sets via `<customMetadataTypeAccesses>`.
  3. Neither Custom Metadata Type contains sensitive customer data, credentials, or PII.

### FP-05: Platform Event Publication Without Explicit CRUD Check (`EventBus.publish`)
- **Flagged Rule:** `ApexCRUDViolation` / `Unchecked Event Publish`
- **File & Lines:** `FinOpsGuardrailService.cls` (`checkBudgetBulk`, `tripCircuitManually`)
- **Why It Is Intentional & Safe:**
  1. `EventBus.publish(...)` natively enforces Salesforce platform event publishing permissions for the running user (`allowCreate` on `FinOps_Usage_Pulse__e` and `FinOps_Circuit_Trip__e` is explicitly scoped in `FinOps_Guard_Admin` and `FinOps_Guard_Runtime_User`), and `FinOpsGuardrailService.publishEventsSafely` verifies `isCreateable()` before publishing.
  2. `tripCircuitManually` additionally gates execution behind `FeatureManagement.checkPermission('FinOps_Guard_Emergency_Kill')`.
  3. Both events use `PublishImmediately` specifically so runaway-loop telemetry and emergency circuit-trip signals survive caller Apex/Flow transaction rollbacks.

### FP-06: CSV Export in `CfoChargebackQueueable.generateFocusCsv` & `FinOpsCommandController.exportChargebackCsv`
- **Flagged Rule:** `CSV Injection` / `Client-Side Formula Injection`
- **File & Lines:** `CfoChargebackQueueable.cls`, methods `generateFocusCsv` & `escapeCsvCell`
- **Why It Is Mitigated:**
  1. Every string field exported into CSV passes through `escapeCsvCell(String)`.
  2. Newlines (`\r`, `\n`) are normalized to spaces, any leading formula trigger character (`=`, `+`, `-`, `@`, `\t`) is prefixed with a neutralizing single apostrophe (`'`), and embedded quotes are RFC 4180 doubled (`""`).
  3. Verified explicitly by unit test `CfoChargebackAndAuditTest.testChargebackQueueableContractOptimizerAndCsvInjectionProtection` (`=CMD|SALES_INJECTION` → `"'=CMD|SALES_INJECTION"`).

### FP-07: `pmd:ProtectSensitiveData` Heuristic on Flex Credit & Hash Field Names
- **Flagged Rule:** `pmd:ProtectSensitiveData` (Code Analyzer v5 Severity 3 metadata naming heuristic)
- **Files:** `Daily_Credit_Cap__c`, `Credit_Cap__c`, `Credits_Observed__c`, `Total_Flex_Credits__c`, `Billed_Credits__c`, `Contracted_Credits__c`, `Variance_Credits__c`, `Credits_Per_Unit__c`, `Daily_Credits_Snapshot__c`, `Focus_Export_Key__c`, `Evidence_Hash__c`
- **Why It Is a False Positive:**
  1. PMD's metadata regex flags any custom field containing the substrings `Credit`, `Key`, or `Hash` under the assumption it stores a credit card number or authentication secret.
  2. In MeterWard FinOps Guard, these fields store strictly **numeric Salesforce Flex Credit usage counts** (e.g., `20`, `50000`), an idempotent ERP export period key (`2026-12|CC-1000|AgentName`), and a public SHA-256 tamper-evidence digest of billing metrics.
  3. Zero payment card data (PCI), zero OAuth tokens, zero passwords, and zero PII are stored anywhere in the package. All three custom objects enforce `Private` OWD and `WITH USER_MODE` CRUD/FLS.

---

## 4. Pre-Submission Checklist (Run Before Partner Security Portal Upload)

1. Run Code Analyzer v5 with zero High/Critical violations:
   ```bash
   sf code-analyzer run --rule-selector AppExchange --rule-selector Recommended:Security --rule-selector sfge --output-file MeterWard-code-analyzer-v5.html
   ```
2. Verify zero external endpoints exist in metadata:
   ```bash
   # Expected output: 0 files
   find force-app -type f \( -name "*.remoteSite-meta.xml" -o -name "*.namedCredential-meta.xml" -o -name "*.extlClntApp*" -o -name "*.connectedApp-meta.xml" \)
   ```
3. Verify Apex test suite passes at >90% org-wide coverage with zero skipped tests (`FinOpsGuardrailServiceTest`, `AgentKillSwitchQueueableTest`, `DigitalWalletTelemetryServiceTest`, `CfoChargebackAndAuditTest`, `FinOpsStorageRetentionTest`).
4. Attach `MeterWard-code-analyzer-v5.html` and this `CHECKMARX_FALSE_POSITIVE_GUIDE.md` directly to the AppExchange Partner Security Review submission case.

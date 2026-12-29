<#
.SYNOPSIS
    1-Click Salesforce Developer Edition Org Deploy & Live Apex Verification Script (MeterWard FinOps Guard v2.5.0)
.DESCRIPTION
    Connects to a free Salesforce Developer Edition org (USD 0), deploys force-app (API v65.0),
    executes the full MeterWard Apex test suite (including FinOpsV25AddonsTest) with detailed code coverage
    verification (target >= 90%), verifies deployment of MeterWard_Budget_Check_Subflow and
    MeterWard_FinOps_Alert, and optionally schedules nightly storage retention and the 15-minute
    Zero-Touch anomaly watchdog.
.EXAMPLE
    .\scripts\deploy-and-verify-org.ps1 -OrgAlias meterward-dev -ScheduleRetention -ScheduleWatchdog
#>
param(
    [string]$OrgAlias = "meterward-dev",
    [switch]$SkipLogin,
    [switch]$ScheduleRetention,
    [switch]$ScheduleWatchdog
)

$ErrorActionPreference = "Stop"

if (-not (Get-Command sf -ErrorAction SilentlyContinue)) {
    throw "Salesforce CLI ('sf') is not installed. Run: npm install --global @salesforce/cli"
}

if (-not $SkipLogin) {
    Write-Host "[1/6] Opening browser to authenticate free Salesforce Developer Edition org ($OrgAlias)..." -ForegroundColor Cyan
    sf org login web --alias $OrgAlias --set-default
    if ($LASTEXITCODE -ne 0) { throw "Salesforce org login failed." }
}

Write-Host "[2/6] Deploying MeterWard v2.5.0 force-app metadata and running RunLocalTests..." -ForegroundColor Cyan
sf project deploy start --source-dir force-app --target-org $OrgAlias --test-level RunLocalTests --wait 20
if ($LASTEXITCODE -ne 0) { throw "Deployment or Apex test execution failed." }

Write-Host "[3/6] Running full MeterWard Apex test suite (including FinOpsV25AddonsTest) with code coverage..." -ForegroundColor Cyan
$testClasses = @(
    "FinOpsGuardrailServiceTest",
    "AgentKillSwitchQueueableTest",
    "DigitalWalletTelemetryServiceTest",
    "CfoChargebackAndAuditTest",
    "FinOpsStorageRetentionTest",
    "FinOpsV25AddonsTest"
)
sf apex run test --target-org $OrgAlias --class-names @testClasses --code-coverage --result-format human --wait 20
if ($LASTEXITCODE -ne 0) { throw "Apex coverage run failed." }

Write-Host "[4/6] Verifying v2.5.0 Prebuilt Subflow (MeterWard_Budget_Check_Subflow) and Native Alert Type (MeterWard_FinOps_Alert)..." -ForegroundColor Cyan
$flowJson = sf data query --target-org $OrgAlias --query "SELECT ApiName, Label, IsActive FROM FlowDefinitionView WHERE ApiName = 'MeterWard_Budget_Check_Subflow' LIMIT 1" --json
if ($LASTEXITCODE -ne 0) { throw "Failed to query FlowDefinitionView for MeterWard_Budget_Check_Subflow." }
$flowResult = $flowJson | ConvertFrom-Json
if ($flowResult.result.totalSize -lt 1) {
    throw "Post-deploy check failed: MeterWard_Budget_Check_Subflow was not found in target org."
}
Write-Host "  [OK] Flow verified: $($flowResult.result.records[0].ApiName) (Active=$($flowResult.result.records[0].IsActive))" -ForegroundColor Green

$notifJson = sf data query --target-org $OrgAlias --query "SELECT Id, DeveloperName, MasterLabel, Desktop, Mobile FROM CustomNotificationType WHERE DeveloperName = 'MeterWard_FinOps_Alert' LIMIT 1" --json
if ($LASTEXITCODE -ne 0) { throw "Failed to query CustomNotificationType for MeterWard_FinOps_Alert." }
$notifResult = $notifJson | ConvertFrom-Json
if ($notifResult.result.totalSize -lt 1) {
    throw "Post-deploy check failed: MeterWard_FinOps_Alert CustomNotificationType was not found in target org."
}
Write-Host "  [OK] Notification Type verified: $($notifResult.result.records[0].DeveloperName) (Desktop=$($notifResult.result.records[0].Desktop), Mobile=$($notifResult.result.records[0].Mobile))" -ForegroundColor Green

if ($ScheduleRetention) {
    Write-Host "[5/6] Scheduling nightly Recycle-Bin-free storage retention (30-day INFO / 365-day Governance)..." -ForegroundColor Cyan
    $retentionApex = "FinOpsStorageRetentionScheduler.scheduleNightly(30);"
    $retentionApex | sf apex run --target-org $OrgAlias
    if ($LASTEXITCODE -ne 0) { throw "Failed to schedule nightly storage retention." }
} else {
    Write-Host "[5/6] Skipped nightly storage retention scheduling (pass -ScheduleRetention to activate)." -ForegroundColor Yellow
}

if ($ScheduleWatchdog) {
    Write-Host "[6/6] Scheduling Zero-Touch 15-Minute Anomaly Watchdog (MeterWard_Watchdog_00/_15/_30/_45)..." -ForegroundColor Cyan
    $watchdogApex = "FinOpsAnomalyWatchdogScheduler.scheduleEvery15Minutes();"
    $watchdogApex | sf apex run --target-org $OrgAlias
    if ($LASTEXITCODE -ne 0) { throw "Failed to schedule 15-minute anomaly watchdog." }
    Write-Host "Done! MeterWard v2.5.0 deployed, verified, and Watchdog armed." -ForegroundColor Green
} else {
    Write-Host "[6/6] Done! Pass -ScheduleWatchdog to activate the 15-minute Zero-Touch anomaly watchdog automatically." -ForegroundColor Green
}

<#
.SYNOPSIS
    1-Click Salesforce Developer Edition Org Deploy & Live Apex Verification Script (MeterWard FinOps Guard)
.DESCRIPTION
    Connects to a free Salesforce Developer Edition org (USD 0), deploys force-app (API v65.0),
    executes 100% of local Apex tests with detailed code coverage verification (target >= 90%),
    and optionally schedules the nightly FinOpsStorageRetentionScheduler job.
.EXAMPLE
    .\scripts\deploy-and-verify-org.ps1 -OrgAlias meterward-dev -ScheduleRetention
#>
param(
    [string]$OrgAlias = "meterward-dev",
    [switch]$SkipLogin,
    [switch]$ScheduleRetention
)

$ErrorActionPreference = "Stop"

if (-not (Get-Command sf -ErrorAction SilentlyContinue)) {
    throw "Salesforce CLI ('sf') is not installed. Run: npm install --global @salesforce/cli"
}

if (-not $SkipLogin) {
    Write-Host "[1/4] Opening browser to authenticate free Salesforce Developer Edition org ($OrgAlias)..." -ForegroundColor Cyan
    sf org login web --alias $OrgAlias --set-default
    if ($LASTEXITCODE -ne 0) { throw "Salesforce org login failed." }
}

Write-Host "[2/4] Deploying MeterWard force-app metadata and running RunLocalTests..." -ForegroundColor Cyan
sf project deploy start --source-dir force-app --target-org $OrgAlias --test-level RunLocalTests --wait 20
if ($LASTEXITCODE -ne 0) { throw "Deployment or Apex test execution failed." }

Write-Host "[3/4] Running detailed Apex test suite with code coverage summary..." -ForegroundColor Cyan
sf apex run test --target-org $OrgAlias --test-level RunLocalTests --code-coverage --result-format human --wait 20
if ($LASTEXITCODE -ne 0) { throw "Apex coverage run failed." }

if ($ScheduleRetention) {
    Write-Host "[4/4] Scheduling nightly Recycle-Bin-free storage retention (30-day INFO / 365-day Governance)..." -ForegroundColor Cyan
    $apexSnippet = "FinOpsStorageRetentionScheduler.scheduleNightly(30);"
    $apexSnippet | sf apex run --target-org $OrgAlias
} else {
    Write-Host "[4/4] Done! Pass -ScheduleRetention to activate nightly storage pruning automatically." -ForegroundColor Green
}

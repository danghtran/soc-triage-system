#Requires -Version 5.1
<#
.SYNOPSIS
  Generate east-west ICMP between Terraform traffic-test VMs so VNet flow logs + Traffic Analytics can populate NTANetAnalytics (FlowLog rows).

.DESCRIPTION
  Uses Azure CLI `az vm run-command invoke` (no SSH). Requires:
  - Terraform applied with create_traffic_test_vms = true
  - az login with permission to run commands on the VMs

  Traffic Analytics still needs time (often 30+ minutes to hours) after traffic before NTANetAnalytics shows FlowLog rows.

.PARAMETER TerraformDir
  Path to terraform directory (default: ..\terraform from this script).

.PARAMETER Rounds
  How many times to run ping bursts on each VM (default: 6).

.PARAMETER PingCount
  ICMP packets per burst per direction (default: 120).

.PARAMETER SleepSeconds
  Seconds to wait between rounds (default: 45).

.EXAMPLE
  .\scripts\generate-flow-traffic.ps1

.EXAMPLE
  .\scripts\generate-flow-traffic.ps1 -Rounds 10 -PingCount 200 -SleepSeconds 30
#>
param(
  [string] $TerraformDir = "",
  [int] $Rounds = 6,
  [int] $PingCount = 120,
  [int] $SleepSeconds = 45
)

$ErrorActionPreference = "Stop"

function Fail([string] $m) {
  Write-Host "[FAIL] $m" -ForegroundColor Red
  exit 1
}

function Info([string] $m) { Write-Host "[INFO] $m" -ForegroundColor Cyan }
function Ok([string] $m) { Write-Host "[OK]   $m" -ForegroundColor Green }

function Require-AzAndTerraform {
  if (-not (Get-Command az -ErrorAction SilentlyContinue)) { Fail "Install Azure CLI and ensure 'az' is on PATH." }
  if (-not (Get-Command terraform -ErrorAction SilentlyContinue)) { Fail "Install Terraform and ensure 'terraform' is on PATH." }
  $null = & az account show 2>$null
  if ($LASTEXITCODE -ne 0) { Fail "Run: az login" }
}

$ScriptDir = $PSScriptRoot
if ([string]::IsNullOrEmpty($ScriptDir)) {
  $ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
}
$RepoRoot = Split-Path -Parent $ScriptDir
if ([string]::IsNullOrEmpty($TerraformDir)) {
  $TerraformDir = Join-Path $RepoRoot "terraform"
}

if (-not (Test-Path -LiteralPath $TerraformDir -PathType Container)) {
  Fail "Terraform directory not found: $TerraformDir"
}

Require-AzAndTerraform

Push-Location $TerraformDir
try {
  $tfJsonText = & terraform output -json 2>&1 | Out-String
  if ($LASTEXITCODE -ne 0) { Fail "terraform output -json failed: $tfJsonText" }
}
finally {
  Pop-Location
}

$TfJson = $tfJsonText | ConvertFrom-Json

function Get-Tf([string] $Key) {
  $n = $TfJson.$Key
  if ($null -eq $n) { return $null }
  return $n.value
}

$rg = [string] (Get-Tf "resource_group_name")
$vmA = [string] (Get-Tf "traffic_test_vm_a_name")
$vmB = [string] (Get-Tf "traffic_test_vm_b_name")
$ipA = [string] (Get-Tf "traffic_test_vm_a_private_ip")
$ipB = [string] (Get-Tf "traffic_test_vm_b_private_ip")

if ([string]::IsNullOrWhiteSpace($vmA) -or $vmA -eq "null") {
  Fail "No traffic-test VMs in Terraform output. Set create_traffic_test_vms = true, apply, then re-run."
}

Info "Resource group: $rg"
Info "VM A: $vmA ($ipA)  <->  VM B: $vmB ($ipB)"
Info "Running $Rounds round(s) of ping (count=$PingCount each direction). Wait for Traffic Analytics after this (often 30+ min to hours)."
Write-Host ""

for ($r = 1; $r -le $Rounds; $r++) {
  Info "Round $r / $Rounds — A -> B"
  # Build script with -f so '||' is not parsed by Windows PowerShell 5.x (|| is not valid there in double-quoted strings in some cases).
  $scriptA = ('ping -c {0} -i 0.2 -W 2 {1} || true' -f $PingCount, $ipB)
  $null = & az vm run-command invoke `
    --resource-group $rg `
    --name $vmA `
    --command-id RunShellScript `
    --scripts $scriptA `
    -o none
  if ($LASTEXITCODE -ne 0) { Fail ('run-command on {0} failed - verify RBAC and VM agent.' -f $vmA) }

  Info "Round $r / $Rounds — B -> A"
  $scriptB = ('ping -c {0} -i 0.2 -W 2 {1} || true' -f $PingCount, $ipA)
  $null = & az vm run-command invoke `
    --resource-group $rg `
    --name $vmB `
    --command-id RunShellScript `
    --scripts $scriptB `
    -o none
  if ($LASTEXITCODE -ne 0) { Fail ('run-command on {0} failed - verify RBAC and VM agent.' -f $vmB) }

  Ok "Round $r complete."
  if ($r -lt $Rounds -and $SleepSeconds -gt 0) {
    Info "Sleeping $SleepSeconds s..."
    Start-Sleep -Seconds $SleepSeconds
  }
}

Write-Host ""
Ok "Done generating ICMP between VMs. Next: wait for Traffic Analytics, then query NTANetAnalytics or run scripts/validate-e2e.ps1."

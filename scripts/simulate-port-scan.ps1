#Requires -Version 5.1
<#
.SYNOPSIS
  Simulate a TCP port scan from traffic-test VM A to VM B (lab only).

.DESCRIPTION
  Runs nmap against VM B private IP via Azure CLI run-command on VM A.
  Requires enable_port_scan_lab = true. Traffic Analytics may take 30+ minutes
  before NTANetAnalytics shows FlowLog rows and the Sentinel rule can fire.

.PARAMETER TopPorts
  Number of top TCP ports to scan (default 60; rule threshold is often 15 distinct ports).

.EXAMPLE
  .\scripts\simulate-port-scan.ps1
#>
param(
  [string] $TerraformDir = "",
  [int] $TopPorts = 60
)

$ErrorActionPreference = "Stop"

function Fail([string] $m) {
  Write-Host "[FAIL] $m" -ForegroundColor Red
  exit 1
}

function Info([string] $m) { Write-Host "[INFO] $m" -ForegroundColor Cyan }
function Ok([string] $m) { Write-Host "[OK]   $m" -ForegroundColor Green }

$ScriptDir = $PSScriptRoot
if ([string]::IsNullOrEmpty($ScriptDir)) {
  $ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
}
$RepoRoot = Split-Path -Parent $ScriptDir
if ([string]::IsNullOrEmpty($TerraformDir)) {
  $TerraformDir = Join-Path $RepoRoot "terraform"
}

if (-not (Get-Command az -ErrorAction SilentlyContinue)) { Fail "Install Azure CLI (az)." }
if (-not (Get-Command terraform -ErrorAction SilentlyContinue)) { Fail "Install Terraform." }
$null = & az account show 2>$null
if ($LASTEXITCODE -ne 0) { Fail "Run: az login" }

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

$labOn = Get-Tf "port_scan_lab_enabled"
if ($labOn -ne $true) {
  Fail "Port-scan lab not enabled. Set enable_port_scan_lab = true, create_traffic_test_vms = true, terraform apply, then re-run."
}

$rg = [string] (Get-Tf "resource_group_name")
$vmA = [string] (Get-Tf "traffic_test_vm_a_name")
$targetIp = [string] (Get-Tf "traffic_test_vm_b_private_ip")

Info "Scanner VM: $vmA -> target $targetIp (nmap --top-ports $TopPorts)"
Info "Traffic Analytics delay: often 30+ minutes before NTANetAnalytics FlowLog rows appear."

$script = @"
set -e
TARGET_IP='$targetIp'
TOP_PORTS=$TopPorts
if ! command -v nmap >/dev/null 2>&1; then
  apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nmap
fi
nmap -sT -Pn -n --open --top-ports "\$TOP_PORTS" "\$TARGET_IP" || true
echo "nmap finished"
"@

$null = & az vm run-command invoke `
  --resource-group $rg `
  --name $vmA `
  --command-id RunShellScript `
  --scripts $script `
  -o json
if ($LASTEXITCODE -ne 0) { Fail "run-command on $vmA failed." }

Ok "Port scan simulation finished."
Info "Query: NTANetAnalytics | where SubType == 'FlowLog' and DestIp == '$targetIp' | summarize dcount(DestPort) by SrcIp, bin(TimeGenerated, 5m)"
Info "Sentinel rule: Port scan (lab)"

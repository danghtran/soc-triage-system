#Requires -Version 5.1
<#
.SYNOPSIS
  Simulate SSH brute-force attempts from traffic-test VM A to VM B (lab only).

.DESCRIPTION
  Runs failed password SSH attempts via Azure CLI run-command on VM A (attacker) targeting
  VM B private IP. Requires enable_ssh_brute_force_lab = true and terraform apply.

  After simulation, wait for syslog ingestion (often 5–15 minutes) and Sentinel rule schedule
  (default PT5M) before expecting an incident.

.PARAMETER Attempts
  Number of failed SSH attempts (default 20; rule threshold is usually 5).

.EXAMPLE
  .\scripts\simulate-ssh-brute-force.ps1
#>
param(
  [string] $TerraformDir = "",
  [int] $Attempts = 20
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

$labOn = Get-Tf "ssh_brute_force_lab_enabled"
if ($labOn -ne $true) {
  Fail "SSH lab not enabled. Set enable_ssh_brute_force_lab = true, create_traffic_test_vms = true, terraform apply, then re-run."
}

$rg = [string] (Get-Tf "resource_group_name")
$vmA = [string] (Get-Tf "traffic_test_vm_a_name")
$targetIp = [string] (Get-Tf "traffic_test_vm_b_private_ip")
$labUser = [string] (Get-Tf "ssh_brute_force_lab_username")
if ([string]::IsNullOrWhiteSpace($labUser)) { $labUser = "labtarget" }

Info "Attacker VM: $vmA -> target $targetIp (user $labUser)"
Info "Running $Attempts failed SSH password attempts..."

$script = @"
set -e
TARGET_IP='$targetIp'
LAB_USER='$labUser'
ATTEMPTS=$Attempts
if ! command -v sshpass >/dev/null 2>&1; then
  apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq sshpass
fi
for i in \$(seq 1 \$ATTEMPTS); do
  sshpass -p "wrong-\$i" ssh -o StrictHostKeyChecking=no -o ConnectTimeout=3 -o PreferredAuthentications=password -o PubkeyAuthentication=no "\${LAB_USER}@\${TARGET_IP}" exit 2>/dev/null || true
  sleep 0.4
done
echo "done \$ATTEMPTS attempts"
"@

$null = & az vm run-command invoke `
  --resource-group $rg `
  --name $vmA `
  --command-id RunShellScript `
  --scripts $script `
  -o json
if ($LASTEXITCODE -ne 0) { Fail "run-command on $vmA failed." }

Ok "Simulation finished. Verify syslog in Log Analytics (Syslog table), then Sentinel incident for rule 'SSH brute force (lab)'."
Info "Query hint: Syslog | where TimeGenerated > ago(30m) | where SyslogMessage has 'Failed password'"

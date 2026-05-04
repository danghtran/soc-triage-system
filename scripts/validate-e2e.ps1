#Requires -Version 5.1
<#
.SYNOPSIS
  Windows validation script for README "Validate end-to-end behavior" (same checks as validate-e2e.sh).

.DESCRIPTION
  Prerequisites: Terraform on PATH, Azure CLI (az) logged in, optional OpenSSH client (ssh.exe) for VM checks.
  No jq required — uses ConvertFrom-Json.

.PARAMETER TerraformDir
  Path to the terraform directory (default: ..\terraform relative to this script).

.PARAMETER SkipFunctionInvoke
  Do not POST to the Function App (skips Azure OpenAI call).

.PARAMETER SkipSsh
  Do not SSH to traffic-test VMs.

.PARAMETER IncludeSlowLogAnalytics
  Run the heavy `union *` NetworkAnalytics table discovery (can take many minutes on large workspaces). Default is off.

.EXAMPLE
  .\scripts\validate-e2e.ps1

.EXAMPLE
  $env:FUNCTION_KEY = '<function-key>'
  $env:TRAFFIC_TEST_SSH_KEY = "$env:USERPROFILE\.ssh\id_ed25519"
  .\scripts\validate-e2e.ps1

  Logic App: if `az logic workflow show` is missing: az extension add --name logic --yes
#>
param(
  [string] $TerraformDir = "",
  [switch] $SkipFunctionInvoke,
  [switch] $SkipSsh,
  [switch] $IncludeSlowLogAnalytics
)

$ErrorActionPreference = "Continue"

function Info([string] $m) { Write-Host "[INFO] $m" -ForegroundColor Cyan }
function Warn([string] $m) { Write-Host "[WARN] $m" -ForegroundColor Yellow }
function Ok([string] $m) { Write-Host "[OK]   $m" -ForegroundColor Green }
function Fail([string] $m) { Write-Host "[FAIL] $m" -ForegroundColor Red }

function Require-Command([string] $Name) {
  if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
    Fail "Missing required command: $Name"
    exit 1
  }
}

function Get-TfStringValue($TfJson, [string] $Key) {
  $node = $TfJson.$Key
  if ($null -eq $node) { return $null }
  $v = $node.value
  if ($null -eq $v) { return $null }
  return [string] $v
}

$ScriptDir = $PSScriptRoot
if ([string]::IsNullOrEmpty($ScriptDir)) {
  $ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
}
$RepoRoot = Split-Path -Parent $ScriptDir
if ([string]::IsNullOrEmpty($TerraformDir)) {
  $TerraformDir = Join-Path $RepoRoot "terraform"
}

$sshUser = if ($env:TRAFFIC_TEST_SSH_USER) { $env:TRAFFIC_TEST_SSH_USER } else { "azureuser" }

Require-Command "terraform"
Require-Command "az"

$azWho = & az account show 2>$null
if ($LASTEXITCODE -ne 0) {
  Fail "Azure CLI not logged in. Run: az login"
  exit 1
}

if (-not (Test-Path -LiteralPath $TerraformDir -PathType Container)) {
  Fail "Terraform directory not found: $TerraformDir"
  exit 1
}

Info "Using Terraform directory: $TerraformDir"
Push-Location $TerraformDir
try {
  $tfJsonText = & terraform output -json 2>&1 | Out-String
  if ($LASTEXITCODE -ne 0) {
    Fail "terraform output -json failed: $tfJsonText"
    exit 1
  }
}
finally {
  Pop-Location
}

$TfJson = $tfJsonText | ConvertFrom-Json

$rg = Get-TfStringValue $TfJson "resource_group_name"
$lawName = Get-TfStringValue $TfJson "log_analytics_workspace_name"
$fnName = Get-TfStringValue $TfJson "function_app_name"
$fnHost = Get-TfStringValue $TfJson "function_app_default_hostname"
$playbookName = Get-TfStringValue $TfJson "sentinel_playbook_name"

$vmA = Get-TfStringValue $TfJson "traffic_test_vm_a_public_ip"
$vmB = Get-TfStringValue $TfJson "traffic_test_vm_b_public_ip"
$vmAPriv = Get-TfStringValue $TfJson "traffic_test_vm_a_private_ip"
$vmBPriv = Get-TfStringValue $TfJson "traffic_test_vm_b_private_ip"

if ([string]::IsNullOrEmpty($rg) -or $rg -eq "null") {
  Fail "Could not read resource_group_name from terraform output"
  exit 1
}

$lawCustomerId = (& az monitor log-analytics workspace show `
    --resource-group $rg `
    --workspace-name $lawName `
    --query customerId -o tsv 2>$null).Trim()
if ([string]::IsNullOrEmpty($lawCustomerId)) {
  Fail "Could not resolve Log Analytics customerId for workspace $lawName in $rg"
  exit 1
}

Info "Resource group: $rg"
Info "Log Analytics workspace: $lawName (customerId: $lawCustomerId)"
Write-Host ""

# --- A) Traffic-test VMs (optional SSH) ---
if (-not [string]::IsNullOrEmpty($vmA) -and $vmA -ne "null") {
  Info "Traffic-test VMs: A public=$vmA private=$vmAPriv | B public=$vmB private=$vmBPriv"
  if ($SkipSsh) {
    Warn "Skipping SSH checks (-SkipSsh)"
  }
  elseif ($env:TRAFFIC_TEST_SSH_KEY -and (Test-Path -LiteralPath $env:TRAFFIC_TEST_SSH_KEY)) {
    $sshExe = Get-Command "ssh" -ErrorAction SilentlyContinue
    if (-not $sshExe) {
      Warn "ssh.exe not on PATH; install OpenSSH Client (Windows Optional Feature) or skip VM checks."
    }
    else {
      foreach ($pair in @(
          @{ Label = "A"; Ip = $vmA }
          @{ Label = "B"; Ip = $vmB }
        )) {
        if ([string]::IsNullOrEmpty($pair.Ip) -or $pair.Ip -eq "null") {
          Warn "VM $($pair.Label) has no public IP; skip SSH"
          continue
        }
        $sshArgs = @(
          "-i", $env:TRAFFIC_TEST_SSH_KEY,
          "-o", "BatchMode=yes",
          "-o", "StrictHostKeyChecking=accept-new",
          "-o", "ConnectTimeout=15",
          "${sshUser}@$($pair.Ip)",
          "systemctl is-active ping-peer.service"
        )
        try {
          $out = & ssh.exe @sshArgs 2>$null
          if ($LASTEXITCODE -eq 0 -and ($out -eq "active")) {
            Ok "VM $($pair.Label) ($($pair.Ip)): ping-peer.service is active"
          }
          elseif ($LASTEXITCODE -eq 0) {
            Warn "VM $($pair.Label) ($($pair.Ip)): ping-peer.service state: $out"
          }
          else {
            Warn "VM $($pair.Label) ($($pair.Ip)): SSH check failed (key/user/firewall?)"
          }
        }
        catch {
          Warn "VM $($pair.Label) ($($pair.Ip)): SSH error: $_"
        }
      }
    }
  }
  else {
    Warn "TRAFFIC_TEST_SSH_KEY not set or file missing; skipping SSH. Example: `$env:TRAFFIC_TEST_SSH_KEY = '$env:USERPROFILE\.ssh\id_ed25519'"
  }
}
else {
  Info "No traffic-test VM outputs (create_traffic_test_vms may be false); skipping VM checks"
}
Write-Host ""

# --- B) Log Analytics: Traffic Analytics table ---
# Fast: take 1 avoids a full 2h scan (summarize count/min/max can run a very long time on large tables).
Info "VNet Traffic Analytics writes to NTANetAnalytics (not AzureNetworkAnalytics_CL; that name is NSG-centric in Microsoft docs)."
Info "Querying NTANetAnalytics (sample FlowLog row in last 2h, fast check)..."
$taQuery = "NTANetAnalytics | where TimeGenerated > ago(2h) and SubType == 'FlowLog' | take 1 | project TimeGenerated, SrcIp, DestIp, FlowType"
$taRaw = & az monitor log-analytics query --workspace $lawCustomerId --analytics-query $taQuery -o json 2>&1
$taErr = ($taRaw | Out-String)
if ($LASTEXITCODE -ne 0) {
  if ($taErr -match "Failed to resolve table|could not find table") {
    Info "NTANetAnalytics: table not in workspace yet (unexpected for VNet TA; confirm flow log + TA workspace link)."
  }
  else {
    Warn "Log Analytics query failed or returned error:"
    Write-Host $taErr
  }
}
else {
  try {
    $ta = $taErr | ConvertFrom-Json
    if ($ta -is [System.Array]) {
      if ($ta.Count -eq 0) {
        Warn "NTANetAnalytics (2h): no FlowLog rows in window (TA may still be aggregating or no recent flows)."
      }
      else {
        Ok "NTANetAnalytics (2h): sample FlowLog row: $($ta[0] | ConvertTo-Json -Compress)"
      }
    }
    else {
      Warn "Unexpected query response:"
      Write-Host $taErr
    }
  }
  catch {
    Warn "Could not parse Traffic Analytics query JSON: $_"
    Write-Host $taErr
  }
}

if ($IncludeSlowLogAnalytics) {
  Info "Running slow union * table discovery (can take many minutes on large workspaces)..."
  $unionQuery = 'union * | where $table contains "NetworkAnalytics" | summarize c=count() by $table | order by c desc | take 10'
  $naRaw = & az monitor log-analytics query --workspace $lawCustomerId --analytics-query $unionQuery -o table 2>&1
  if ($LASTEXITCODE -eq 0) {
    $naStr = ($naRaw | Out-String).Trim()
    if ([string]::IsNullOrWhiteSpace($naStr)) {
      Warn "No NetworkAnalytics tables in sample union query (empty or not ingested)."
    }
    else {
      Write-Host $naStr
      Ok "Union sample query completed (see table above)"
    }
  }
  else {
    Warn "Union table discovery query failed (workspace permissions, timeout, or heavy workspace)."
  }
}
else {
  Info "Skipping slow 'union *' NetworkAnalytics discovery (use -IncludeSlowLogAnalytics to run it)."
}
Write-Host ""

# --- C) Sentinel incidents ---
Info "SecurityIncident (any row in last 7d, fast check)..."
$siQuery = "SecurityIncident | where TimeGenerated > ago(7d) | take 1 | project TimeGenerated, Title"
$siRaw = & az monitor log-analytics query --workspace $lawCustomerId --analytics-query $siQuery -o json 2>&1
if ($LASTEXITCODE -eq 0) {
  try {
    $si = ($siRaw | Out-String) | ConvertFrom-Json
    if ($si -is [System.Array]) {
      if ($si.Count -eq 0) {
        Warn "SecurityIncident (7d): none (rule may not have fired yet)."
      }
      else {
        Ok "SecurityIncident (7d): found at least one (sample: $($si[0] | ConvertTo-Json -Compress))"
      }
    }
    else {
      Warn "No SecurityIncident summary (unexpected shape)."
    }
  }
  catch {
    Warn "SecurityIncident query JSON parse failed: $_"
  }
}
else {
  Warn "SecurityIncident query failed."
}
Write-Host ""

# --- D) Function App ---
Info "Function App state..."
$faState = (& az functionapp show --resource-group $rg --name $fnName --query state -o tsv 2>$null).Trim()
if ($faState -eq "Running") {
  Ok "Function App ${fnName}: $faState"
}
else {
  Warn "Function App ${fnName}: state=$faState (check name/RBAC)"
}

if ($SkipFunctionInvoke) {
  Warn "Skipping Function HTTP invoke (-SkipFunctionInvoke)"
}
elseif ([string]::IsNullOrEmpty($env:FUNCTION_KEY)) {
  Warn "FUNCTION_KEY not set; skipping POST to https://${fnHost}/api/sentinel-responder"
}
else {
  Info "POSTing test payload to Function (invokes Azure OpenAI)..."
  $uri = "https://${fnHost}/api/sentinel-responder"
  $headers = @{
    "Content-Type"    = "application/json"
    "x-functions-key" = $env:FUNCTION_KEY
  }
  try {
    $resp = Invoke-WebRequest -Uri $uri -Method Post -Headers $headers -Body "{}" -UseBasicParsing -TimeoutSec 120
    $code = [int] $resp.StatusCode
    if ($code -eq 200) {
      $bodyObj = $resp.Content | ConvertFrom-Json
      if ($null -ne $bodyObj.recommendation) {
        Ok "Function returned 200 with .recommendation JSON field"
      }
      else {
        Warn "Function returned 200 but response missing .recommendation; body:"
        Write-Host $resp.Content
      }
    }
    else {
      Warn "Function HTTP status: $code (expected 200). Response:"
      Write-Host $resp.Content
    }
  }
  catch {
    $status = $null
    if ($_.Exception.Response) {
      $status = [int] $_.Exception.Response.StatusCode
    }
    Warn "Function HTTP request failed (status=$status): $($_.Exception.Message)"
    try {
      $reader = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream())
      Write-Host $reader.ReadToEnd()
    }
    catch { }
  }
}
Write-Host ""

# --- E) Logic App playbook ---
if (-not [string]::IsNullOrEmpty($playbookName) -and $playbookName -ne "null") {
  Info "Logic App workflow (playbook): $playbookName"
  $wfState = (& az logic workflow show --resource-group $rg --name $playbookName --query state -o tsv 2>$null).Trim()
  if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrEmpty($wfState)) {
    Ok "Workflow state: $wfState"
  }
  else {
    Warn "Could not read workflow state (install 'az logic' extension or check name): $playbookName"
  }
}
else {
  Info "No sentinel_playbook_name in outputs (create_sentinel_playbook may be false)"
}

Info "Done. Review [WARN] lines; many are expected until Traffic Analytics and Sentinel rules produce data."

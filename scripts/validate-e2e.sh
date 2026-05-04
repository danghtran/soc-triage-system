#!/usr/bin/env bash
# Validate deployment against README "Validate end-to-end behavior" checks.
# Prerequisites: terraform, az (logged in), jq, curl; optional SSH private key for traffic-test VMs.
# Windows: use scripts/validate-e2e.ps1 (PowerShell; no jq).
#
# Usage:
#   ./scripts/validate-e2e.sh [--terraform-dir DIR] [--skip-function-invoke] [--skip-ssh] [--include-slow-log-analytics]
#
# Environment:
#   FUNCTION_KEY          If set, POSTs {} to the responder Function (calls Azure OpenAI on the backend).
#   TRAFFIC_TEST_SSH_KEY  If set, SSHes to traffic-test VMs and checks ping-peer.service (BatchMode).
#   TRAFFIC_TEST_SSH_USER Default: azureuser
#
# Logic App workflow check uses: az logic workflow show
# If that command is missing: az extension add --name logic --yes

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
TF_DIR="${TF_DIR:-${REPO_ROOT}/terraform}"

SKIP_FUNCTION_INVOKE=0
SKIP_SSH=0
INCLUDE_SLOW_LOG_ANALYTICS=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --terraform-dir)
      TF_DIR="$2"
      shift 2
      ;;
    --skip-function-invoke)
      SKIP_FUNCTION_INVOKE=1
      shift
      ;;
    --skip-ssh)
      SKIP_SSH=1
      shift
      ;;
    --include-slow-log-analytics)
      INCLUDE_SLOW_LOG_ANALYTICS=1
      shift
      ;;
    -h | --help)
      sed -n '1,20p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

TRAFFIC_TEST_SSH_USER="${TRAFFIC_TEST_SSH_USER:-azureuser}"

warn() { echo "[WARN] $*" >&2; }
info() { echo "[INFO] $*" >&2; }
ok() { echo "[OK]   $*" >&2; }
fail() { echo "[FAIL] $*" >&2; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    fail "Missing required command: $1"
    exit 1
  }
}

need_cmd terraform
need_cmd az
need_cmd jq
need_cmd curl

if ! az account show >/dev/null 2>&1; then
  fail "Azure CLI not logged in. Run: az login"
  exit 1
fi

if [[ ! -d "$TF_DIR" ]]; then
  fail "Terraform directory not found: $TF_DIR"
  exit 1
fi

info "Using Terraform directory: $TF_DIR"
pushd "$TF_DIR" >/dev/null
TF_JSON="$(terraform output -json)"
popd >/dev/null

RG="$(echo "$TF_JSON" | jq -r '.resource_group_name.value')"
LAW_NAME="$(echo "$TF_JSON" | jq -r '.log_analytics_workspace_name.value')"
FN_NAME="$(echo "$TF_JSON" | jq -r '.function_app_name.value')"
FN_HOST="$(echo "$TF_JSON" | jq -r '.function_app_default_hostname.value')"
PLAYBOOK_NAME="$(echo "$TF_JSON" | jq -r '.sentinel_playbook_name.value // empty | if . == null then "" else . end')"

VM_A_IP="$(echo "$TF_JSON" | jq -r '.traffic_test_vm_a_public_ip.value // empty')"
VM_B_IP="$(echo "$TF_JSON" | jq -r '.traffic_test_vm_b_public_ip.value // empty')"
VM_A_PRIV="$(echo "$TF_JSON" | jq -r '.traffic_test_vm_a_private_ip.value // empty')"
VM_B_PRIV="$(echo "$TF_JSON" | jq -r '.traffic_test_vm_b_private_ip.value // empty')"

if [[ -z "$RG" || "$RG" == "null" ]]; then
  fail "Could not read resource_group_name from terraform output"
  exit 1
fi

LAW_CUSTOMER_ID="$(az monitor log-analytics workspace show \
  --resource-group "$RG" \
  --workspace-name "$LAW_NAME" \
  --query customerId -o tsv 2>/dev/null || true)"

if [[ -z "$LAW_CUSTOMER_ID" ]]; then
  fail "Could not resolve Log Analytics customerId for workspace $LAW_NAME in $RG"
  exit 1
fi

info "Resource group: $RG"
info "Log Analytics workspace: $LAW_NAME (customerId: $LAW_CUSTOMER_ID)"
echo ""

# --- A) Traffic-test VMs (optional SSH) ---
if [[ -n "$VM_A_IP" && "$VM_A_IP" != "null" ]]; then
  info "Traffic-test VMs: A public=$VM_A_IP private=${VM_A_PRIV:-?} | B public=$VM_B_IP private=${VM_B_PRIV:-?}"
  if [[ "$SKIP_SSH" -eq 1 ]]; then
    warn "Skipping SSH checks (--skip-ssh)"
  elif [[ -n "${TRAFFIC_TEST_SSH_KEY:-}" && -f "$TRAFFIC_TEST_SSH_KEY" ]]; then
    for pair in "A:$VM_A_IP" "B:$VM_B_IP"; do
      label="${pair%%:*}"
      ip="${pair##*:}"
      if [[ -z "$ip" || "$ip" == "null" ]]; then
        warn "VM $label has no public IP in output; skip SSH"
        continue
      fi
      if out="$(ssh -i "$TRAFFIC_TEST_SSH_KEY" -o BatchMode=yes -o StrictHostKeyChecking=accept-new \
        -o ConnectTimeout=15 "${TRAFFIC_TEST_SSH_USER}@${ip}" 'systemctl is-active ping-peer.service' 2>/dev/null)"; then
        if [[ "$out" == "active" ]]; then
          ok "VM $label ($ip): ping-peer.service is active"
        else
          warn "VM $label ($ip): ping-peer.service state: $out"
        fi
      else
        warn "VM $label ($ip): SSH check failed (key/user/firewall?)"
      fi
    done
  else
    warn "TRAFFIC_TEST_SSH_KEY not set or missing file; skipping SSH. Manual: ssh ${TRAFFIC_TEST_SSH_USER}@$VM_A_IP 'systemctl status ping-peer.service'"
  fi
else
  info "No traffic-test VM outputs (create_traffic_test_vms may be false); skipping VM checks"
fi
echo ""

# --- B) Log Analytics: Traffic Analytics table ---
# Fast path: take 1 row (avoids full 2h table scan from summarize). Full scans can run a long time on busy workspaces.
info "VNet Traffic Analytics writes to NTANetAnalytics (not AzureNetworkAnalytics_CL; that name is NSG-centric in Microsoft docs)."
info "Querying NTANetAnalytics (sample FlowLog row in last 2h, fast check)..."
if ! TA_OUT="$(az monitor log-analytics query \
  --workspace "$LAW_CUSTOMER_ID" \
  --analytics-query 'NTANetAnalytics | where TimeGenerated > ago(2h) and SubType == "FlowLog" | take 1 | project TimeGenerated, SrcIp, DestIp, FlowType' \
  -o json 2>&1)"; then
  if echo "$TA_OUT" | grep -qiE "Failed to resolve table|could not find table"; then
    info "NTANetAnalytics: table not in workspace yet (unexpected for VNet TA; confirm flow log + TA workspace link)."
  else
    warn "Log Analytics query failed or returned error:"
    echo "$TA_OUT" >&2
  fi
else
  ta_len="$(echo "$TA_OUT" | jq 'length')"
  if [[ "$ta_len" == "0" ]]; then
    warn "NTANetAnalytics (2h): no FlowLog rows in window (TA may still be aggregating or no recent flows)."
  elif echo "$TA_OUT" | jq -e '.[0].TimeGenerated' >/dev/null 2>&1; then
    ok "NTANetAnalytics (2h): sample FlowLog row: $(echo "$TA_OUT" | jq -c '.[0]')"
  else
    warn "Unexpected query response:"
    echo "$TA_OUT" >&2
  fi
fi

if [[ "$INCLUDE_SLOW_LOG_ANALYTICS" -eq 1 ]]; then
  info "Running slow union * table discovery (can take many minutes on large workspaces)..."
  if NA_TABLES="$(az monitor log-analytics query \
    --workspace "$LAW_CUSTOMER_ID" \
    --analytics-query 'union * | where $table contains "NetworkAnalytics" | summarize c=count() by $table | order by c desc | take 10' \
    -o table 2>/dev/null)"; then
    if [[ -z "$(echo "$NA_TABLES" | tr -d '[:space:]')" ]]; then
      warn "No NetworkAnalytics tables in sample union query (empty or not ingested)."
    else
      echo "$NA_TABLES"
      ok "Union sample query completed (see table above)"
    fi
  else
    warn "Union table discovery query failed (workspace permissions, timeout, or heavy workspace)."
  fi
else
  info "Skipping slow 'union *' NetworkAnalytics discovery (pass --include-slow-log-analytics to run it)."
fi
echo ""

# --- C) Sentinel incidents ---
info "SecurityIncident (any row in last 7d, fast check)..."
if SI_OUT="$(az monitor log-analytics query \
  --workspace "$LAW_CUSTOMER_ID" \
  --analytics-query "SecurityIncident | where TimeGenerated > ago(7d) | take 1 | project TimeGenerated, Title" \
  -o json 2>/dev/null)"; then
  si_len="$(echo "$SI_OUT" | jq 'length')"
  if [[ "$si_len" == "0" ]]; then
    warn "SecurityIncident (7d): none (rule may not have fired yet)."
  else
    ok "SecurityIncident (7d): found at least one (sample: $(echo "$SI_OUT" | jq -c '.[0]'))"
  fi
else
  warn "SecurityIncident query failed."
fi
echo ""

# --- D) Function App ---
info "Function App state..."
FA_STATE="$(az functionapp show --resource-group "$RG" --name "$FN_NAME" --query state -o tsv 2>/dev/null || true)"
if [[ "$FA_STATE" == "Running" ]]; then
  ok "Function App $FN_NAME: $FA_STATE"
else
  warn "Function App $FN_NAME: state=${FA_STATE:-unknown} (check name/RBAC)"
fi

if [[ "$SKIP_FUNCTION_INVOKE" -eq 1 ]]; then
  warn "Skipping Function HTTP invoke (--skip-function-invoke)"
elif [[ -z "${FUNCTION_KEY:-}" ]]; then
  warn "FUNCTION_KEY not set; skipping POST to https://${FN_HOST}/api/sentinel-responder"
else
  info "POSTing test payload to Function (invokes Azure OpenAI)..."
  fn_tmp="$(mktemp)"
  HTTP_CODE="$(curl -sS -o "$fn_tmp" -w '%{http_code}' \
    -X POST "https://${FN_HOST}/api/sentinel-responder" \
    -H "Content-Type: application/json" \
    -H "x-functions-key: ${FUNCTION_KEY}" \
    -d '{}' || true)"
  if [[ "$HTTP_CODE" == "200" ]]; then
    if jq -e '.recommendation' "$fn_tmp" >/dev/null 2>&1; then
      ok "Function returned 200 with .recommendation JSON field"
    else
      warn "Function returned 200 but response missing .recommendation; body:"
      cat "$fn_tmp" >&2 || true
    fi
  else
    warn "Function HTTP status: $HTTP_CODE (expected 200). Response:"
    cat "$fn_tmp" 2>/dev/null || true
  fi
  rm -f "$fn_tmp"
fi
echo ""

# --- E) Logic App playbook ---
if [[ -n "$PLAYBOOK_NAME" && "$PLAYBOOK_NAME" != "null" ]]; then
  info "Logic App workflow (playbook): $PLAYBOOK_NAME"
  if WF_STATE="$(az logic workflow show --resource-group "$RG" --name "$PLAYBOOK_NAME" --query state -o tsv 2>/dev/null)"; then
    ok "Workflow state: $WF_STATE"
  else
    warn "Could not read workflow state (install 'az logic' extension or check name): $PLAYBOOK_NAME"
  fi
else
  info "No sentinel_playbook_name in outputs (create_sentinel_playbook may be false)"
fi

info "Done. Review [WARN] lines; many are expected until Traffic Analytics and Sentinel rules produce data."

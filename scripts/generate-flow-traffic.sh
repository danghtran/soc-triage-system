#!/usr/bin/env bash
# Generate east-west ICMP between Terraform traffic-test VMs so VNet flow logs + Traffic Analytics
# can populate NTANetAnalytics (FlowLog rows). Uses `az vm run-command invoke` (no SSH).
#
# Requires: terraform, az (logged in), VMs from create_traffic_test_vms = true.
# Traffic Analytics still needs time (often 30+ min to hours) after this before the table appears.
#
# Usage:
#   ./scripts/generate-flow-traffic.sh [--terraform-dir DIR] [--rounds N] [--ping-count N] [--sleep SEC]
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
TF_DIR="${TF_DIR:-${REPO_ROOT}/terraform}"
ROUNDS=6
PING_COUNT=120
SLEEP_SEC=45

while [[ $# -gt 0 ]]; do
  case "$1" in
    --terraform-dir) TF_DIR="$2"; shift 2 ;;
    --rounds) ROUNDS="$2"; shift 2 ;;
    --ping-count) PING_COUNT="$2"; shift 2 ;;
    --sleep) SLEEP_SEC="$2"; shift 2 ;;
    -h|--help) sed -n '1,18p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

fail() { echo "[FAIL] $*" >&2; exit 1; }
info() { echo "[INFO] $*" >&2; }
ok() { echo "[OK]   $*" >&2; }

command -v az >/dev/null 2>&1 || fail "Install Azure CLI (az)."
command -v terraform >/dev/null 2>&1 || fail "Install Terraform."
az account show >/dev/null 2>&1 || fail "Run: az login"
[[ -d "$TF_DIR" ]] || fail "Terraform directory not found: $TF_DIR"

pushd "$TF_DIR" >/dev/null
TF_JSON="$(terraform output -json)"
popd >/dev/null

rg="$(echo "$TF_JSON" | jq -r '.resource_group_name.value')"
vm_a="$(echo "$TF_JSON" | jq -r '.traffic_test_vm_a_name.value // empty')"
vm_b="$(echo "$TF_JSON" | jq -r '.traffic_test_vm_b_name.value // empty')"
ip_a="$(echo "$TF_JSON" | jq -r '.traffic_test_vm_a_private_ip.value // empty')"
ip_b="$(echo "$TF_JSON" | jq -r '.traffic_test_vm_b_private_ip.value // empty')"

if [[ -z "$vm_a" || "$vm_a" == "null" ]]; then
  fail "No traffic-test VMs in Terraform output. Set create_traffic_test_vms = true, terraform apply, then re-run."
fi

info "Resource group: $rg"
info "VM A: $vm_a ($ip_a)  <->  VM B: $vm_b ($ip_b)"
info "Running $ROUNDS round(s), ping count=$PING_COUNT each direction. TA delay after traffic is normal (30+ min to hours)."
echo ""

for ((r = 1; r <= ROUNDS; r++)); do
  info "Round $r / $ROUNDS — A -> B"
  az vm run-command invoke \
    --resource-group "$rg" \
    --name "$vm_a" \
    --command-id RunShellScript \
    --scripts "ping -c ${PING_COUNT} -i 0.2 -W 2 ${ip_b} || true" \
    -o none

  info "Round $r / $ROUNDS — B -> A"
  az vm run-command invoke \
    --resource-group "$rg" \
    --name "$vm_b" \
    --command-id RunShellScript \
    --scripts "ping -c ${PING_COUNT} -i 0.2 -W 2 ${ip_a} || true" \
    -o none

  ok "Round $r complete."
  if [[ "$r" -lt "$ROUNDS" && "$SLEEP_SEC" -gt 0 ]]; then
    info "Sleeping ${SLEEP_SEC}s..."
    sleep "$SLEEP_SEC"
  fi
done

echo ""
ok "Done. Wait for Traffic Analytics, then query NTANetAnalytics or run validate-e2e script."

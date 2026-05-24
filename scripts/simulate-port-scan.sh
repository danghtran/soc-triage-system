#!/usr/bin/env bash
# Simulate TCP port scan from traffic-test VM A to VM B (lab only).
set -euo pipefail

TOP_PORTS="${1:-60}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
TF_DIR="${TF_DIR:-${REPO_ROOT}/terraform}"

command -v az >/dev/null || { echo "[FAIL] Install Azure CLI"; exit 1; }
command -v terraform >/dev/null || { echo "[FAIL] Install Terraform"; exit 1; }
command -v jq >/dev/null || { echo "[FAIL] Install jq"; exit 1; }
az account show >/dev/null || { echo "[FAIL] Run: az login"; exit 1; }

TF_JSON="$(terraform -chdir="${TF_DIR}" output -json)"

lab_on="$(echo "${TF_JSON}" | jq -r '.port_scan_lab_enabled.value // false')"
if [[ "${lab_on}" != "true" ]]; then
  echo "[FAIL] Port-scan lab not enabled. Set enable_port_scan_lab = true, apply, then re-run."
  exit 1
fi

rg="$(echo "${TF_JSON}" | jq -r '.resource_group_name.value')"
vm_a="$(echo "${TF_JSON}" | jq -r '.traffic_test_vm_a_name.value')"
target_ip="$(echo "${TF_JSON}" | jq -r '.traffic_test_vm_b_private_ip.value')"

echo "[INFO] Scanner ${vm_a} -> ${target_ip} (nmap --top-ports ${TOP_PORTS})"
echo "[INFO] Traffic Analytics may take 30+ minutes before FlowLog rows appear."

remote_script=$(cat <<EOS
set -e
TARGET_IP='${target_ip}'
TOP_PORTS=${TOP_PORTS}
if ! command -v nmap >/dev/null 2>&1; then
  apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nmap
fi
nmap -sT -Pn -n --open --top-ports "\${TOP_PORTS}" "\${TARGET_IP}" || true
echo "nmap finished"
EOS
)

az vm run-command invoke \
  --resource-group "${rg}" \
  --name "${vm_a}" \
  --command-id RunShellScript \
  --scripts "${remote_script}" \
  -o none

echo "[OK] Port scan simulation finished. Check NTANetAnalytics, then Sentinel rule 'Port scan (lab)'."

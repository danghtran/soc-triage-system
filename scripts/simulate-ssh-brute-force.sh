#!/usr/bin/env bash
# Simulate SSH brute-force from traffic-test VM A to VM B (lab only).
set -euo pipefail

ATTEMPTS="${1:-20}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
TF_DIR="${TF_DIR:-${REPO_ROOT}/terraform}"

command -v az >/dev/null || { echo "[FAIL] Install Azure CLI"; exit 1; }
command -v terraform >/dev/null || { echo "[FAIL] Install Terraform"; exit 1; }
command -v jq >/dev/null || { echo "[FAIL] Install jq"; exit 1; }
az account show >/dev/null || { echo "[FAIL] Run: az login"; exit 1; }

TF_JSON="$(terraform -chdir="${TF_DIR}" output -json)"

lab_on="$(echo "${TF_JSON}" | jq -r '.ssh_brute_force_lab_enabled.value // false')"
if [[ "${lab_on}" != "true" ]]; then
  echo "[FAIL] SSH lab not enabled. Set enable_ssh_brute_force_lab = true, apply, then re-run."
  exit 1
fi

rg="$(echo "${TF_JSON}" | jq -r '.resource_group_name.value')"
vm_a="$(echo "${TF_JSON}" | jq -r '.traffic_test_vm_a_name.value')"
target_ip="$(echo "${TF_JSON}" | jq -r '.traffic_test_vm_b_private_ip.value')"
lab_user="$(echo "${TF_JSON}" | jq -r '.ssh_brute_force_lab_username.value // "labtarget"')"

echo "[INFO] Attacker ${vm_a} -> ${target_ip} (user ${lab_user}), attempts=${ATTEMPTS}"

remote_script=$(cat <<EOS
set -e
TARGET_IP='${target_ip}'
LAB_USER='${lab_user}'
ATTEMPTS=${ATTEMPTS}
if ! command -v sshpass >/dev/null 2>&1; then
  apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq sshpass
fi
for i in \$(seq 1 \$ATTEMPTS); do
  sshpass -p "wrong-\$i" ssh -o StrictHostKeyChecking=no -o ConnectTimeout=3 -o PreferredAuthentications=password -o PubkeyAuthentication=no "\${LAB_USER}@\${TARGET_IP}" exit 2>/dev/null || true
  sleep 0.4
done
echo "done \$ATTEMPTS attempts"
EOS
)

az vm run-command invoke \
  --resource-group "${rg}" \
  --name "${vm_a}" \
  --command-id RunShellScript \
  --scripts "${remote_script}" \
  -o none

echo "[OK] Simulation finished. Check Syslog table, then Sentinel for 'SSH brute force (lab)'."

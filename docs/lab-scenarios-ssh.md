# Lab scenario: SSH brute force

Simulate failed SSH password attempts on the traffic-test VMs and detect them with a custom Sentinel scheduled rule on **Syslog** (auth facility).

## Prerequisites

In `terraform.tfvars`:

```hcl
create_traffic_test_vms     = true
traffic_test_vm_ssh_public_key = "<your-ssh-public-key>"
enable_ssh_brute_force_lab  = true
```

Then:

```bash
cd terraform
terraform apply
cd ../function_app
func azure functionapp publish "$(terraform -chdir=../terraform output -raw function_app_name)" --python
```

Optional: enable `create_sentinel_playbook = true` so new incidents trigger AI triage automatically.

## Flow

See [Architecture — Lab flow: SSH brute force](architecture-and-traffic-flow.md#6-lab-flow-ssh-brute-force) for the full sequence (simulate → Syslog → rule → incident → playbook → triage).

```mermaid
flowchart LR
  S[simulate-ssh-brute-force] --> A[VM A]
  A --> B[VM B auth.log]
  B --> AMA[AMA / DCR]
  AMA --> SYS[Syslog]
  SYS --> R[SSH brute force rule]
  R --> I[Incident]
  I --> FN[sentinel-responder]
```

## Architecture

| Role | VM | Behavior |
|------|-----|----------|
| Attacker | `traffic-test-a` | Runs simulation script (`sshpass` + wrong passwords) |
| Target | `traffic-test-b` | Password auth enabled for lab user `labtarget` (default) |
| Telemetry | Both VMs | Azure Monitor Agent → DCR → Log Analytics **Syslog** |
| Detection | Sentinel | Rule **SSH brute force (lab)** — MITRE T1110 / Credential Access |

## Run simulation

**PowerShell (Windows):**

```powershell
.\scripts\simulate-ssh-brute-force.ps1
```

**Bash:**

```bash
chmod +x scripts/simulate-ssh-brute-force.sh
./scripts/simulate-ssh-brute-force.sh 20
```

Lab password (if Terraform generated it):

```bash
terraform -chdir=terraform output -raw ssh_brute_force_lab_password
```

## Verify

1. **Syslog** (Log Analytics → Logs), after ~5–15 minutes:

   ```kusto
   Syslog
   | where TimeGenerated > ago(1h)
   | where SyslogMessage has "Failed password"
   | take 20
   ```

2. **Sentinel** → Analytics → **SSH brute force (lab)** → should show results when threshold met (default ≥5 failures per source IP per 5m bin).

3. **Incidents** → new incident with tactic **Credential Access**.

4. If playbook is enabled, check Function **sentinel-responder** logs for triage JSON.

## Tuning

| Variable | Default | Purpose |
|----------|---------|---------|
| `ssh_brute_force_failed_attempt_threshold` | 5 | KQL `FailedAttemptThreshold` |
| `ssh_brute_force_query_frequency` | PT5M | Rule schedule |
| `ssh_brute_force_query_period` | PT1H | Query lookback |

Detection KQL lives in [`detections/identity/ssh-brute-force.kql`](../detections/identity/ssh-brute-force.kql).

## Safety

- Lab VNet only; do not enable password SSH on production systems.
- Do not run simulation scripts against hosts outside this Terraform stack.

## Related lab

- [Port scan](lab-scenarios-port-scan.md) — network reconnaissance on **NTANetAnalytics** (can be enabled alongside this lab).

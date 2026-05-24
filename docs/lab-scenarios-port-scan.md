# Lab scenario: Port scan

Simulate a TCP port scan from traffic-test **VM A** to **VM B** and detect it with a Sentinel scheduled rule on **NTANetAnalytics** (VNet flow logs + Traffic Analytics).

## Prerequisites

In `terraform.tfvars`:

```hcl
create_traffic_test_vms    = true
traffic_test_vm_ssh_public_key = "<your-ssh-public-key>"
enable_port_scan_lab       = true
```

Ensure VNet flow logs and Traffic Analytics are enabled (default in this repo).

```bash
cd terraform && terraform apply
```

## Flow

See [Architecture — Lab flow: Port scan](architecture-and-traffic-flow.md#7-lab-flow-port-scan) for the full sequence (simulate → flow logs → NTANetAnalytics → rule → incident → playbook → triage).

```mermaid
flowchart LR
  S[simulate-port-scan] --> A[VM A nmap]
  A --> B[VM B TCP]
  B --> FL[VNet flow logs]
  FL --> TA[Traffic Analytics]
  TA --> N[NTANetAnalytics]
  N --> R[Port scan rule]
  R --> I[Incident]
  I --> FN[sentinel-responder]
```

## Architecture

| Role | VM | Behavior |
|------|-----|----------|
| Scanner | `traffic-test-a` | `nmap` (installed via cloud-init when lab enabled) |
| Target | `traffic-test-b` | Receives scan traffic; flow logs captured |
| Telemetry | Network Watcher | VNet flow logs → Traffic Analytics → **NTANetAnalytics** (`SubType == "FlowLog"`) |
| Detection | Sentinel | Rule **Port scan (lab)** — MITRE **T1046** / Reconnaissance |

## Run simulation

**PowerShell:**

```powershell
.\scripts\simulate-port-scan.ps1
```

**Bash:**

```bash
chmod +x scripts/simulate-port-scan.sh
./scripts/simulate-port-scan.sh 60
```

## Verify

1. **Timing:** Traffic Analytics often needs **30 minutes to several hours** after scan traffic before `NTANetAnalytics` has `FlowLog` rows.

2. **Flow telemetry** (Log Analytics → Logs):

   ```kusto
   NTANetAnalytics
   | where TimeGenerated > ago(4h) and SubType == "FlowLog"
   | where isnotempty(DestPort)
   | summarize DistinctPorts = dcount(DestPort) by SrcIp, DestIp, bin(TimeGenerated, 5m)
   | where DistinctPorts >= 15
   ```

3. **Sentinel** → Analytics → **Port scan (lab)**.

4. **Incidents** when the rule matches (default schedule **PT15M**).

## Tuning

| Variable | Default | Purpose |
|----------|---------|---------|
| `port_scan_distinct_ports_threshold` | 15 | KQL `DistinctPortThreshold` |
| `port_scan_query_frequency` | PT15M | Rule schedule |
| `port_scan_query_period` | PT1H | Query lookback |

KQL: [`detections/network/port-scan.kql`](../detections/network/port-scan.kql).

## Combine with SSH lab

Both labs can be enabled together; VM A cloud-init installs **nmap** and **sshpass**:

```hcl
enable_ssh_brute_force_lab = true
enable_port_scan_lab       = true
```

## Safety

Run only against VMs in this Terraform stack. Do not scan external hosts from the lab.

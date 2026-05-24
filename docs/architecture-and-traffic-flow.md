# Architecture and traffic flow

This document is scoped to **architecture** (how major pieces connect) and **traffic flow**: packets on the network → telemetry in Log Analytics → **Sentinel incidents** → **automation actions** (playbook, Function, model). Deployment steps live in the [README](../README.md).

**Layers (bottom to top):** VNet / NSG → VNet flow logs (blob) → Traffic Analytics → Log Analytics (**`NTANetAnalytics`** for VNet TA) → Sentinel scheduled rule → **incident** → automation rule → Logic App → Azure Function → Azure OpenAI (optional webhook).

**Attack labs** (optional Terraform flags) add scripted simulations on traffic-test VMs and dedicated detection rules. Step-by-step runbooks: [SSH brute force](lab-scenarios-ssh.md), [Port scan](lab-scenarios-port-scan.md).

---

## 1. Architecture

Logical components and dependencies (not every Azure resource).

```mermaid
flowchart TB
  subgraph net["Network"]
    VM1["VMs / NICs"]
    VNet["Virtual network"]
    NSG["NSG"]
    VM1 --> VNet
    VNet --> NSG
  end

  subgraph observe["Observation"]
    NW["Network Watcher"]
    FL["VNet flow logs"]
    ST["Flow log storage"]
    VNet --> FL
    NW --> FL
    FL --> ST
  end

  subgraph ta["Analytics"]
    TA["Traffic Analytics"]
    ST --> TA
  end

  subgraph law["Workspace"]
    LAW["Log Analytics"]
    TA --> LAW
    AMA["AMA syslog\nSSH lab"]
    VM1 -.->|auth logs| AMA
    AMA --> LAW
    SENT["Microsoft Sentinel"]
    LAW --> SENT
    AR["Scheduled rules\nnetwork + SSH + port scan"]
    SENT --> AR
  end

  subgraph actions["Incident actions"]
    AUTO["Automation rule\nincident created"]
    LA["Logic App playbook"]
    FN["Function\nsentinel-responder"]
    OAI["Azure OpenAI"]
    WH["Optional webhook"]
    AR -->|"new incident"| AUTO
    AUTO --> LA
    LA --> FN
    FN --> OAI
    FN -.->|optional| WH
  end
```

---

## 2. Traffic flow: network → incident

How IP traffic becomes a **Sentinel incident** (batched; not real-time per packet).

```mermaid
sequenceDiagram
  participant N as NIC / workload
  participant V as VNet flow logs
  participant B as Blob storage
  participant T as Traffic Analytics
  participant L as Log Analytics
  participant R as Scheduled rule
  participant I as Incident

  N->>V: Flow tuples
  V->>B: Raw flow logs
  B->>T: TA processing interval
  T->>L: NTANetAnalytics rows
  L->>R: Rule runs on schedule
  R->>I: Incident when KQL matches
```

| Phase | Flow |
|--------|------|
| **Packets** | Traffic on monitored subnets; NSG allow/deny applies. |
| **Capture** | VNet flow logs write to the linked storage account. |
| **Analytics** | Traffic Analytics enriches and writes to the workspace (**`SubType == "FlowLog"`** on **`NTANetAnalytics`** for flow tuples; portal can lead KQL). |
| **Incident** | The scheduled rule runs KQL; when results exceed policy, Sentinel creates or updates an **incident**. |

**Timing:** Flow → blob → TA → Log Analytics is **asynchronous** (often **tens of minutes** or more after traffic appears).

---

## 3. Traffic flow: incident → actions

What runs **after** a **new** incident exists (automation is tied to **incident created**, not every edit).

```mermaid
sequenceDiagram
  participant I as Incident
  participant A as Automation rule
  participant P as Logic App
  participant F as Function
  participant O as Azure OpenAI

  I->>A: Created matches rule
  A->>P: Run playbook
  P->>F: HTTP POST incident JSON + function key
  F->>O: Chat completion MI
  O-->>F: Model output
  F-->>P: 200 JSON recommendation
```

| Phase | Flow |
|--------|------|
| **Automation** | Sentinel automation rule (**Incidents** / **Created**) starts the Logic App. Terraform assigns **Microsoft Sentinel Automation Contributor** on the playbook resource group to **Azure Security Insights** so Sentinel may invoke the workflow ([playbook permissions](https://learn.microsoft.com/en-us/azure/sentinel/automation/run-playbooks)). |
| **Playbook** | Logic App **HTTP** posts **`@triggerBody()`** to **`/api/sentinel-responder`**. Confirm **Run history** after a **new** incident; authorize the Sentinel **API connection** in the portal if runs fail early. |
| **Enrichment** | Function calls **Azure OpenAI** with managed identity; response includes **`recommendation`**; optional **`RESPONSE_WEBHOOK_URL`**. |

---

## 4. One-line flow (ASCII)

```
NIC traffic on monitored VNet
    -> VNet flow logs -> blob storage
        -> Traffic Analytics -> Log Analytics (NTANetAnalytics)
            -> Sentinel scheduled rule -> Incident
                -> Automation rule -> Logic App
                    -> HTTP -> Function -> Azure OpenAI -> recommendation JSON
```

---

## 5. Attack lab overview

Traffic-test VMs sit on the sample subnet (`create_traffic_test_vms = true`):

| VM | Default name | Lab roles |
|----|----------------|-----------|
| **A** | `{prefix}-traffic-a` | Attacker / scanner (`sshpass`, `nmap` when labs enabled) |
| **B** | `{prefix}-traffic-b` | Target (SSH password user when SSH lab enabled) |

Both VMs run a **ping loop** for baseline east–west ICMP (flow logs). Labs add **targeted attacks** and **Sentinel scheduled rules**.

| Lab | Terraform flag | Telemetry table | Detection rule | MITRE |
|-----|----------------|-----------------|------------------|-------|
| SSH brute force | `enable_ssh_brute_force_lab` | **Syslog** (AMA auth) | SSH brute force (lab) | T1110 — Credential Access |
| Port scan | `enable_port_scan_lab` | **NTANetAnalytics** (FlowLog) | Port scan (lab) | T1046 — Reconnaissance |

Shared **post-incident** path (when `create_sentinel_playbook = true`): new incident → automation rule → Logic App → **`sentinel-responder`** → Azure OpenAI (`scenario`: `ssh_brute_force` or `port_scan`).

---

## 6. Lab flow: SSH brute force

End-to-end path from simulation to enrichment. Typical syslog latency: **~5–15 minutes**; rule schedule default **PT5M**.

```mermaid
sequenceDiagram
  participant Op as Operator
  participant A as VM A attacker
  participant B as VM B target
  participant AMA as AMA + DCR
  participant L as Log Analytics Syslog
  participant R as Rule SSH brute force
  participant I as Incident
  participant P as Playbook
  participant F as sentinel-responder

  Op->>A: simulate-ssh-brute-force.*
  loop Wrong passwords
    A->>B: SSH password attempts
    B->>B: auth.log Failed password
  end
  B->>AMA: auth / authpriv syslog
  AMA->>L: Syslog rows
  L->>R: Scheduled KQL
  R->>I: Incident Credential Access
  I->>P: Automation incident created
  P->>F: POST incident JSON
  F->>F: OpenAI triage scenario ssh_brute_force
```

| Step | Action |
|------|--------|
| 1 | `terraform apply` with `enable_ssh_brute_force_lab = true` (AMA, DCR, rule, VM B password user). |
| 2 | `.\scripts\simulate-ssh-brute-force.ps1` (or `.sh`) — run-command on VM A. |
| 3 | Confirm **Syslog** contains `Failed password`. |
| 4 | Confirm rule **SSH brute force (lab)** and a new **incident**. |
| 5 | If playbook enabled, verify Function response includes `scenario: ssh_brute_force`. |

KQL: [`detections/identity/ssh-brute-force.kql`](../detections/identity/ssh-brute-force.kql).

---

## 7. Lab flow: Port scan

Network reconnaissance via **VNet flow logs** and Traffic Analytics. **TA → `NTANetAnalytics` often takes 30+ minutes to several hours** after scan traffic; rule schedule default **PT15M**.

```mermaid
sequenceDiagram
  participant Op as Operator
  participant A as VM A scanner
  participant B as VM B target
  participant V as VNet flow logs
  participant T as Traffic Analytics
  participant N as NTANetAnalytics
  participant R as Rule Port scan
  participant I as Incident
  participant P as Playbook
  participant F as sentinel-responder

  Op->>A: simulate-port-scan.*
  A->>B: nmap TCP many ports
  B->>V: Flow tuples
  V->>T: TA interval
  T->>N: SubType FlowLog
  N->>R: Scheduled KQL distinct DestPort
  R->>I: Incident Reconnaissance
  I->>P: Automation incident created
  P->>F: POST incident JSON
  F->>F: OpenAI triage scenario port_scan
```

| Step | Action |
|------|--------|
| 1 | `terraform apply` with `enable_port_scan_lab = true` (rule + `nmap` on VM A cloud-init). |
| 2 | `.\scripts\simulate-port-scan.ps1` (or `.sh`) — `nmap` from VM A to B private IP. |
| 3 | Wait for **NTANetAnalytics** `FlowLog` rows (see timing note above). |
| 4 | Confirm rule **Port scan (lab)** and incident when distinct ports ≥ threshold (default 15). |
| 5 | If playbook enabled, verify `scenario: port_scan` in Function output. |

KQL: [`detections/network/port-scan.kql`](../detections/network/port-scan.kql).

---

## 8. Combined lab flow (ASCII)

When both labs and the playbook are enabled:

```
terraform apply (traffic-test VMs + SSH lab + port-scan lab + playbook)

  [SSH path — faster feedback]
  simulate-ssh-brute-force.*  →  VM A → VM B (failed SSH)
      → auth syslog  →  Syslog  →  SSH brute force rule  →  incident
          →  playbook  →  sentinel-responder (ssh_brute_force)

  [Port scan path — slower TA pipeline]
  simulate-port-scan.*  →  VM A → VM B (nmap)
      →  VNet flow logs  →  Traffic Analytics  →  NTANetAnalytics
          →  Port scan rule  →  incident
              →  playbook  →  sentinel-responder (port_scan)

  [Baseline network noise — optional]
  generate-flow-traffic.*  →  ICMP between VMs  →  high-risk network rule (if tuned in tfvars)
```

Manual incident testing (no attack script): **`/api/incident-demo`** when `enable_incident_demo = true` — creates an incident via ARM API; same playbook path if automation applies to all new incidents.

---

## 9. Lab flow comparison

| | SSH brute force | Port scan |
|--|-----------------|-----------|
| **Simulate** | `simulate-ssh-brute-force.ps1` / `.sh` | `simulate-port-scan.ps1` / `.sh` |
| **Source → target** | VM A → VM B (SSH) | VM A → VM B (TCP) |
| **Log Analytics table** | `Syslog` | `NTANetAnalytics` |
| **Typical ingest delay** | Minutes | Often 30+ min (Traffic Analytics) |
| **Rule frequency** | PT5M (default) | PT15M (default) |
| **Enrichment scenario** | `ssh_brute_force` | `port_scan` |

---

## 10. References

- [Traffic Analytics queries (VNet vs NSG tables)](https://learn.microsoft.com/en-us/azure/network-watcher/traffic-analytics-queries)
- [Run Sentinel playbooks / RBAC](https://learn.microsoft.com/en-us/azure/sentinel/automation/run-playbooks)
- Lab runbooks: [SSH brute force](lab-scenarios-ssh.md), [Port scan](lab-scenarios-port-scan.md)
- Scripts: [`validate-e2e.ps1`](../scripts/validate-e2e.ps1), [`generate-flow-traffic.ps1`](../scripts/generate-flow-traffic.ps1), [`simulate-ssh-brute-force.ps1`](../scripts/simulate-ssh-brute-force.ps1), [`simulate-port-scan.ps1`](../scripts/simulate-port-scan.ps1)

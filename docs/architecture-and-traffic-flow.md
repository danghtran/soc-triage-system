# Architecture and traffic flow

This document is scoped to **architecture** (how major pieces connect) and **traffic flow**: packets on the network → telemetry in Log Analytics → **Sentinel incidents** → **automation actions** (playbook, Function, model). Deployment steps live in the [README](../README.md).

**Layers (bottom to top):** VNet / NSG → VNet flow logs (blob) → Traffic Analytics → Log Analytics (**`NTANetAnalytics`** for VNet TA) → Sentinel scheduled rule → **incident** → automation rule → Logic App → Azure Function → Azure OpenAI (optional webhook).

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
    SENT["Microsoft Sentinel"]
    LAW --> SENT
    AR["Scheduled rule\nKQL on NTANetAnalytics"]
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

## 5. References

- [Traffic Analytics queries (VNet vs NSG tables)](https://learn.microsoft.com/en-us/azure/network-watcher/traffic-analytics-queries)
- [Run Sentinel playbooks / RBAC](https://learn.microsoft.com/en-us/azure/sentinel/automation/run-playbooks)
- Scripts: [`validate-e2e.ps1`](../scripts/validate-e2e.ps1), [`generate-flow-traffic.ps1`](../scripts/generate-flow-traffic.ps1)

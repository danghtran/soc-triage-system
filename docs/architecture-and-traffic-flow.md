# Architecture and traffic flow

This document summarizes **how components fit together**, **how network traffic becomes Sentinel signal and AI output**, and **what happens at each stage**. For deploy steps, see the [README](../README.md).

---

## 1. Components at a glance

| Layer | Azure resources (typical names) | Role |
|--------|----------------------------------|------|
| Network | VNet(s), subnet(s), NSG | Workloads send/receive IP traffic; NSG may filter. |
| Observation | Network Watcher, **VNet flow logs**, storage account for flow blobs | Records flow tuples for monitored VNets. |
| Analytics | **Traffic Analytics** → Log Analytics workspace | For **VNet** flow logs, enriches/aggregates into **`NTANetAnalytics`** (and e.g. **`NTAIpDetails`**). **`AzureNetworkAnalytics_CL`** is the NSG-oriented table in Microsoft’s [Traffic Analytics queries](https://learn.microsoft.com/en-us/azure/network-watcher/traffic-analytics-queries) doc—do not assume it exists for VNet-only setups. |
| SIEM | **Microsoft Sentinel** (on the workspace), scheduled analytics rule | Runs KQL on telemetry; creates **incidents**. |
| Automation | **Logic App playbook** (optional, Terraform), API connection to Sentinel | On incident creation, POSTs payload to the responder. |
| Enrichment | **Linux Function App** (`sentinel-responder`), **Azure OpenAI** | Function receives incident JSON, calls OpenAI with managed identity, returns structured **recommendation** JSON (and optional webhook). |

Optional **traffic-test VMs** exist only to generate **east–west ICMP** on the sample VNet so flow logs have something to record while you wait for real workloads.

---

## 2. High-level architecture (visual)

```mermaid
flowchart TB
  subgraph net["Customer network"]
    VM1["VMs / NICs\n(traffic-test or production)"]
    VNet["Virtual network"]
    NSG["NSG rules"]
    VM1 --> VNet
    VNet --> NSG
  end

  subgraph observe["Flow capture"]
    NW["Network Watcher"]
    FL["VNet flow logs"]
    ST["Flow log storage\n(blob)"]
    VNet --> FL
    NW --> FL
    FL --> ST
  end

  subgraph ta["Traffic Analytics"]
    TA["Traffic Analytics\nprocessor"]
    ST --> TA
  end

  subgraph law["Log Analytics + Sentinel"]
    LAW["Log Analytics\nworkspace"]
    TA --> LAW
    SENT["Microsoft Sentinel"]
    LAW --> SENT
    AR["Scheduled analytics rule\n(KQL on TA tables)"]
    SENT --> AR
  end

  subgraph respond["Response path"]
    LA["Logic App playbook\n(incident trigger)"]
    FN["Azure Function\nsentinel-responder"]
    OAI["Azure OpenAI"]
    AR -->|"creates incident"| LA
    LA -->|"HTTP POST\n+ function key"| FN
    FN -->|"managed identity"| OAI
    FN -->|"JSON recommendation"| LA
  end

  subgraph optional["Optional"]
    WH["response_webhook_url\n(SOAR / ticketing)"]
    FN --> WH
  end
```

---

## 3. How **network traffic** flows (step by step)

Numbers match the diagram’s logical order.

```mermaid
sequenceDiagram
  participant W as Workload NIC
  participant V as VNet / NSG
  participant F as VNet flow logs
  participant S as Flow log storage
  participant T as Traffic Analytics
  participant L as Log Analytics
  participant Q as KQL / Sentinel rule

  W->>V: IP packets (allow/deny per NSG)
  V->>F: Flow tuples observed on VNet
  F->>S: Raw flow logs (blobs)
  S->>T: TA ingestion / processing (batch interval)
  T->>L: Enriched rows (VNet: NTANetAnalytics FlowLog rows)
  L->>Q: Sentinel scheduled rule runs on schedule
  Note over Q: Rule must reference real TA schema<br/>once table exists
```

| Step | What happens | What you see / configure |
|------|----------------|---------------------------|
| **A** | Packets traverse subnets/NICs (e.g. VM A ↔ VM B ping, or production traffic). | NSG allows/denies; no Sentinel yet. |
| **B** | **VNet flow logs** (Network Watcher) capture metadata (5-tuple, bytes, decision, etc.) for the **target VNet(s)** Terraform enabled. | Flow log resource in Network Watcher; linked storage account. |
| **C** | **Traffic Analytics** reads flow data on its **interval** (e.g. 10 or 60 minutes), enriches, and **writes to Log Analytics**. | For VNet TA, **`NTANetAnalytics`** appears first (often **`StatusMessage`**-style rows); **`SubType == "FlowLog"`** rows follow the processing cadence—portal can show traffic before your KQL returns flow tuples if you query the wrong table or subtype. |
| **D** | **Sentinel** runs your **scheduled analytics rule** KQL against the workspace (for this repo: **`NTANetAnalytics`**, not **`AzureNetworkAnalytics_CL`** unless you use NSG flow logs). | Incidents appear when the query returns rows above your thresholds. |
| **E** | (Optional) **Logic App** triggers on **incident created** and **HTTP POSTs** the incident body to the **Function**. | Playbook run history; API connection must be **Authorized**. |
| **F** | **Function** uses **managed identity** to call **Azure OpenAI**, builds JSON with **`recommendation`**, returns HTTP 200. | Function **Monitor** / App Insights; optional **webhook** POST. |

**Important:** Steps **B→C** are **asynchronous and batched**. Generating traffic once does not create the TA table immediately; wait at least one TA interval plus typical platform delay (often **30+ minutes to hours** on first appearance).

---

## 4. How **incident response / AI** flows (step by step)

```mermaid
sequenceDiagram
  participant S as Sentinel incident
  participant L as Logic App playbook
  participant F as Function sentinel-responder
  participant O as Azure OpenAI
  participant U as Analyst / SOAR

  S->>L: Incident created (trigger)
  L->>F: POST /api/sentinel-responder + x-functions-key
  F->>O: Chat completion (managed identity)
  O-->>F: Model JSON / text
  F-->>L: HTTP 200 + recommendation JSON
  L-->>U: Run output / downstream actions
```

| Step | What happens |
|------|----------------|
| **1** | Sentinel creates an **incident** from the analytics rule (or manual/other rules). |
| **2** | Logic App **Sentinel incident** trigger fires; **HTTP** action sends **`@triggerBody()`** to the Function URL. |
| **3** | Function validates JSON, calls **OpenAI** with workspace/incident context from env and payload. |
| **4** | Function returns **`recommendation`** (and mode); optionally POSTs to **`RESPONSE_WEBHOOK_URL`**. |

---

## 5. Simplified one-line flow (ASCII)

For environments that do not render Mermaid:

```
[ NIC traffic on monitored VNet ]
           |
           v
[ VNet flow logs -> storage ]
           |
           v
[ Traffic Analytics -> Log Analytics: NTANetAnalytics (VNet) ]
           |
           v
[ Sentinel scheduled rule -> SecurityIncident ]
           |
           v
[ Logic App playbook -> HTTP POST ]
           |
           v
[ Function -> Azure OpenAI -> JSON triage (+ optional webhook) ]
```

---

## 6. Related links

- [Traffic Analytics schema](https://learn.microsoft.com/en-us/azure/network-watcher/traffic-analytics-schema) (keep KQL aligned when Azure updates fields).
- [Migrate from NSG to VNet flow logs](https://learn.microsoft.com/en-us/azure/network-watcher/nsg-flow-logs-migrate) (this repo targets **VNet** flow logs).
- Helper scripts: [`scripts/validate-e2e.ps1`](../scripts/validate-e2e.ps1), [`scripts/generate-flow-traffic.ps1`](../scripts/generate-flow-traffic.ps1).

---

## 7. Document maintenance

When you change Terraform defaults (TA interval, rule query, playbook shape), update the **tables** and **Mermaid labels** here so this file stays aligned with the repo.

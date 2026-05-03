# soc-triage-system

SOC prioritization system for network traffic on Microsoft Azure and Microsoft Sentinel, powered by Azure OpenAI.

## Purpose

This project deploys an **Azure-native SOC triage pipeline** that turns **virtual network flow logs** (via Traffic Analytics) into **Microsoft Sentinel incidents**, then uses an **Azure Function + Azure OpenAI** to generate a **structured triage recommendation** (and optionally forward it to a webhook for SOAR/ticketing).

The goal is to reduce time-to-triage for noisy or high-volume network signals by providing consistent, JSON-formatted guidance (severity, rationale, recommended containment actions, and evidence) that analysts and downstream automation can consume. The stack supports wiring Sentinel-to-Function execution either manually (portal automation rule/playbook) or via an optional Terraform-managed playbook.

## What this deploys

This repository contains a Terraform starter for an Azure-native SOC triage pipeline:

- Log Analytics workspace with Microsoft Sentinel enabled.
- **Virtual network flow logs** (Network Watcher) with Traffic Analytics ingestion into Log Analytics. **New NSG flow logs cannot be created in Azure after June 30, 2025**; this stack uses VNet targets instead. See [Migrate from NSG to VNet flow logs](https://learn.microsoft.com/en-us/azure/network-watcher/nsg-flow-logs-migrate).
- By default, a **regional Network Watcher** in the SOC resource group (`<prefix>-nw`) so subscriptions with no `NetworkWatcherRG` still work. Set `create_network_watcher = false` to use an existing watcher instead.
- By default, a **minimal sample VNet, subnet, and NSG** in the same resource group so you can apply Terraform without pre-provisioned VNets (optional extra VNet resource IDs are supported).
- A scheduled Sentinel analytics rule for high-risk network traffic.
- Azure OpenAI account and model deployment for alert enrichment.
- Linux Azure Function App with managed identity for AI-assisted recommendations and optional downstream response webhook posting.

## Architecture

1. **Virtual network flow logs** target one or more VNets (the sample VNet created by Terraform and/or VNets you list) through Network Watcher.
2. Traffic Analytics writes enriched network telemetry to the Log Analytics workspace.
3. Microsoft Sentinel runs the scheduled analytics rule against `AzureNetworkAnalytics_CL` and creates incidents. After moving to VNet flow logs, confirm your KQL still matches the [current Traffic Analytics schema](https://learn.microsoft.com/en-us/azure/network-watcher/traffic-analytics-schema).
4. Sentinel automation can call the `sentinel-responder` Function endpoint with incident or alert context.
5. The Function uses managed identity to call Azure OpenAI and returns a JSON triage recommendation. If `response_webhook_url` is set, it also posts the result to a downstream SOAR, ticketing, or notification endpoint.

The responder defaults to `recommend` mode. Set `auto_response_mode = "auto"` only after you implement and review concrete containment actions in the Function code.

## Repository layout

- `terraform/`: Terraform that provisions Sentinel, Traffic Analytics ingestion, Azure OpenAI, and the Function App + RBAC (HashiCorp **azurerm ~> 4.17**).
  - `terraform/main.tf`, `terraform/variables.tf`, `terraform/outputs.tf`, `terraform/versions.tf`
  - `terraform/terraform.tfvars.example`: Example variables (regions, optional Network Watcher, extra VNet IDs, model deployment, mode).
- `function_app/`: Azure Functions Python app.
  - `function_app/sentinel_responder/__init__.py`: HTTP-triggered function that accepts Sentinel incident/alert JSON, calls Azure OpenAI chat completions, and returns JSON (and optionally POSTs to `RESPONSE_WEBHOOK_URL`).

## Prerequisites

- Terraform 1.6 or later.
- Azure CLI authentication with permissions to create the resources in this subscription (subscription context is used by **azurerm 4.x**; set `ARM_SUBSCRIPTION_ID` or `az account set` as needed).
- Microsoft Sentinel and Azure OpenAI availability in the selected regions.
- **Network Watcher:** With `create_network_watcher = true` (the default), Terraform creates one in the SOC resource group for `location`. Set `create_network_watcher = false` and set `network_watcher_name` / `network_watcher_resource_group_name` if you already use Azure’s usual `NetworkWatcher_<region>` in `NetworkWatcherRG` (only one watcher per region per subscription).
- **VNets for flow logs:** With `create_minimal_sample_network = true` (the default), Terraform creates a small VNet, subnet, and NSG and enables **VNet flow logs** on that VNet. Set it to `false` and populate `virtual_network_ids` if you only want existing VNets.

## Steps to run

### 1) Provision Azure resources (Terraform)

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
# edit terraform.tfvars (region, optional Network Watcher, extra VNet IDs, model, tags)
terraform init
terraform plan
terraform apply
```

Terraform excludes real `*.tfvars` files from git because they may contain sensitive values.

If you're using PowerShell on Windows, the same flow works:

```powershell
Set-Location terraform
Copy-Item terraform.tfvars.example terraform.tfvars
# edit terraform.tfvars
terraform init
terraform plan
terraform apply
```

### 2) Deploy the Azure Function code

After Terraform finishes, deploy the Function App code from `function_app/` using your preferred Azure Functions deployment workflow.

One option is Azure Functions Core Tools (`func`) publish:

```bash
cd function_app
func azure functionapp publish "$(terraform -chdir=terraform output -raw function_app_name)" --python
```

On Windows PowerShell (from the repo root), this avoids quoting issues:

```powershell
$fn = terraform -chdir=terraform output -raw function_app_name
Set-Location function_app
func azure functionapp publish $fn --python
```

Then wire Microsoft Sentinel to call the responder Function when an **incident is created**.

- **Function endpoint**:
  - `https://<function_app_default_hostname>/api/sentinel-responder`
- **Authentication (required by default)**: the function uses `authLevel = "function"`, so include a Function key:
  - **Option A (query string)**: `...?code=<FUNCTION_KEY>`
  - **Option B (header)**: `x-functions-key: <FUNCTION_KEY>`

**Portal setup (recommended quickest path)**

- **1) Get the Function key**
  - Azure portal → Function App → Functions → `sentinel_responder` → Function Keys → copy `default`
- **2) Create a playbook (Logic App)**
  - Microsoft Sentinel → Automation → Playbooks → Create
  - Trigger: **Microsoft Sentinel incident** → “When incident is created”
  - Add action: **HTTP**
    - Method: `POST`
    - URI: `https://<function_app_default_hostname>/api/sentinel-responder?code=<FUNCTION_KEY>` (or set header auth)
    - Header: `Content-Type: application/json`
    - Body: `@triggerBody()` (the incident payload)
- **3) Attach the playbook to an automation rule**
  - Microsoft Sentinel → Automation → Automation rules → Create
  - Trigger: “When incident is created”
  - Action: “Run playbook” → select the playbook you created

If you prefer to keep the Function private, place it behind API Management / private networking and update the playbook HTTP target accordingly.

#### Optional: provision the Sentinel playbook with Terraform

Terraform can also provision a **Logic App playbook** that triggers on **incident creation** and POSTs the incident payload to the responder Function.

- **How to use**
  - Set `create_sentinel_playbook = true`
  - Set `sentinel_playbook_function_key` to a Function key value (Azure portal → Function App → Functions → `sentinel_responder` → Function Keys)
  - Apply Terraform, then use the outputs

Example `terraform.tfvars`:

```hcl
create_sentinel_playbook       = true
sentinel_playbook_function_key = "<function-key>"
```

After `terraform apply`, the playbook resource ID is output as `sentinel_playbook_id`.

Note: the Microsoft Sentinel API connection may require you to open the Logic App in the Azure portal once and click **Authorize** on the connection, depending on your tenant policies.

### 3) Validate end-to-end behavior

- Confirm **Traffic Analytics** is ingesting data into Log Analytics (`AzureNetworkAnalytics_CL`). The default sample subnet has no workloads attached, so telemetry may stay low until you attach NICs or peer traffic; for realistic volume, add production VNets to `virtual_network_ids` or deploy test VMs on that subnet.
- Confirm the **scheduled analytics rule** is creating incidents.
- Trigger your **automation rule/playbook** to POST the incident payload to the Function endpoint and confirm the Function returns JSON with a `recommendation`.

## Configuration notes

- `create_network_watcher` (default `true`) creates `azurerm_network_watcher` named `<project>-<environment>-nw` in the SOC resource group. Outputs: `network_watcher_id`, `network_watcher_name`, `network_watcher_resource_group_name`. Azure allows **only one Network Watcher per region per subscription**; if one already exists (for example from the portal), set `create_network_watcher = false` and point `network_watcher_*` at that resource.
- `create_minimal_sample_network` (default `true`) provisions a minimal VNet (`10.248.0.0/16`), subnet (`10.248.1.0/24`), and NSG for runnable defaults. Outputs: `sample_virtual_network_id`, `sample_subnet_id`, `sample_network_security_group_id`.
- `enable_flow_logs` (default `true`) toggles Network Watcher **virtual network** flow logs plus Traffic Analytics to the workspace.
- `virtual_network_ids` lists **additional** virtual network resource IDs for flow logs; combined with the sample VNet when `create_minimal_sample_network` is true. Use `create_minimal_sample_network = false` if you want **only** your own VNets.
- `high_risk_network_query` defaults to a **bootstrap** query on the `Usage` table so Terraform can create the rule before `AzureNetworkAnalytics_CL` exists (Sentinel validates KQL at create time). After Traffic Analytics ingests network telemetry, set `high_risk_network_query` in tfvars to your real Traffic Analytics KQL (see the variable description in `variables.tf` for an example).
- `openai_location` should be an Azure OpenAI region where your subscription has model quota.
- `response_webhook_url` is optional and sensitive; keep it in local or CI-provided tfvars.
- `auto_response_mode` should remain `recommend` until automatic response actions are implemented and approved.

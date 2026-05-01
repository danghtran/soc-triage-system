# soc-triage-system

SOC prioritization system for network traffic on Microsoft Azure and Microsoft Sentinel, powered by Azure OpenAI.

## Purpose

This project deploys an **Azure-native SOC triage pipeline** that turns **NSG flow logs** into **Microsoft Sentinel incidents**, then uses an **Azure Function + Azure OpenAI** to generate a **structured triage recommendation** (and optionally forward it to a webhook for SOAR/ticketing).

The goal is to reduce time-to-triage for noisy or high-volume network signals by providing consistent, JSON-formatted guidance (severity, rationale, recommended containment actions, and evidence) that analysts and downstream automation can consume.

## What this deploys

This repository contains a Terraform starter for an Azure-native SOC triage pipeline:

- Log Analytics workspace with Microsoft Sentinel enabled.
- Network Watcher NSG flow logs with Traffic Analytics ingestion into Log Analytics.
- A scheduled Sentinel analytics rule for high-risk network traffic.
- Azure OpenAI account and model deployment for alert enrichment.
- Linux Azure Function App with managed identity for AI-assisted recommendations and optional downstream response webhook posting.

## Architecture

1. Existing Azure Network Security Groups emit flow logs through Network Watcher.
2. Traffic Analytics writes enriched network telemetry to the Log Analytics workspace.
3. Microsoft Sentinel runs the scheduled analytics rule against `AzureNetworkAnalytics_CL` and creates incidents.
4. Sentinel automation can call the `sentinel-responder` Function endpoint with incident or alert context.
5. The Function uses managed identity to call Azure OpenAI and returns a JSON triage recommendation. If `response_webhook_url` is set, it also posts the result to a downstream SOAR, ticketing, or notification endpoint.

The responder defaults to `recommend` mode. Set `auto_response_mode = "auto"` only after you implement and review concrete containment actions in the Function code.

## Repository layout

- `terraform/`: Terraform that provisions Sentinel, Traffic Analytics ingestion, Azure OpenAI, and the Function App + RBAC.
  - `terraform/main.tf`, `terraform/variables.tf`, `terraform/outputs.tf`, `terraform/versions.tf`
  - `terraform/terraform.tfvars.example`: Example variables (NSG IDs, region, model deployment, mode).
- `function_app/`: Azure Functions Python app.
  - `function_app/sentinel_responder/__init__.py`: HTTP-triggered function that accepts Sentinel incident/alert JSON, calls Azure OpenAI chat completions, and returns JSON (and optionally POSTs to `RESPONSE_WEBHOOK_URL`).

## Prerequisites

- Terraform 1.6 or later.
- Azure CLI authentication with permissions to create the resources in this subscription.
- Microsoft Sentinel and Azure OpenAI availability in the selected regions.
- Existing Network Security Group resource IDs for network telemetry ingestion.
- A regional Network Watcher. Azure commonly creates `NetworkWatcher_<region>` in `NetworkWatcherRG`.

## Steps to run

### 1) Provision Azure resources (Terraform)

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
# edit terraform.tfvars with your NSG IDs, regions, model quota, and tags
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
func azure functionapp publish "$(terraform -chdir=../terraform output -raw function_app_name)"
```

Then create a Microsoft Sentinel automation rule or playbook that posts incident or alert context to:

```text
https://<function_app_default_hostname>/api/sentinel-responder
```

Use a Function key or place the Function behind API Management/private networking according to your environment's security requirements.

### 3) Validate end-to-end behavior

- Confirm **Traffic Analytics** is ingesting data into Log Analytics (`AzureNetworkAnalytics_CL`).
- Confirm the **scheduled analytics rule** is creating incidents.
- Trigger your **automation rule/playbook** to POST the incident payload to the Function endpoint and confirm the Function returns JSON with a `recommendation`.

## Configuration notes

- `network_security_group_ids` controls which NSGs are ingested.
- `high_risk_network_query` lets you tune detection logic for your traffic profile.
- `openai_location` should be an Azure OpenAI region where your subscription has model quota.
- `response_webhook_url` is optional and sensitive; keep it in local or CI-provided tfvars.
- `auto_response_mode` should remain `recommend` until automatic response actions are implemented and approved.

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
- Optional **two Linux traffic-test VMs** on the sample subnet (`create_traffic_test_vms`) that ping each other in a loop to generate east–west traffic for VNet flow logs.
- Optional **SSH brute-force lab** (`enable_ssh_brute_force_lab`): syslog ingestion (AMA), Sentinel rule on failed SSH auth, simulation scripts — see [docs/lab-scenarios-ssh.md](docs/lab-scenarios-ssh.md).
- Optional **port-scan lab** (`enable_port_scan_lab`): Sentinel rule on **NTANetAnalytics**, `nmap` on VM A, simulation scripts — see [docs/lab-scenarios-port-scan.md](docs/lab-scenarios-port-scan.md).

## Architecture

For **diagrams** (Mermaid), **traffic / incident flow**, and **attack lab flows** (SSH brute force, port scan), see [docs/architecture-and-traffic-flow.md](docs/architecture-and-traffic-flow.md).

1. **Virtual network flow logs** target one or more VNets (the sample VNet created by Terraform and/or VNets you list) through Network Watcher.
2. Traffic Analytics writes enriched network telemetry to the Log Analytics workspace.
3. Microsoft Sentinel runs the scheduled analytics rule against **Traffic Analytics tables in Log Analytics** (for **VNet** flow logs, primarily **`NTANetAnalytics`**; **`AzureNetworkAnalytics_CL`** is the NSG-oriented table in [Microsoft’s query samples](https://learn.microsoft.com/en-us/azure/network-watcher/traffic-analytics-queries)). Align KQL with the [Traffic Analytics schema](https://learn.microsoft.com/en-us/azure/network-watcher/traffic-analytics-schema).
4. Sentinel automation can call the `sentinel-responder` Function endpoint with incident or alert context.
5. The Function uses managed identity to call Azure OpenAI and returns a JSON triage recommendation. If `response_webhook_url` is set, it also posts the result to a downstream SOAR, ticketing, or notification endpoint.

The responder defaults to `recommend` mode. Set `auto_response_mode = "auto"` only after you implement and review concrete containment actions in the Function code.

## Repository layout

- `terraform/`: Terraform that provisions Sentinel, Traffic Analytics ingestion, Azure OpenAI, and the Function App + RBAC (HashiCorp **azurerm ~> 4.17**).
  - `terraform/main.tf`, `terraform/variables.tf`, `terraform/outputs.tf`, `terraform/versions.tf`
  - `terraform/terraform.tfvars.example`: Example variables (regions, optional Network Watcher, extra VNet IDs, model deployment, mode).
- `function_app/`: Azure Functions Python app.
  - `function_app/sentinel_responder/__init__.py`: HTTP-triggered function that accepts Sentinel incident/alert JSON, calls Azure OpenAI chat completions, and returns JSON (and optionally POSTs to `RESPONSE_WEBHOOK_URL`).
  - `function_app/incident_demo/__init__.py`: Optional **anonymous** HTTP route `GET|POST /api/incident-demo` with a small HTML sign-in page; after login, creates a real **Microsoft Sentinel** incident via the Azure Resource Manager API using the Function App’s **managed identity** (for labs and playbook testing). Terraform wires credentials and workspace-scoped **Microsoft Sentinel Contributor** when `enable_incident_demo` is true (see `terraform/variables.tf`).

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

#### Optional: HTML incident demo (login page → create Sentinel incident)

When **`enable_incident_demo`** is `true` in `terraform.tfvars`, `terraform apply` wires app settings and grants **Microsoft Sentinel Contributor** on the workspace so the Function identity can create incidents. After deploy, open **`https://<function_app_default_hostname>/api/incident-demo`**, sign in with **`incident_demo_username`** / **`incident_demo_password`**, then use **Trigger Sentinel incident**. That issues a **PUT** to the [Sentinel incidents REST API](https://learn.microsoft.com/en-us/rest/api/securityinsights/incidents/create-or-update) using the Function’s managed identity.

- If you did not set `incident_demo_password` in `terraform.tfvars`, Terraform generated one. Retrieve it with:  
  `terraform output -raw incident_demo_generated_password`
- **Security:** this route uses **`authLevel = anonymous`** plus a simple form login (not Azure AD). Anyone who can reach the URL can attempt logins. Set **`enable_incident_demo = false`** for production-style deployments, or place **API Management** / **Easy Auth** in front of the Function App.

- **Function endpoint**:
  - `https://<function_app_default_hostname>/api/sentinel-responder`
- **Authentication (required by default)**: the function uses `authLevel = "function"`, so include a Function key:
  - **Option A (query string)**: `...?code=<FUNCTION_KEY>`
  - **Option B (header)**: `x-functions-key: <FUNCTION_KEY>`

#### Provision the Sentinel playbook with Terraform

Terraform can also provision a **Logic App playbook** that POSTs the incident payload to the responder Function, plus a **Sentinel automation rule** so **new incidents actually start that playbook** (Logic App **Run history** stays empty until Sentinel invokes the workflow).

- **How to use**
  - Set `create_sentinel_playbook = true`
  - Set `sentinel_playbook_function_key` to a Function key value (Azure portal → Function App → Functions → `sentinel_responder` → Function Keys)
  - Apply Terraform, then use the outputs
  - If you already have automation rules in the workspace, set `sentinel_playbook_automation_rule_order` (1–1000) in `terraform.tfvars` to a free order so apply does not conflict.

Example `terraform.tfvars`:

```hcl
create_sentinel_playbook       = true
sentinel_playbook_function_key = "<function-key>"
```

After `terraform apply`, the playbook resource ID is output as `sentinel_playbook_id`, and the automation rule as `sentinel_playbook_automation_rule_id`.

Notes:

- Terraform assigns **Microsoft Sentinel Automation Contributor** on the SOC **resource group** to the **Azure Security Insights** enterprise application (Sentinel’s service account) so automation rules may run the playbook. The identity running `terraform apply` needs permission to create that role assignment (for example **Owner** or **User Access Administrator** on the subscription or resource group). Terraform also uses the **azuread** provider to resolve that service principal by display name (same as the [Sentinel playbook permissions](https://learn.microsoft.com/en-us/azure/sentinel/automation/run-playbooks) flow in the portal).
- The Microsoft Sentinel API connection may require you to open the Logic App in the Azure portal once and click **Authorize** on the connection, depending on your tenant policies.

### 3) Validate end-to-end behavior

Work through these in order. Timing: **Traffic Analytics** can take **30 minutes to several hours** after traffic exists before **`NTANetAnalytics`** has **`SubType == "FlowLog"`** rows (portal maps can show activity while KQL still looks empty if you query the wrong table or subtype).

You can also run the helper scripts (Terraform outputs + Azure CLI checks): **`scripts/validate-e2e.ps1`** on Windows (PowerShell 5.1+), or **`scripts/validate-e2e.sh`** on Linux/macOS/Git Bash (needs `jq` and `curl`). They use **fast** Log Analytics queries (`take 1`) by default; the slow **`union *`** discovery is opt-in (`-IncludeSlowLogAnalytics` / `--include-slow-log-analytics`).

#### A) Traffic-test VMs (when `create_traffic_test_vms = true`)

1. From the repo (or `terraform/`), read the VM addresses:
   - `terraform output traffic_test_vm_a_public_ip`
   - `terraform output traffic_test_vm_b_public_ip`
   - `terraform output traffic_test_vm_a_private_ip`
   - `terraform output traffic_test_vm_b_private_ip`
2. SSH to **VM A** with the private key that matches `traffic_test_vm_ssh_public_key` in `terraform.tfvars` (user is `traffic_test_vm_admin_username`, default `azureuser`).
3. Confirm the ping loop service is running (cloud-init installs a systemd unit that pings the **other** VM’s private IP):

   ```bash
   systemctl status ping-peer.service
   journalctl -u ping-peer.service -n 30 --no-pager
   ```

   Repeat on **VM B**. You should see successful `ping` to the peer private IP.
4. If the service is not active, wait a few minutes after first boot (cloud-init may still be running), then check `sudo cloud-init status --long` and reboot once if needed.

To **push more east–west traffic without SSH**, run **`scripts/generate-flow-traffic.ps1`** (Windows PowerShell) or **`scripts/generate-flow-traffic.sh`** (Git Bash/Linux). They use Azure CLI `vm run-command` to ping between the two VMs using Terraform outputs (`traffic_test_vm_*_name` / private IPs). You still must wait for **Traffic Analytics** processing before **`NTANetAnalytics`** shows **`FlowLog`** rows for that traffic.

#### B) Flow logs and Traffic Analytics (Log Analytics)

**Important:** For **VNet flow logs**, Traffic Analytics writes to **`NTANetAnalytics`** (and related tables such as **`NTAIpDetails`**), not necessarily to **`AzureNetworkAnalytics_CL`** (Microsoft documents that name under **NSG** flow log samples). If the portal **Traffic Analytics** view shows traffic but **`AzureNetworkAnalytics_CL`** fails to resolve, query **`NTANetAnalytics`** instead—that is **expected** for this stack, not a failed deployment.

1. Open the **Log Analytics workspace** Terraform created (output `log_analytics_workspace_name`) → **Logs**.
2. After Traffic Analytics has run, try:

   ```kusto
   NTANetAnalytics
   | where TimeGenerated > ago(2h) and SubType == "FlowLog"
   | summarize rows=count(), FirstSeen=min(TimeGenerated), LastSeen=max(TimeGenerated)
   ```

   Do **not** use `first` as a column name in `summarize` (it is reserved in KQL). If you get no rows, wait for the next TA interval or generate more traffic; **`NTANetAnalytics`** can still contain only **`StatusMessage`** (or similar) rows until **`FlowLog`** aggregation completes.
3. Optional: quick existence probe (the `union *` pattern can be **very slow** on busy workspaces):

   ```kusto
   NTANetAnalytics
   | where TimeGenerated > ago(2h)
   | take 5
   ```

   Filter with `SubType == "FlowLog"` when you care about actual flow tuples.

#### C) Sentinel scheduled rule and incidents

1. In **Microsoft Sentinel** (same workspace), open **Analytics** and confirm the scheduled rule (for example **High-risk network traffic**) is **On**.
2. In **Logs**, check for recent incidents:

   ```kusto
   SecurityIncident
   | where TimeGenerated > ago(7d)
   | project TimeGenerated, Title, Severity, Status
   | order by TimeGenerated desc
   ```

   Until **`NTANetAnalytics`** (or whatever table your **`high_risk_network_query`** uses) matches real traffic, the rule may not fire; the default bootstrap query in Terraform is intentionally conservative.

#### D) Playbook (Logic App) and Function

1. Open the **Consumption** Logic App playbook (output `sentinel_playbook_name` / `sentinel_playbook_id`). In **API connections**, ensure the **Microsoft Sentinel** connection status is **Connected** (use **Authorize** / **Edit API connection** if it shows **Error**).
2. **Logic app designer** should show the **incident** trigger and **HTTP** action to the Function. **Save** if you changed connections.
3. Create or wait for a **Sentinel incident** that matches your automation (or run the playbook manually from **Runs history** if you add a test trigger).
4. Open **Runs history** on the Logic App: the run should succeed and the HTTP action should **POST** to `.../api/sentinel-responder` with `x-functions-key`.
5. On the **Function App** → **Functions** → `sentinel_responder` → **Monitor** (or Application Insights if configured), confirm invocations and a JSON response that includes a **`recommendation`** (shape depends on `function_app` code).

## Configuration notes

- `create_network_watcher` (default `true`) creates `azurerm_network_watcher` named `<project>-<environment>-nw` in the SOC resource group. Outputs: `network_watcher_id`, `network_watcher_name`, `network_watcher_resource_group_name`. Azure allows **only one Network Watcher per region per subscription**; if one already exists (for example from the portal), set `create_network_watcher = false` and point `network_watcher_*` at that resource.
- `create_minimal_sample_network` (default `true`) provisions a minimal VNet (`10.248.0.0/16`), subnet (`10.248.1.0/24`), and NSG for runnable defaults. Outputs: `sample_virtual_network_id`, `sample_subnet_id`, `sample_network_security_group_id`.
- `enable_flow_logs` (default `true`) toggles Network Watcher **virtual network** flow logs plus Traffic Analytics to the workspace.
- `virtual_network_ids` lists **additional** virtual network resource IDs for flow logs; combined with the sample VNet when `create_minimal_sample_network` is true. Use `create_minimal_sample_network = false` if you want **only** your own VNets.
- `high_risk_network_query` defaults to a **bootstrap** query on the `Usage` table so Terraform can create the rule before VNet Traffic Analytics data exists (Sentinel validates KQL at create time). After **`NTANetAnalytics`** has the rows you care about, set `high_risk_network_query` in tfvars to VNet-aligned KQL (see `variables.tf`; NSG-centric **`AzureNetworkAnalytics_CL`** samples on Learn apply to NSG flow logs, not this repo’s default VNet path).
- `openai_location` should be an Azure OpenAI region where your subscription has model quota.
- `response_webhook_url` is optional and sensitive; keep it in local or CI-provided tfvars.
- `auto_response_mode` should remain `recommend` until automatic response actions are implemented and approved.
- `create_traffic_test_vms` (default `false`) provisions two Ubuntu VMs on the sample subnet with a systemd ping loop between their private IPs; set `traffic_test_vm_size` if your region returns `SkuNotAvailable` for the default SKU. Outputs: `traffic_test_vm_*_public_ip`, `traffic_test_vm_*_private_ip`, `traffic_test_vm_*_name` (for `scripts/generate-flow-traffic.*`).
- `enable_ssh_brute_force_lab` (default `false`, requires `create_traffic_test_vms`) adds AMA syslog collection, a Sentinel rule **SSH brute force (lab)** (MITRE T1110), and password auth on VM B for `scripts/simulate-ssh-brute-force.*`. See [docs/lab-scenarios-ssh.md](docs/lab-scenarios-ssh.md).
- `enable_port_scan_lab` (default `false`, requires `create_traffic_test_vms`) adds a Sentinel rule **Port scan (lab)** (MITRE T1046) and `nmap` on VM A for `scripts/simulate-port-scan.*`. See [docs/lab-scenarios-port-scan.md](docs/lab-scenarios-port-scan.md).

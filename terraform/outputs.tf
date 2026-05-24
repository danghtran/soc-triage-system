output "resource_group_name" {
  description = "Name of the resource group created for the SOC triage system."
  value       = azurerm_resource_group.soc.name
}

output "log_analytics_workspace_id" {
  description = "Resource ID of the Log Analytics workspace connected to Microsoft Sentinel."
  value       = azurerm_log_analytics_workspace.soc.id
}

output "log_analytics_workspace_name" {
  description = "Name of the Log Analytics workspace connected to Microsoft Sentinel."
  value       = azurerm_log_analytics_workspace.soc.name
}

output "sentinel_workspace_onboarding_id" {
  description = "Resource ID for the Microsoft Sentinel onboarding resource."
  value       = azurerm_sentinel_log_analytics_workspace_onboarding.soc.id
}

output "storage_account_name" {
  description = "Storage account that receives Network Watcher flow log blobs."
  value       = azurerm_storage_account.flow_logs.name
}

output "network_watcher_flow_log_ids" {
  description = "Network Watcher virtual network flow log resource IDs keyed by stable Terraform keys (sample, ext-0, ext-1, ...)."
  value       = { for key, flow_log in azurerm_network_watcher_flow_log.vnet : key => flow_log.id }
}

output "network_watcher_id" {
  description = "Resource ID of the Terraform-managed Network Watcher when create_network_watcher is true; null otherwise."
  value       = var.create_network_watcher ? azurerm_network_watcher.managed[0].id : null
}

output "network_watcher_name" {
  description = "Name of the Network Watcher used for NSG flow logs (managed or existing)."
  value       = local.flow_log_network_watcher_name
}

output "network_watcher_resource_group_name" {
  description = "Resource group containing the Network Watcher used for NSG flow logs."
  value       = local.flow_log_network_watcher_rg
}

output "sample_network_security_group_id" {
  description = "Resource ID of the minimal sample NSG when create_minimal_sample_network is true; null otherwise."
  value       = var.create_minimal_sample_network ? azurerm_network_security_group.sample[0].id : null
}

output "sample_virtual_network_id" {
  description = "Resource ID of the minimal sample VNet when create_minimal_sample_network is true; null otherwise."
  value       = var.create_minimal_sample_network ? azurerm_virtual_network.sample[0].id : null
}

output "sample_subnet_id" {
  description = "Resource ID of the minimal sample subnet when create_minimal_sample_network is true; null otherwise."
  value       = var.create_minimal_sample_network ? azurerm_subnet.sample[0].id : null
}

output "function_app_name" {
  description = "Function App intended to host AI enrichment and automated response handlers."
  value       = azurerm_linux_function_app.responder.name
}

output "function_app_default_hostname" {
  description = "Default hostname for the Function App."
  value       = azurerm_linux_function_app.responder.default_hostname
}

output "incident_demo_url" {
  description = "HTTPS URL of the optional HTML incident demo (anonymous route); null when enable_incident_demo is false."
  value       = var.enable_incident_demo ? "https://${azurerm_linux_function_app.responder.default_hostname}/api/incident-demo" : null
}

output "incident_demo_generated_password" {
  description = "When enable_incident_demo is true and incident_demo_password was not set, the generated demo password (otherwise null). Retrieve with terraform output -raw incident_demo_generated_password."
  sensitive   = true
  value       = !var.enable_incident_demo || var.incident_demo_password != null ? null : random_password.incident_demo_password[0].result
}

output "openai_account_name" {
  description = "Azure OpenAI account that hosts the triage model deployment."
  value       = azurerm_cognitive_account.openai.name
}

output "openai_endpoint" {
  description = "Azure OpenAI endpoint for AI-assisted triage."
  value       = azurerm_cognitive_account.openai.endpoint
}

output "openai_deployment_name" {
  description = "Name of the Azure OpenAI model deployment for triage processing."
  value       = azurerm_cognitive_deployment.triage_model.name
}

output "sentinel_playbook_id" {
  description = "Resource ID of the optional Terraform-managed Sentinel incident playbook (Logic App workflow)."
  value       = var.create_sentinel_playbook ? azapi_resource.sentinel_incident_playbook[0].id : null
}

output "sentinel_playbook_name" {
  description = "Name of the optional Terraform-managed Sentinel incident playbook (Logic App workflow)."
  value       = var.create_sentinel_playbook ? azapi_resource.sentinel_incident_playbook[0].name : null
}

output "sentinel_playbook_automation_rule_id" {
  description = "Resource ID of the Sentinel automation rule that runs the responder playbook when an incident is created; null if create_sentinel_playbook is false."
  value       = var.create_sentinel_playbook ? azurerm_sentinel_automation_rule.incident_run_responder_playbook[0].id : null
}

output "traffic_test_vm_a_public_ip" {
  description = "Public IP of traffic-test VM A when create_traffic_test_vms is true; null otherwise."
  value       = local.traffic_test_vms_enabled ? azurerm_public_ip.traffic_test[0].ip_address : null
}

output "traffic_test_vm_b_public_ip" {
  description = "Public IP of traffic-test VM B when create_traffic_test_vms is true; null otherwise."
  value       = local.traffic_test_vms_enabled ? azurerm_public_ip.traffic_test[1].ip_address : null
}

output "traffic_test_vm_a_private_ip" {
  description = "Private IP of traffic-test VM A when create_traffic_test_vms is true; null otherwise."
  value       = local.traffic_test_vms_enabled ? azurerm_network_interface.traffic_test[0].private_ip_address : null
}

output "traffic_test_vm_b_private_ip" {
  description = "Private IP of traffic-test VM B when create_traffic_test_vms is true; null otherwise."
  value       = local.traffic_test_vms_enabled ? azurerm_network_interface.traffic_test[1].private_ip_address : null
}

output "traffic_test_vm_a_name" {
  description = "Azure VM resource name for traffic-test VM A when create_traffic_test_vms is true; null otherwise."
  value       = local.traffic_test_vms_enabled ? azurerm_linux_virtual_machine.traffic_test_a[0].name : null
}

output "traffic_test_vm_b_name" {
  description = "Azure VM resource name for traffic-test VM B when create_traffic_test_vms is true; null otherwise."
  value       = local.traffic_test_vms_enabled ? azurerm_linux_virtual_machine.traffic_test_b[0].name : null
}

output "ssh_brute_force_lab_enabled" {
  description = "True when the SSH brute-force lab (syslog DCR, detection rule, lab password on VM B) is provisioned."
  value       = local.ssh_brute_force_lab_enabled
}

output "ssh_brute_force_lab_username" {
  description = "Lab SSH user on traffic-test VM B when enable_ssh_brute_force_lab is true; null otherwise."
  value       = local.ssh_brute_force_lab_enabled ? var.ssh_brute_force_lab_username : null
}

output "ssh_brute_force_lab_password" {
  description = "Lab SSH password for VM B (generated or from tfvars). terraform output -raw ssh_brute_force_lab_password"
  sensitive   = true
  value       = local.ssh_brute_force_lab_enabled ? local.ssh_brute_force_lab_password_effective : null
}

output "ssh_brute_force_detection_rule_name" {
  description = "Display name of the Sentinel SSH brute-force scheduled rule when the lab is enabled."
  value       = local.ssh_brute_force_lab_enabled ? azurerm_sentinel_alert_rule_scheduled.ssh_brute_force[0].display_name : null
}

output "port_scan_lab_enabled" {
  description = "True when the port-scan lab (Sentinel rule on NTANetAnalytics, nmap on VM A) is provisioned."
  value       = local.port_scan_lab_enabled
}

output "port_scan_detection_rule_name" {
  description = "Display name of the Sentinel port-scan scheduled rule when the lab is enabled."
  value       = local.port_scan_lab_enabled ? azurerm_sentinel_alert_rule_scheduled.port_scan[0].display_name : null
}

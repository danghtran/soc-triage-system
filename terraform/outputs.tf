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
  description = "Storage account that receives NSG flow logs."
  value       = azurerm_storage_account.flow_logs.name
}

output "network_watcher_flow_log_ids" {
  description = "Network Watcher flow log resource IDs keyed by configured NSG key."
  value       = { for key, flow_log in azurerm_network_watcher_flow_log.nsg : key => flow_log.id }
}

output "function_app_name" {
  description = "Function App intended to host AI enrichment and automated response handlers."
  value       = azurerm_linux_function_app.responder.name
}

output "function_app_default_hostname" {
  description = "Default hostname for the Function App."
  value       = azurerm_linux_function_app.responder.default_hostname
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

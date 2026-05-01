variable "project_name" {
  description = "Short project name used in Azure resource names."
  type        = string
  default     = "socai"

  validation {
    condition     = can(regex("^[a-z0-9]{3,12}$", var.project_name))
    error_message = "project_name must be 3-12 lowercase alphanumeric characters."
  }
}

variable "environment" {
  description = "Deployment environment name used in Azure resource names."
  type        = string
  default     = "dev"

  validation {
    condition     = can(regex("^[a-z0-9-]{2,12}$", var.environment))
    error_message = "environment must be 2-12 characters containing lowercase letters, numbers, or hyphens."
  }
}

variable "location" {
  description = "Azure region for the Sentinel workspace, storage accounts, and responder Function App."
  type        = string
  default     = "eastus"
}

variable "openai_location" {
  description = "Azure region for Azure OpenAI. Use a region where your subscription has Azure OpenAI quota."
  type        = string
  default     = "eastus"
}

variable "tags" {
  description = "Tags applied to all supported resources."
  type        = map(string)
  default     = {}
}

variable "log_analytics_sku" {
  description = "SKU for the Log Analytics workspace."
  type        = string
  default     = "PerGB2018"
}

variable "log_retention_days" {
  description = "Retention period for the Log Analytics workspace."
  type        = number
  default     = 90

  validation {
    condition     = var.log_retention_days >= 30 && var.log_retention_days <= 730
    error_message = "log_retention_days must be between 30 and 730."
  }
}

variable "storage_replication_type" {
  description = "Replication type for storage accounts used by flow logs and the Function App."
  type        = string
  default     = "LRS"
}

variable "enable_nsg_flow_logs" {
  description = "Whether to enable Network Watcher flow logs for the supplied NSG IDs."
  type        = bool
  default     = true
}

variable "network_watcher_name" {
  description = "Name of the regional Network Watcher. Azure commonly creates NetworkWatcher_<region> automatically."
  type        = string
  default     = null
}

variable "network_watcher_resource_group_name" {
  description = "Resource group for the regional Network Watcher. Azure commonly uses NetworkWatcherRG."
  type        = string
  default     = "NetworkWatcherRG"
}

variable "network_security_group_ids" {
  description = "Existing Network Security Group resource IDs to ingest using NSG flow logs and Traffic Analytics."
  type        = list(string)
  default     = []
}

variable "flow_log_retention_days" {
  description = "Number of days to retain raw NSG flow logs in the storage account."
  type        = number
  default     = 30

  validation {
    condition     = var.flow_log_retention_days >= 0 && var.flow_log_retention_days <= 365
    error_message = "flow_log_retention_days must be between 0 and 365."
  }
}

variable "traffic_analytics_interval_minutes" {
  description = "Traffic Analytics processing interval. Azure supports 10 or 60 minutes."
  type        = number
  default     = 10

  validation {
    condition     = contains([10, 60], var.traffic_analytics_interval_minutes)
    error_message = "traffic_analytics_interval_minutes must be 10 or 60."
  }
}

variable "high_risk_network_query" {
  description = "KQL query used by the scheduled Sentinel analytics rule to identify high-risk network traffic."
  type        = string
  default     = <<-KQL
    AzureNetworkAnalytics_CL
    | where FlowStatus_s =~ "D" or AllowedInFlows_d > 1000 or DeniedInFlows_d > 1000
    | summarize EventCount = count(), FirstSeen = min(TimeGenerated), LastSeen = max(TimeGenerated) by SrcIP_s, DestIP_s, DestPort_d, L4Protocol_s
    | where EventCount > 10
  KQL
}

variable "alert_suppression_duration" {
  description = "ISO-8601 duration for suppressing repeated high-risk network alerts."
  type        = string
  default     = "PT1H"
}

variable "high_risk_network_query_frequency" {
  description = "How often Sentinel runs the high-risk network analytics query."
  type        = string
  default     = "PT15M"
}

variable "high_risk_network_query_period" {
  description = "Lookback period for the high-risk network analytics query."
  type        = string
  default     = "PT15M"
}

variable "high_risk_network_alert_severity" {
  description = "Severity assigned to incidents created by the high-risk network analytics rule."
  type        = string
  default     = "Medium"

  validation {
    condition     = contains(["Informational", "Low", "Medium", "High"], var.high_risk_network_alert_severity)
    error_message = "high_risk_network_alert_severity must be Informational, Low, Medium, or High."
  }
}

variable "high_risk_network_trigger_threshold" {
  description = "Number of query results required to trigger the high-risk network analytics rule."
  type        = number
  default     = 0
}

variable "openai_sku_name" {
  description = "Azure OpenAI Cognitive Services account SKU."
  type        = string
  default     = "S0"
}

variable "openai_public_network_access_enabled" {
  description = "Whether the Azure OpenAI account permits public network access."
  type        = bool
  default     = true
}

variable "openai_model_deployment" {
  description = "Azure OpenAI model deployment configuration for AI-assisted triage."
  type = object({
    name          = string
    model_name    = string
    model_version = string
    scale_type    = optional(string, "Standard")
    capacity      = optional(number, 10)
  })
  default = {
    name          = "gpt-4o-mini"
    model_name    = "gpt-4o-mini"
    model_version = "2024-07-18"
  }
}

variable "auto_response_mode" {
  description = "Responder behavior. Use recommend to produce AI guidance only; use auto to allow automated actions in responder code."
  type        = string
  default     = "recommend"

  validation {
    condition     = contains(["recommend", "auto"], var.auto_response_mode)
    error_message = "auto_response_mode must be either recommend or auto."
  }
}

variable "function_app_runtime" {
  description = "Python runtime version for the responder Function App."
  type        = string
  default     = "3.11"
}

variable "response_webhook_url" {
  description = "Optional downstream SOAR/ticketing webhook used by responder code. Leave empty to disable."
  type        = string
  default     = ""
  sensitive   = true
}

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
  default     = "canadaeast"
}

variable "openai_location" {
  description = "Azure region for Azure OpenAI. Use a region where your subscription has Azure OpenAI quota."
  type        = string
  default     = "canadaeast"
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

variable "enable_flow_logs" {
  description = "Whether to enable Network Watcher virtual network flow logs (see virtual_network_ids and create_minimal_sample_network)."
  type        = bool
  default     = true
}

variable "create_minimal_sample_network" {
  description = "When true, provisions a small VNet, subnet, and NSG in the SOC resource group and enables virtual network flow logs on that VNet so apply works without pre-existing VNets."
  type        = bool
  default     = true
}

variable "create_network_watcher" {
  description = "When true, creates a regional Network Watcher in the SOC resource group (one per region per subscription). Set false and configure network_watcher_* to use an existing watcher instead."
  type        = bool
  default     = true
}

variable "network_watcher_name" {
  description = "Used only when create_network_watcher is false: name of the existing regional Network Watcher (e.g. NetworkWatcher_canadaeast)."
  type        = string
  default     = null
}

variable "network_watcher_resource_group_name" {
  description = "Used only when create_network_watcher is false: resource group containing the existing Network Watcher (often NetworkWatcherRG)."
  type        = string
  default     = "NetworkWatcherRG"
}

variable "virtual_network_ids" {
  description = "Additional virtual network resource IDs for Network Watcher VNet flow logs and Traffic Analytics. Combined with the sample VNet when create_minimal_sample_network is true. (NSG flow logs are blocked for new resources; use VNet IDs.)"
  type        = list(string)
  default     = []
}

variable "flow_log_retention_days" {
  description = "Number of days to retain flow log blobs in the storage account."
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
  description = <<-EOT
    KQL for the scheduled Sentinel rule. The default references only the Usage table so the rule can be created
    before Traffic Analytics data exists in Log Analytics.

    For **virtual network flow logs** (this repo’s default), Traffic Analytics writes to **NTANetAnalytics** (and related
    tables such as **NTAIpDetails**), not **AzureNetworkAnalytics_CL**. The latter is commonly used with **NSG** flow log
    / older Traffic Analytics documentation. See:
    https://learn.microsoft.com/en-us/azure/network-watcher/traffic-analytics-queries

    Example override (tune thresholds and time window for your environment):
    NTANetAnalytics
    | where TimeGenerated > ago(1h) and SubType == "FlowLog"
    | summarize EventCount = count() by SrcIp, DestIp, DestPort, L4Protocol
    | where EventCount > 50
  EOT
  type        = string
  default     = <<-KQL
    Usage
    | where TimeGenerated > ago(1d)
    | where false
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
  description = "Azure OpenAI model deployment configuration for AI-assisted triage. scale_type maps to the deployment SKU name (e.g. GlobalStandard or Standard, depending on region/model availability)."
  type = object({
    name          = string
    model_name    = string
    model_version = string
    scale_type    = optional(string, "GlobalStandard")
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

variable "enable_incident_demo" {
  description = "When true, provisions Microsoft Sentinel Contributor on the workspace for the Function identity, sets demo credentials in app settings, and enables the anonymous /api/incident-demo HTML flow to create test incidents. Disable in production or front the app with Azure AD / API Management."
  type        = bool
  default     = false
}

variable "incident_demo_username" {
  description = "Username for the incident-demo login form (plain HTTP form auth, not Azure AD)."
  type        = string
  default     = "demo"
}

variable "incident_demo_password" {
  description = "Password for the incident-demo login. When null and enable_incident_demo is true, Terraform generates a random password (see output incident_demo_generated_password)."
  type        = string
  default     = null
  sensitive   = true
}

variable "incident_demo_session_secret" {
  description = "HMAC secret for incident-demo session cookies. When null and enable_incident_demo is true, Terraform generates a random value."
  type        = string
  default     = null
  sensitive   = true
}

variable "create_sentinel_playbook" {
  description = "When true, provisions a Logic App playbook that triggers on Sentinel incident creation and POSTs the incident payload to the responder Function endpoint."
  type        = bool
  default     = false
}

variable "sentinel_playbook_function_key" {
  description = "Function key used by the Sentinel playbook to call the responder Function endpoint (x-functions-key header). Required when create_sentinel_playbook is true."
  type        = string
  default     = ""
  sensitive   = true
}

variable "sentinel_playbook_name" {
  description = "Optional override name for the Sentinel playbook (Logic App workflow). Default derives from project/environment."
  type        = string
  default     = null
}

variable "sentinel_playbook_automation_rule_order" {
  description = "Execution order (1-1000) for the Sentinel automation rule that runs the responder playbook on new incidents. Increase if this conflicts with an existing rule in the workspace."
  type        = number
  default     = 10

  validation {
    condition     = var.sentinel_playbook_automation_rule_order >= 1 && var.sentinel_playbook_automation_rule_order <= 1000
    error_message = "sentinel_playbook_automation_rule_order must be between 1 and 1000."
  }
}

variable "create_traffic_test_vms" {
  description = "When true (and create_minimal_sample_network is true), provisions two Ubuntu VMs on the sample subnet with public IPs. Cloud-init runs a systemd service that pings the peer in a loop to generate east-west ICMP for VNet flow logs / Traffic Analytics."
  type        = bool
  default     = false
}

variable "traffic_test_vm_size" {
  description = "VM SKU for the optional traffic-test pair. In capacity-tight regions (e.g. Canada East), B-series and small B2s may return SkuNotAvailable; Standard_D2s_v3 is a reliable fallback. Cheapest where available: Standard_B1ls, Standard_B1s, Standard_B2s."
  type        = string
  default     = "Standard_D2s_v3"
}

variable "traffic_test_vm_admin_username" {
  description = "Linux admin username for the optional traffic-test VMs."
  type        = string
  default     = "azureuser"
}

variable "traffic_test_vm_ssh_public_key" {
  description = "SSH public key for the optional traffic-test VMs (required when create_traffic_test_vms is true)."
  type        = string
  default     = ""
  sensitive   = true
}

variable "traffic_test_vm_ssh_source_address_prefixes" {
  description = "Inbound SSH allowed source CIDRs for the traffic-test NSG rule. Use an empty list (default) to allow SSH from the Internet via source prefix Internet. Azure does not allow '*' in source_address_prefixes; do not pass [\"*\"]."
  type        = list(string)
  default     = []
}

variable "enable_ssh_brute_force_lab" {
  description = "When true (requires create_traffic_test_vms), enables syslog collection via AMA, a Sentinel SSH brute-force detection rule, and lab password auth on traffic-test VM B for simulation scripts."
  type        = bool
  default     = false
}

variable "ssh_brute_force_lab_username" {
  description = "Linux username on traffic-test VM B used for SSH brute-force simulation (password auth enabled only when enable_ssh_brute_force_lab is true)."
  type        = string
  default     = "labtarget"
}

variable "ssh_brute_force_lab_password" {
  description = "Password for ssh_brute_force_lab_username on VM B. When null and enable_ssh_brute_force_lab is true, Terraform generates one (see output ssh_brute_force_lab_password)."
  type        = string
  default     = null
  sensitive   = true
}

variable "ssh_brute_force_failed_attempt_threshold" {
  description = "Minimum failed SSH attempts per source IP per 5-minute bin to alert (embedded in ssh-brute-force.kql)."
  type        = number
  default     = 5

  validation {
    condition     = var.ssh_brute_force_failed_attempt_threshold >= 3 && var.ssh_brute_force_failed_attempt_threshold <= 100
    error_message = "ssh_brute_force_failed_attempt_threshold must be between 3 and 100."
  }
}

variable "ssh_brute_force_query_frequency" {
  description = "How often Sentinel runs the SSH brute-force detection query."
  type        = string
  default     = "PT5M"
}

variable "ssh_brute_force_query_period" {
  description = "Lookback period for the SSH brute-force detection query."
  type        = string
  default     = "PT1H"
}

variable "ssh_brute_force_alert_severity" {
  description = "Severity for incidents created by the SSH brute-force detection rule."
  type        = string
  default     = "High"

  validation {
    condition     = contains(["Informational", "Low", "Medium", "High"], var.ssh_brute_force_alert_severity)
    error_message = "ssh_brute_force_alert_severity must be Informational, Low, Medium, or High."
  }
}

variable "enable_port_scan_lab" {
  description = "When true (requires create_traffic_test_vms), provisions a Sentinel port-scan rule on NTANetAnalytics and installs nmap on traffic-test VM A for simulation scripts."
  type        = bool
  default     = false
}

variable "port_scan_distinct_ports_threshold" {
  description = "Minimum distinct destination ports per src/dest pair per 5m bin to alert (embedded in port-scan.kql)."
  type        = number
  default     = 15

  validation {
    condition     = var.port_scan_distinct_ports_threshold >= 5 && var.port_scan_distinct_ports_threshold <= 500
    error_message = "port_scan_distinct_ports_threshold must be between 5 and 500."
  }
}

variable "port_scan_query_frequency" {
  description = "How often Sentinel runs the port-scan detection query."
  type        = string
  default     = "PT15M"
}

variable "port_scan_query_period" {
  description = "Lookback period for the port-scan detection query."
  type        = string
  default     = "PT1H"
}

variable "port_scan_alert_severity" {
  description = "Severity for incidents created by the port-scan detection rule."
  type        = string
  default     = "Medium"

  validation {
    condition     = contains(["Informational", "Low", "Medium", "High"], var.port_scan_alert_severity)
    error_message = "port_scan_alert_severity must be Informational, Low, Medium, or High."
  }
}

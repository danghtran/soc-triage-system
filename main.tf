locals {
  name_prefix          = lower(replace("${var.project_name}-${var.environment}", "_", "-"))
  network_watcher_name = coalesce(var.network_watcher_name, "NetworkWatcher_${var.location}")
  common_tags = merge(
    {
      workload = "soc-triage"
      managed  = "terraform"
    },
    var.tags
  )
}

resource "random_string" "suffix" {
  length  = 6
  upper   = false
  special = false
}

resource "azurerm_resource_group" "soc" {
  name     = "${local.name_prefix}-rg"
  location = var.location
  tags     = local.common_tags
}

resource "azurerm_log_analytics_workspace" "soc" {
  name                = "${local.name_prefix}-law"
  location            = azurerm_resource_group.soc.location
  resource_group_name = azurerm_resource_group.soc.name
  sku                 = var.log_analytics_sku
  retention_in_days   = var.log_retention_days
  tags                = local.common_tags
}

resource "azurerm_log_analytics_solution" "sentinel" {
  solution_name         = "SecurityInsights"
  location              = azurerm_resource_group.soc.location
  resource_group_name   = azurerm_resource_group.soc.name
  workspace_resource_id = azurerm_log_analytics_workspace.soc.id
  workspace_name        = azurerm_log_analytics_workspace.soc.name
  tags                  = local.common_tags

  plan {
    publisher = "Microsoft"
    product   = "OMSGallery/SecurityInsights"
  }
}

resource "azurerm_sentinel_log_analytics_workspace_onboarding" "soc" {
  workspace_id = azurerm_log_analytics_workspace.soc.id
}

resource "azurerm_storage_account" "flow_logs" {
  name                     = substr(replace("${local.name_prefix}flow${random_string.suffix.result}", "-", ""), 0, 24)
  resource_group_name      = azurerm_resource_group.soc.name
  location                 = azurerm_resource_group.soc.location
  account_tier             = "Standard"
  account_replication_type = var.storage_replication_type
  min_tls_version          = "TLS1_2"
  tags                     = local.common_tags
}

data "azurerm_network_watcher" "regional" {
  name                = local.network_watcher_name
  resource_group_name = var.network_watcher_resource_group_name
}

resource "azurerm_network_watcher_flow_log" "nsg" {
  for_each = var.enable_nsg_flow_logs ? toset(var.network_security_group_ids) : toset([])

  name                      = "${local.name_prefix}-flow-${substr(md5(each.value), 0, 8)}"
  network_watcher_name      = data.azurerm_network_watcher.regional.name
  resource_group_name       = data.azurerm_network_watcher.regional.resource_group_name
  network_security_group_id = each.value
  storage_account_id        = azurerm_storage_account.flow_logs.id
  enabled                   = true

  retention_policy {
    enabled = true
    days    = var.flow_log_retention_days
  }

  traffic_analytics {
    enabled               = true
    workspace_id          = azurerm_log_analytics_workspace.soc.workspace_id
    workspace_region      = azurerm_log_analytics_workspace.soc.location
    workspace_resource_id = azurerm_log_analytics_workspace.soc.id
    interval_in_minutes   = var.traffic_analytics_interval_minutes
  }
}

resource "azurerm_sentinel_alert_rule_scheduled" "high_risk_network" {
  name                       = "${local.name_prefix}-high-risk-network"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.soc.id
  display_name               = "High-risk network traffic"
  description                = "Detects suspicious or high-volume network traffic from Traffic Analytics."
  severity                   = var.high_risk_network_alert_severity
  query                      = var.high_risk_network_query
  query_frequency            = var.high_risk_network_query_frequency
  query_period               = var.high_risk_network_query_period
  trigger_operator           = "GreaterThan"
  trigger_threshold          = var.high_risk_network_trigger_threshold
  suppression_enabled        = true
  suppression_duration       = var.alert_suppression_duration
  enabled                    = true

  incident {
    create_incident_enabled = true

    grouping {
      enabled                 = true
      entity_matching_method  = "AllEntities"
      lookback_duration       = "PT5H"
      reopen_closed_incidents = false
    }
  }

  event_grouping {
    aggregation_method = "SingleAlert"
  }

  depends_on = [
    azurerm_sentinel_log_analytics_workspace_onboarding.soc,
  ]
}

resource "azurerm_cognitive_account" "openai" {
  name                          = "${local.name_prefix}-openai-${random_string.suffix.result}"
  location                      = var.openai_location
  resource_group_name           = azurerm_resource_group.soc.name
  kind                          = "OpenAI"
  sku_name                      = var.openai_sku_name
  custom_subdomain_name         = substr("${local.name_prefix}-openai-${random_string.suffix.result}", 0, 64)
  public_network_access_enabled = var.openai_public_network_access_enabled
  tags                          = local.common_tags
}

resource "azurerm_cognitive_deployment" "triage_model" {
  name                 = var.openai_model_deployment.name
  cognitive_account_id = azurerm_cognitive_account.openai.id

  model {
    format  = "OpenAI"
    name    = var.openai_model_deployment.model_name
    version = var.openai_model_deployment.model_version
  }

  scale {
    type     = var.openai_model_deployment.scale_type
    capacity = var.openai_model_deployment.capacity
  }
}

resource "azurerm_service_plan" "responder" {
  name                = "${local.name_prefix}-responder-plan"
  resource_group_name = azurerm_resource_group.soc.name
  location            = azurerm_resource_group.soc.location
  os_type             = "Linux"
  sku_name            = "Y1"
  tags                = local.common_tags
}

resource "azurerm_storage_account" "function" {
  name                     = substr(replace("${local.name_prefix}func${random_string.suffix.result}", "-", ""), 0, 24)
  resource_group_name      = azurerm_resource_group.soc.name
  location                 = azurerm_resource_group.soc.location
  account_tier             = "Standard"
  account_replication_type = var.storage_replication_type
  min_tls_version          = "TLS1_2"
  tags                     = local.common_tags
}

resource "azurerm_linux_function_app" "responder" {
  name                       = "${local.name_prefix}-responder-${random_string.suffix.result}"
  resource_group_name        = azurerm_resource_group.soc.name
  location                   = azurerm_resource_group.soc.location
  service_plan_id            = azurerm_service_plan.responder.id
  storage_account_name       = azurerm_storage_account.function.name
  storage_account_access_key = azurerm_storage_account.function.primary_access_key
  https_only                 = true
  tags                       = local.common_tags

  identity {
    type = "SystemAssigned"
  }

  site_config {
    application_stack {
      python_version = var.function_app_runtime
    }
  }

  app_settings = {
    "FUNCTIONS_WORKER_RUNTIME"       = "python"
    "SCM_DO_BUILD_DURING_DEPLOYMENT" = "true"
    "LOG_ANALYTICS_WORKSPACE_ID"     = azurerm_log_analytics_workspace.soc.workspace_id
    "SENTINEL_WORKSPACE_RESOURCE_ID" = azurerm_log_analytics_workspace.soc.id
    "AZURE_OPENAI_ENDPOINT"          = azurerm_cognitive_account.openai.endpoint
    "AZURE_OPENAI_DEPLOYMENT"        = azurerm_cognitive_deployment.triage_model.name
    "AUTO_RESPONSE_MODE"             = var.auto_response_mode
    "RESPONSE_WEBHOOK_URL"           = var.response_webhook_url
  }
}

resource "azurerm_role_assignment" "function_openai_user" {
  scope                = azurerm_cognitive_account.openai.id
  role_definition_name = "Cognitive Services OpenAI User"
  principal_id         = azurerm_linux_function_app.responder.identity[0].principal_id
}

resource "azurerm_role_assignment" "function_log_analytics_reader" {
  scope                = azurerm_log_analytics_workspace.soc.id
  role_definition_name = "Log Analytics Reader"
  principal_id         = azurerm_linux_function_app.responder.identity[0].principal_id
}

resource "azurerm_role_assignment" "function_sentinel_responder" {
  scope                = azurerm_resource_group.soc.id
  role_definition_name = "Microsoft Sentinel Responder"
  principal_id         = azurerm_linux_function_app.responder.identity[0].principal_id
}

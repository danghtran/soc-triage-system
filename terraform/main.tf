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
  # Virtual network flow logs (NSG flow logs cannot be newly created after June 2025). Static map keys;
  # values may be unknown until apply for the sample VNet id.
  flow_log_vnet_targets = merge(
    { for idx, id in var.virtual_network_ids : "ext-${idx}" => id },
    var.create_minimal_sample_network ? { "sample" = azurerm_virtual_network.sample[0].id } : {}
  )

  flow_log_network_watcher_name = var.create_network_watcher ? azurerm_network_watcher.managed[0].name : data.azurerm_network_watcher.regional[0].name
  flow_log_network_watcher_rg   = var.create_network_watcher ? azurerm_resource_group.soc.name : data.azurerm_network_watcher.regional[0].resource_group_name

  incident_demo_password_effective = !var.enable_incident_demo ? "" : (
    var.incident_demo_password != null ? var.incident_demo_password : random_password.incident_demo_password[0].result
  )
  incident_demo_session_secret_effective = !var.enable_incident_demo ? "" : (
    var.incident_demo_session_secret != null ? var.incident_demo_session_secret : random_password.incident_demo_session_secret[0].result
  )
}

resource "random_string" "suffix" {
  length  = 6
  upper   = false
  special = false
}

resource "random_password" "incident_demo_password" {
  count   = var.enable_incident_demo && var.incident_demo_password == null ? 1 : 0
  length  = 24
  special = false
}

resource "random_password" "incident_demo_session_secret" {
  count   = var.enable_incident_demo && var.incident_demo_session_secret == null ? 1 : 0
  length  = 48
  special = false
}

resource "azurerm_resource_group" "soc" {
  name     = "${local.name_prefix}-rg"
  location = var.location
  tags     = local.common_tags
}

resource "azurerm_network_watcher" "managed" {
  count               = var.create_network_watcher ? 1 : 0
  name                = "${local.name_prefix}-nw"
  location            = var.location
  resource_group_name = azurerm_resource_group.soc.name
  tags                = local.common_tags
}

resource "azurerm_virtual_network" "sample" {
  count               = var.create_minimal_sample_network ? 1 : 0
  name                = "${local.name_prefix}-vnet"
  location            = azurerm_resource_group.soc.location
  resource_group_name = azurerm_resource_group.soc.name
  address_space       = ["10.248.0.0/16"]
  tags                = local.common_tags
}

resource "azurerm_subnet" "sample" {
  count                = var.create_minimal_sample_network ? 1 : 0
  name                 = "${local.name_prefix}-subnet"
  resource_group_name  = azurerm_resource_group.soc.name
  virtual_network_name = azurerm_virtual_network.sample[0].name
  address_prefixes     = ["10.248.1.0/24"]
}

resource "azurerm_network_security_group" "sample" {
  count               = var.create_minimal_sample_network ? 1 : 0
  name                = "${local.name_prefix}-nsg"
  location            = azurerm_resource_group.soc.location
  resource_group_name = azurerm_resource_group.soc.name
  tags                = local.common_tags
}

resource "azurerm_subnet_network_security_group_association" "sample" {
  count                     = var.create_minimal_sample_network ? 1 : 0
  subnet_id                 = azurerm_subnet.sample[0].id
  network_security_group_id = azurerm_network_security_group.sample[0].id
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
  count               = var.create_network_watcher ? 0 : 1
  name                = local.network_watcher_name
  resource_group_name = var.network_watcher_resource_group_name
}

resource "azurerm_network_watcher_flow_log" "vnet" {
  for_each = var.enable_flow_logs ? local.flow_log_vnet_targets : {}

  name                 = "${local.name_prefix}-flow-${substr(md5(each.key), 0, 8)}"
  network_watcher_name = local.flow_log_network_watcher_name
  resource_group_name  = local.flow_log_network_watcher_rg

  target_resource_id = each.value
  storage_account_id = azurerm_storage_account.flow_logs.id
  enabled            = true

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

  sku {
    name     = var.openai_model_deployment.scale_type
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

  app_settings = merge(
    {
      "FUNCTIONS_WORKER_RUNTIME"       = "python"
      "SCM_DO_BUILD_DURING_DEPLOYMENT" = "true"
      "LOG_ANALYTICS_WORKSPACE_ID"     = azurerm_log_analytics_workspace.soc.workspace_id
      "SENTINEL_WORKSPACE_RESOURCE_ID" = azurerm_log_analytics_workspace.soc.id
      "AZURE_OPENAI_ENDPOINT"          = azurerm_cognitive_account.openai.endpoint
      "AZURE_OPENAI_DEPLOYMENT"        = azurerm_cognitive_deployment.triage_model.name
      "AUTO_RESPONSE_MODE"             = var.auto_response_mode
      "RESPONSE_WEBHOOK_URL"           = var.response_webhook_url
    },
    var.enable_incident_demo ? {
      "INCIDENT_DEMO_ENABLED"        = "true"
      "INCIDENT_DEMO_USERNAME"       = var.incident_demo_username
      "INCIDENT_DEMO_PASSWORD"       = local.incident_demo_password_effective
      "INCIDENT_DEMO_SESSION_SECRET" = local.incident_demo_session_secret_effective
    } : {
      "INCIDENT_DEMO_ENABLED" = "false"
    }
  )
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

resource "azurerm_role_assignment" "function_sentinel_contributor_incident_demo" {
  count                = var.enable_incident_demo ? 1 : 0
  scope                = azurerm_log_analytics_workspace.soc.id
  role_definition_name = "Microsoft Sentinel Contributor"
  principal_id         = azurerm_linux_function_app.responder.identity[0].principal_id
}

data "azurerm_client_config" "current" {}

locals {
  responder_function_invoke_url = "https://${azurerm_linux_function_app.responder.default_hostname}/api/sentinel-responder"
}

resource "azurerm_api_connection" "sentinel" {
  count               = var.create_sentinel_playbook ? 1 : 0
  name                = "${local.name_prefix}-sentinel"
  resource_group_name = azurerm_resource_group.soc.name

  managed_api_id = "/subscriptions/${data.azurerm_client_config.current.subscription_id}/providers/Microsoft.Web/locations/${azurerm_resource_group.soc.location}/managedApis/azuresentinel"
  display_name   = "${local.name_prefix}-sentinel"

  tags = local.common_tags
}

resource "azapi_resource" "sentinel_incident_playbook" {
  count     = var.create_sentinel_playbook ? 1 : 0
  type      = "Microsoft.Logic/workflows@2019-05-01"
  name      = coalesce(var.sentinel_playbook_name, "${local.name_prefix}-sentinel-playbook")
  location  = azurerm_resource_group.soc.location
  parent_id = azurerm_resource_group.soc.id

  tags = local.common_tags

  body = {
    properties = {
      state = "Enabled"
      parameters = {
        "$connections" = {
          value = {
            azuresentinel = {
              connectionId   = azurerm_api_connection.sentinel[0].id
              connectionName = azurerm_api_connection.sentinel[0].name
              id             = azurerm_api_connection.sentinel[0].managed_api_id
            }
          }
        }
      }
      definition = {
        "$schema"      = "https://schema.management.azure.com/providers/Microsoft.Logic/schemas/2016-06-01/workflowdefinition.json#"
        contentVersion = "1.0.0.0"
        parameters = {
          "$connections" = {
            type         = "Object"
            defaultValue = {}
          }
        }
        triggers = {
          Microsoft_Sentinel_incident = {
            type = "ApiConnectionWebhook"
            inputs = {
              host = {
                connection = {
                  name = "@parameters('$connections')['azuresentinel']['connectionId']"
                }
              }
              path = "/incident-creation"
              body = {
                callback_url = "@{listCallbackUrl()}"
              }
            }
          }
        }
        actions = {
          Post_to_responder_function = {
            type = "Http"
            inputs = {
              method = "POST"
              uri    = local.responder_function_invoke_url
              headers = {
                "Content-Type"    = "application/json"
                "x-functions-key" = var.sentinel_playbook_function_key
              }
              body = "@triggerBody()"
            }
            runAfter = {}
          }
        }
        outputs = {}
      }
    }
  }
}

# Microsoft Sentinel requires this RBAC on the playbook's resource group (same as portal Settings > Playbook permissions).
data "azuread_service_principal" "azure_security_insights" {
  count        = var.create_sentinel_playbook ? 1 : 0
  display_name = "Azure Security Insights"
}

resource "azurerm_role_assignment" "sentinel_automation_contributor_soc_rg" {
  count                = var.create_sentinel_playbook ? 1 : 0
  scope                = azurerm_resource_group.soc.id
  role_definition_name = "Microsoft Sentinel Automation Contributor"
  principal_id         = data.azuread_service_principal.azure_security_insights[0].object_id

  depends_on = [
    azurerm_sentinel_log_analytics_workspace_onboarding.soc,
  ]
}

# Registers with Microsoft Sentinel so new incidents invoke the Logic App (webhook), which then POSTs to the Function.
resource "random_uuid" "sentinel_incident_playbook_automation_rule" {
  count = var.create_sentinel_playbook ? 1 : 0
}

resource "azurerm_sentinel_automation_rule" "incident_run_responder_playbook" {
  count                      = var.create_sentinel_playbook ? 1 : 0
  name                       = random_uuid.sentinel_incident_playbook_automation_rule[0].result
  log_analytics_workspace_id = azurerm_log_analytics_workspace.soc.id
  display_name               = "${local.name_prefix}-run-responder-playbook-on-incident"
  order                      = var.sentinel_playbook_automation_rule_order
  triggers_on                = "Incidents"
  triggers_when              = "Created"

  action_playbook {
    logic_app_id = azapi_resource.sentinel_incident_playbook[0].id
    order        = 1
  }

  depends_on = [
    azurerm_sentinel_log_analytics_workspace_onboarding.soc,
    azapi_resource.sentinel_incident_playbook,
    azurerm_role_assignment.sentinel_automation_contributor_soc_rg,
  ]
}

locals {
  ssh_brute_force_lab_enabled = var.create_minimal_sample_network && var.create_traffic_test_vms && var.enable_ssh_brute_force_lab

  ssh_brute_force_lab_password_effective = !local.ssh_brute_force_lab_enabled ? "" : (
    var.ssh_brute_force_lab_password != null ? var.ssh_brute_force_lab_password : random_password.ssh_brute_force_lab[0].result
  )

  ssh_brute_force_query = replace(
    file("${path.module}/../detections/identity/ssh-brute-force.kql"),
    "let FailedAttemptThreshold = 5;",
    "let FailedAttemptThreshold = ${var.ssh_brute_force_failed_attempt_threshold};",
  )
}

check "ssh_brute_force_lab_needs_traffic_vms" {
  assert {
    condition     = !var.enable_ssh_brute_force_lab || var.create_traffic_test_vms
    error_message = "enable_ssh_brute_force_lab requires create_traffic_test_vms = true."
  }
}

resource "random_password" "ssh_brute_force_lab" {
  count   = local.ssh_brute_force_lab_enabled && var.ssh_brute_force_lab_password == null ? 1 : 0
  length  = 20
  special = false
}

resource "azurerm_monitor_data_collection_rule" "ssh_syslog" {
  count               = local.ssh_brute_force_lab_enabled ? 1 : 0
  name                = "${local.name_prefix}-dcr-ssh-syslog"
  resource_group_name = azurerm_resource_group.soc.name
  location            = azurerm_resource_group.soc.location
  tags                = local.common_tags

  destinations {
    log_analytics {
      name                  = "law"
      workspace_resource_id = azurerm_log_analytics_workspace.soc.id
    }
  }

  data_sources {
    syslog {
      name           = "authSyslog"
      streams        = ["Microsoft-Syslog"]
      facility_names = ["auth", "authpriv"]
      log_levels = [
        "Debug",
        "Info",
        "Notice",
        "Warning",
        "Error",
        "Critical",
        "Alert",
        "Emergency",
      ]
    }
  }

  data_flow {
    streams      = ["Microsoft-Syslog"]
    destinations = ["law"]
  }
}

resource "azurerm_virtual_machine_extension" "traffic_test_ama" {
  for_each = local.ssh_brute_force_lab_enabled ? {
    a = azurerm_linux_virtual_machine.traffic_test_a[0].id
    b = azurerm_linux_virtual_machine.traffic_test_b[0].id
  } : {}

  name                       = "AzureMonitorLinuxAgent"
  virtual_machine_id         = each.value
  publisher                  = "Microsoft.Azure.Monitor"
  type                       = "AzureMonitorLinuxAgent"
  type_handler_version       = "1.33"
  automatic_upgrade_enabled  = true
  auto_upgrade_minor_version = true
}

resource "azurerm_monitor_data_collection_rule_association" "traffic_test_syslog" {
  for_each = local.ssh_brute_force_lab_enabled ? {
    a = azurerm_linux_virtual_machine.traffic_test_a[0].id
    b = azurerm_linux_virtual_machine.traffic_test_b[0].id
  } : {}

  name                    = "${local.name_prefix}-dcr-ssh-${each.key}"
  target_resource_id      = each.value
  data_collection_rule_id = azurerm_monitor_data_collection_rule.ssh_syslog[0].id

  depends_on = [azurerm_virtual_machine_extension.traffic_test_ama]
}

resource "azurerm_sentinel_alert_rule_scheduled" "ssh_brute_force" {
  count                      = local.ssh_brute_force_lab_enabled ? 1 : 0
  name                       = "${local.name_prefix}-ssh-brute-force"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.soc.id
  display_name               = "SSH brute force (lab)"
  description                = "Detects repeated failed SSH authentication attempts from syslog on lab traffic-test VMs."
  severity                   = var.ssh_brute_force_alert_severity
  tactics                    = ["CredentialAccess"]
  techniques                 = ["T1110", "T1110.001"]
  query                      = local.ssh_brute_force_query
  query_frequency            = var.ssh_brute_force_query_frequency
  query_period               = var.ssh_brute_force_query_period
  trigger_operator           = "GreaterThan"
  trigger_threshold          = 0
  suppression_enabled        = true
  suppression_duration       = var.alert_suppression_duration
  enabled                    = true

  incident {
    create_incident_enabled = true

    grouping {
      enabled                 = true
      entity_matching_method  = "AllEntities"
      lookback_duration       = "PT1H"
      reopen_closed_incidents = false
    }
  }

  event_grouping {
    aggregation_method = "SingleAlert"
  }

  depends_on = [
    azurerm_sentinel_log_analytics_workspace_onboarding.soc,
    azurerm_monitor_data_collection_rule_association.traffic_test_syslog,
  ]
}

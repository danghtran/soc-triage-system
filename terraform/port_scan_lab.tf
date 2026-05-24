locals {
  port_scan_lab_enabled = var.create_minimal_sample_network && var.create_traffic_test_vms && var.enable_port_scan_lab

  attack_lab_attacker_enabled = local.ssh_brute_force_lab_enabled || local.port_scan_lab_enabled

  port_scan_query = replace(
    file("${path.module}/../detections/network/port-scan.kql"),
    "let DistinctPortThreshold = 15;",
    "let DistinctPortThreshold = ${var.port_scan_distinct_ports_threshold};",
  )
}

check "port_scan_lab_needs_traffic_vms" {
  assert {
    condition     = !var.enable_port_scan_lab || var.create_traffic_test_vms
    error_message = "enable_port_scan_lab requires create_traffic_test_vms = true."
  }
}

resource "azurerm_sentinel_alert_rule_scheduled" "port_scan" {
  count                      = local.port_scan_lab_enabled ? 1 : 0
  name                       = "${local.name_prefix}-port-scan"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.soc.id
  display_name               = "Port scan (lab)"
  description                = "Detects a source IP connecting to many destination ports on one host using VNet Traffic Analytics (NTANetAnalytics)."
  severity                   = var.port_scan_alert_severity
  tactics                    = ["Reconnaissance"]
  techniques                 = ["T1046"]
  query                      = local.port_scan_query
  query_frequency            = var.port_scan_query_frequency
  query_period               = var.port_scan_query_period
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
      lookback_duration       = "PT2H"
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

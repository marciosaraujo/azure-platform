resource "azurerm_log_analytics_workspace" "this" {
  name                = "log-${var.project}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  sku                 = "PerGB2018"
  retention_in_days   = 30
  daily_quota_gb      = 1
}

resource "azurerm_monitor_diagnostic_setting" "firewall" {
  name                           = "to-log-analytics"
  target_resource_id             = azurerm_firewall.this.id
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.this.id
  log_analytics_destination_type = "Dedicated"

  dynamic "enabled_log" {
    for_each = toset(["AZFWApplicationRule", "AZFWNatRule", "AZFWNetworkRule"])
    content {
      category = enabled_log.value
    }
  }
}

resource "azurerm_monitor_action_group" "email" {
  name                = "ag-${var.project}"
  resource_group_name = azurerm_resource_group.this.name
  short_name          = var.project

  email_receiver {
    name                    = "owner"
    email_address           = var.alert_email
    use_common_alert_schema = true
  }
}

# Fires on the first unhealthy VM, while the other zones still serve traffic.
resource "azurerm_monitor_metric_alert" "unhealthy_backend" {
  name                = "unhealthy-backend"
  resource_group_name = azurerm_resource_group.this.name
  scopes              = [azurerm_lb.web.id]
  description         = "At least one web instance is failing its load balancer health probe."
  severity            = 2
  frequency           = "PT1M"
  window_size         = "PT5M"

  criteria {
    metric_namespace = "Microsoft.Network/loadBalancers"
    metric_name      = "DipAvailability"
    aggregation      = "Average"
    operator         = "LessThan"
    threshold        = 95
  }

  action {
    action_group_id = azurerm_monitor_action_group.email.id
  }
}

resource "azurerm_consumption_budget_resource_group" "this" {
  name              = "budget-${var.project}"
  resource_group_id = azurerm_resource_group.this.id
  amount            = var.monthly_budget
  time_grain        = "Monthly"

  time_period {
    start_date = formatdate("YYYY-MM-01'T00:00:00Z'", plantimestamp())
  }

  dynamic "notification" {
    for_each = toset([50, 100])
    content {
      operator       = "GreaterThan"
      threshold      = notification.value
      contact_emails = [var.alert_email]
    }
  }

  lifecycle {
    ignore_changes = [time_period] # otherwise every new month would replace the budget
  }
}

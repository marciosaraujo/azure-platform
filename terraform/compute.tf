resource "azurerm_lb" "web" {
  name                = "lbi-${var.project}-web"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  sku                 = "Standard"

  frontend_ip_configuration {
    name                          = "web"
    subnet_id                     = azurerm_subnet.web.id
    private_ip_address_allocation = "Dynamic"
    zones                         = local.zones # zone-redundant: one IP that survives a zone loss
  }
}

resource "azurerm_lb_backend_address_pool" "web" {
  name            = "web"
  loadbalancer_id = azurerm_lb.web.id
}

resource "azurerm_lb_probe" "web" {
  name                = "healthz"
  loadbalancer_id     = azurerm_lb.web.id
  protocol            = "Http"
  port                = 8080
  request_path        = "/healthz"
  interval_in_seconds = 5
  probe_threshold     = 2
}

resource "azurerm_lb_rule" "web" {
  name                           = "http"
  loadbalancer_id                = azurerm_lb.web.id
  frontend_ip_configuration_name = "web"
  backend_address_pool_ids       = [azurerm_lb_backend_address_pool.web.id]
  probe_id                       = azurerm_lb_probe.web.id
  protocol                       = "Tcp"
  frontend_port                  = 80
  backend_port                   = 8080
  tcp_reset_enabled              = true
}

resource "azurerm_user_assigned_identity" "web" {
  name                = "id-${var.project}-web"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
}

locals {
  # JSON is valid YAML, so jsonencode avoids indentation bugs in cloud-init.
  # Nothing is installed at boot: a new VM must come up even if package mirrors are down.
  cloud_init = join("\n", ["#cloud-config", jsonencode({
    write_files = [
      { path = "/opt/web/app.py", permissions = "0644", content = file("${path.module}/../app/app.py") },
      { path = "/etc/systemd/system/web.service", permissions = "0644", content = <<-UNIT
        [Unit]
        Wants=network-online.target
        After=network-online.target

        [Service]
        Environment=AZURE_CLIENT_ID=${azurerm_user_assigned_identity.web.client_id}
        Environment=BLOB_HOST=${azurerm_storage_account.this.name}.blob.core.windows.net
        ExecStart=/usr/bin/python3 /opt/web/app.py
        Restart=always
        RestartSec=2
        DynamicUser=yes
        ProtectHome=yes

        [Install]
        WantedBy=multi-user.target
      UNIT
      },
    ]
    runcmd = [["systemctl", "daemon-reload"], ["systemctl", "enable", "--now", "web.service"]]
  })])
}

resource "azurerm_orchestrated_virtual_machine_scale_set" "web" {
  name                        = "vmss-${var.project}-web"
  resource_group_name         = azurerm_resource_group.this.name
  location                    = azurerm_resource_group.this.location
  sku_name                    = var.vm_size
  instances                   = 3
  zones                       = local.zones
  platform_fault_domain_count = 1

  # Best effort on purpose: strict balance would block scale-out while a zone is down.
  zone_balance = false

  upgrade_mode = "Rolling"

  rolling_upgrade_policy {
    max_batch_instance_percent              = 34 # one VM at a time with three instances
    max_unhealthy_instance_percent          = 34
    max_unhealthy_upgraded_instance_percent = 34
    pause_time_between_batches              = "PT30S"
  }

  automatic_instance_repair {
    enabled      = true
    action       = "Replace"
    grace_period = "PT10M"
  }

  os_profile {
    custom_data = base64encode(local.cloud_init)

    linux_configuration {
      admin_username                  = "azureuser"
      computer_name_prefix            = "web"
      disable_password_authentication = true

      admin_ssh_key {
        username   = "azureuser"
        public_key = var.ssh_public_key
      }
    }
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
  }

  network_interface {
    name    = "nic"
    primary = true

    ip_configuration {
      name                                   = "internal"
      primary                                = true
      subnet_id                              = azurerm_subnet.web.id
      load_balancer_backend_address_pool_ids = [azurerm_lb_backend_address_pool.web.id]
    }
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.web.id]
  }

  # Rolling upgrades and automatic repair read health from this extension, not from the load balancer.
  extension {
    name                               = "health"
    publisher                          = "Microsoft.ManagedServices"
    type                               = "ApplicationHealthLinux"
    type_handler_version               = "1.0"
    auto_upgrade_minor_version_enabled = true
    settings                           = jsonencode({ protocol = "http", port = 8080, requestPath = "/healthz" })
  }

  lifecycle {
    ignore_changes = [instances] # owned by autoscale
  }

  # VMs must not boot before their route, NSG and probe exist.
  depends_on = [
    azurerm_lb_rule.web,
    azurerm_route.default_via_firewall,
    azurerm_subnet_route_table_association.web,
    azurerm_subnet_network_security_group_association.web,
    azurerm_network_security_rule.web_in,
  ]
}

resource "azurerm_monitor_autoscale_setting" "web" {
  name                = "autoscale-${var.project}-web"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  target_resource_id  = azurerm_orchestrated_virtual_machine_scale_set.web.id

  profile {
    name = "cpu"

    capacity {
      default = 3
      minimum = 3 # one per zone
      maximum = 5 # 10 vCPUs
    }

    dynamic "rule" {
      for_each = {
        out = { operator = "GreaterThan", threshold = 70, direction = "Increase", window = "PT5M" }
        in  = { operator = "LessThan", threshold = 25, direction = "Decrease", window = "PT10M" }
      }

      content {
        metric_trigger {
          metric_name        = "Percentage CPU"
          metric_resource_id = azurerm_orchestrated_virtual_machine_scale_set.web.id
          time_grain         = "PT1M"
          statistic          = "Average"
          time_window        = rule.value.window
          time_aggregation   = "Average"
          operator           = rule.value.operator
          threshold          = rule.value.threshold
        }

        scale_action {
          direction = rule.value.direction
          type      = "ChangeCount"
          value     = "1"
          cooldown  = "PT5M"
        }
      }
    }
  }
}

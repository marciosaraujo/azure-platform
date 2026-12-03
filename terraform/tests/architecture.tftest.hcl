# Checks design decisions without an Azure account: terraform test
mock_provider "azurerm" {}

variables {
  allowed_cidrs  = ["203.0.113.10/32"]
  alert_email    = "ops@example.com"
  ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJSRRZvOS9Vp2BG0E9yIgRMNGLKRLaBgkBcHzjzQCvYD test"
}

run "survives_a_zone_loss" {
  command = plan

  assert {
    condition     = length(azurerm_orchestrated_virtual_machine_scale_set.web.zones) == 3 && azurerm_monitor_autoscale_setting.web.profile[0].capacity[0].minimum == 3
    error_message = "The web tier needs at least one VM in each of three zones."
  }

  assert {
    condition     = length(azurerm_firewall.this.zones) == 3 && alltrue([for ip in azurerm_public_ip.firewall : length(ip.zones) == 3])
    error_message = "The firewall and its public IPs must span three zones."
  }

  assert {
    condition     = length(azurerm_lb.web.frontend_ip_configuration[0].zones) == 3
    error_message = "The load balancer frontend must be zone-redundant."
  }

  assert {
    condition     = azurerm_storage_account.this.account_replication_type == "ZRS"
    error_message = "State must be replicated across zones."
  }
}

run "traffic_only_goes_through_the_hub" {
  command = plan

  assert {
    condition     = azurerm_route.default_via_firewall.address_prefix == "0.0.0.0/0" && azurerm_route.default_via_firewall.next_hop_type == "VirtualAppliance"
    error_message = "The spoke's default route must point to the firewall."
  }

  assert {
    condition     = length(azurerm_orchestrated_virtual_machine_scale_set.web.network_interface[0].ip_configuration[0].public_ip_address) == 0
    error_message = "VMs must not have public IPs."
  }

  assert {
    condition     = !azurerm_subnet.web.default_outbound_access_enabled
    error_message = "The web subnet must not have default outbound access."
  }

  assert {
    condition     = azurerm_network_security_rule.web_in["deny-all"].access == "Deny" && azurerm_network_security_rule.web_in["allow-firewall"].source_address_prefix == azurerm_subnet.firewall.address_prefixes[0]
    error_message = "Only the firewall subnet and the health probe may reach the web subnet."
  }
}

run "storage_is_private_and_keyless" {
  command = plan

  assert {
    condition     = azurerm_storage_account.this.public_network_access == "Disabled" && !azurerm_storage_account.this.shared_access_key_enabled
    error_message = "Storage must be reachable only through the private endpoint, with Entra ID."
  }
}

run "rejects_open_access" {
  command = plan

  variables {
    allowed_cidrs = ["0.0.0.0/0"]
  }

  expect_failures = [var.allowed_cidrs]
}

run "rejects_invalid_cidr" {
  command = plan

  variables {
    allowed_cidrs = ["203.0.113.10"]
  }

  expect_failures = [var.allowed_cidrs]
}

resource "azurerm_public_ip" "firewall" {
  for_each = toset(["data", "management"])

  name                = "pip-${var.project}-firewall-${each.key}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = local.zones
}

resource "azurerm_firewall_policy" "this" {
  name                = "afwp-${var.project}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  sku                 = "Basic"
}

resource "azurerm_firewall" "this" {
  name                = "afw-${var.project}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  sku_name            = "AZFW_VNet"
  sku_tier            = "Basic"
  firewall_policy_id  = azurerm_firewall_policy.this.id
  zones               = local.zones

  ip_configuration {
    name                 = "data"
    subnet_id            = azurerm_subnet.firewall.id
    public_ip_address_id = azurerm_public_ip.firewall["data"].id
  }

  management_ip_configuration {
    name                 = "management"
    subnet_id            = azurerm_subnet.firewall_management.id
    public_ip_address_id = azurerm_public_ip.firewall["management"].id
  }
}

resource "azurerm_firewall_policy_rule_collection_group" "this" {
  name               = "web"
  firewall_policy_id = azurerm_firewall_policy.this.id
  priority           = 100

  # Inbound goes firewall -> internal load balancer. A public load balancer would break here:
  # replies would follow the default route to the firewall, which never saw the request.
  nat_rule_collection {
    name     = "inbound"
    priority = 100
    action   = "Dnat"

    rule {
      name                = "http-to-load-balancer"
      protocols           = ["TCP"]
      source_addresses    = var.allowed_cidrs
      destination_address = azurerm_public_ip.firewall["data"].ip_address
      destination_ports   = ["80"]
      translated_address  = azurerm_lb.web.frontend_ip_configuration[0].private_ip_address
      translated_port     = "80"
    }
  }

  # Outbound is an allowlist: anything not listed is dropped and logged.
  application_rule_collection {
    name     = "outbound"
    priority = 200
    action   = "Allow"

    rule {
      name              = "ubuntu-updates"
      source_addresses  = [local.web_cidr]
      destination_fqdns = ["azure.archive.ubuntu.com", "archive.ubuntu.com", "security.ubuntu.com"]

      protocols {
        type = "Http"
        port = 80
      }
    }
  }
}

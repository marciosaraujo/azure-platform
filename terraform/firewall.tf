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

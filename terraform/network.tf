locals {
  zones = ["1", "2", "3"]

  hub_cidr   = "10.0.0.0/22"
  spoke_cidr = "10.1.0.0/22"

  firewall_cidr            = cidrsubnet(local.hub_cidr, 4, 0) # /26, the minimum Azure accepts
  firewall_management_cidr = cidrsubnet(local.hub_cidr, 4, 1)
  web_cidr                 = cidrsubnet(local.spoke_cidr, 2, 0)
  private_endpoint_cidr    = cidrsubnet(local.spoke_cidr, 2, 1)
}

# One resource group keeps the lab easy to budget and destroy. In a company, the hub and
# each spoke would sit in separate subscriptions with separate owners.
resource "azurerm_resource_group" "this" {
  name     = "rg-${var.project}"
  location = var.location
}

# --- Hub ---

resource "azurerm_virtual_network" "hub" {
  name                = "vnet-${var.project}-hub"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  address_space       = [local.hub_cidr]
}

resource "azurerm_subnet" "firewall" {
  name                 = "AzureFirewallSubnet" # fixed by Azure
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.hub.name
  address_prefixes     = [local.firewall_cidr]
}

resource "azurerm_subnet" "firewall_management" {
  name                 = "AzureFirewallManagementSubnet" # fixed by Azure, required by the Basic tier
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.hub.name
  address_prefixes     = [local.firewall_management_cidr]
}

# --- Spoke ---

resource "azurerm_virtual_network" "spoke" {
  name                = "vnet-${var.project}-web"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  address_space       = [local.spoke_cidr]
}

resource "azurerm_subnet" "web" {
  name                            = "snet-web"
  resource_group_name             = azurerm_resource_group.this.name
  virtual_network_name            = azurerm_virtual_network.spoke.name
  address_prefixes                = [local.web_cidr]
  default_outbound_access_enabled = false
}

resource "azurerm_subnet" "private_endpoint" {
  name                              = "snet-private-endpoints"
  resource_group_name               = azurerm_resource_group.this.name
  virtual_network_name              = azurerm_virtual_network.spoke.name
  address_prefixes                  = [local.private_endpoint_cidr]
  default_outbound_access_enabled   = false
  private_endpoint_network_policies = "NetworkSecurityGroupEnabled" # without this, NSG rules skip the endpoint
}

resource "azurerm_virtual_network_peering" "hub_to_spoke" {
  name                      = "hub-to-web"
  resource_group_name       = azurerm_resource_group.this.name
  virtual_network_name      = azurerm_virtual_network.hub.name
  remote_virtual_network_id = azurerm_virtual_network.spoke.id
}

resource "azurerm_virtual_network_peering" "spoke_to_hub" {
  name                      = "web-to-hub"
  resource_group_name       = azurerm_resource_group.this.name
  virtual_network_name      = azurerm_virtual_network.spoke.name
  remote_virtual_network_id = azurerm_virtual_network.hub.id
  allow_forwarded_traffic   = true
}

resource "azurerm_route_table" "web" {
  name                          = "rt-${var.project}-web"
  resource_group_name           = azurerm_resource_group.this.name
  location                      = azurerm_resource_group.this.location
  bgp_route_propagation_enabled = false
}

resource "azurerm_route" "default_via_firewall" {
  name                   = "default-via-firewall"
  resource_group_name    = azurerm_resource_group.this.name
  route_table_name       = azurerm_route_table.web.name
  address_prefix         = "0.0.0.0/0"
  next_hop_type          = "VirtualAppliance"
  next_hop_in_ip_address = azurerm_firewall.this.ip_configuration[0].private_ip_address
}

resource "azurerm_subnet_route_table_association" "web" {
  subnet_id      = azurerm_subnet.web.id
  route_table_id = azurerm_route_table.web.id
}

resource "azurerm_network_security_group" "web" {
  name                = "nsg-${var.project}-web"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
}

# Nobody reaches the app by default. The lab that publishes it adds its own rule here:
# https://github.com/marciosaraujo/azure-app-gateway
resource "azurerm_network_security_rule" "web_in" {
  for_each = {
    allow-health-probe = { priority = 110, access = "Allow", protocol = "Tcp", source = "AzureLoadBalancer", port = "8080" }
    deny-all           = { priority = 4096, access = "Deny", protocol = "*", source = "*", port = "*" }
  }

  name                        = each.key
  resource_group_name         = azurerm_resource_group.this.name
  network_security_group_name = azurerm_network_security_group.web.name
  direction                   = "Inbound"
  priority                    = each.value.priority
  access                      = each.value.access
  protocol                    = each.value.protocol
  source_address_prefix       = each.value.source
  source_port_range           = "*"
  destination_address_prefix  = "*"
  destination_port_range      = each.value.port
}

resource "azurerm_subnet_network_security_group_association" "web" {
  subnet_id                 = azurerm_subnet.web.id
  network_security_group_id = azurerm_network_security_group.web.id
}

resource "azurerm_network_security_group" "private_endpoint" {
  name                = "nsg-${var.project}-private-endpoints"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
}

resource "azurerm_network_security_rule" "private_endpoint_in" {
  for_each = {
    allow-web = { priority = 100, access = "Allow", protocol = "Tcp", source = local.web_cidr, port = "443" }
    deny-all  = { priority = 4096, access = "Deny", protocol = "*", source = "*", port = "*" }
  }

  name                        = each.key
  resource_group_name         = azurerm_resource_group.this.name
  network_security_group_name = azurerm_network_security_group.private_endpoint.name
  direction                   = "Inbound"
  priority                    = each.value.priority
  access                      = each.value.access
  protocol                    = each.value.protocol
  source_address_prefix       = each.value.source
  source_port_range           = "*"
  destination_address_prefix  = "*"
  destination_port_range      = each.value.port
}

resource "azurerm_subnet_network_security_group_association" "private_endpoint" {
  subnet_id                 = azurerm_subnet.private_endpoint.id
  network_security_group_id = azurerm_network_security_group.private_endpoint.id
}

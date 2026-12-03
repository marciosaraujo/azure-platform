output "url" {
  description = "Public entry point, on the hub firewall."
  value       = "http://${azurerm_public_ip.firewall["data"].ip_address}"
}

output "resource_group" {
  value = azurerm_resource_group.this.name
}

output "scale_set" {
  value = azurerm_orchestrated_virtual_machine_scale_set.web.name
}

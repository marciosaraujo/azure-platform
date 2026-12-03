terraform {
  required_version = "~> 1.17"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.15"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
  }

  # Settings come from backend.hcl (see README), so nothing here is tied to one account.
  backend "azurerm" {}
}

provider "azurerm" {
  # The storage account has shared keys disabled, so the provider must use Entra ID too.
  storage_use_azuread = true

  features {}
}

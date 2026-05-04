terraform {
  required_version = ">= 1.6.0"

  required_providers {
    azurerm = {
      source = "hashicorp/azurerm"
      # 4.17+ supports virtual network flow logs via target_resource_id (NSG flow logs blocked for new resources).
      version = "~> 4.17"
    }
    azapi = {
      source  = "azure/azapi"
      version = "~> 2.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.0"
    }
  }
}

provider "azurerm" {
  features {}
  # Subscription is taken from ARM_SUBSCRIPTION_ID or the Azure CLI default (azurerm 4.x).
}

provider "azapi" {}

provider "azuread" {}

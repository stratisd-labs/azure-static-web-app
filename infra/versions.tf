terraform {
  required_version = ">= 1.7"

  # Configured at init time by scripts/provision.sh. The state is read and written with
  # Entra ID sign-in: shared-key access is off on the state account
  backend "azurerm" {
    use_azuread_auth = true
  }

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

provider "azurerm" {
  features {}
  # The identity GitHub Actions uses only has access to this project's resource groups, so
  # the provider can't register resource providers. create-service-principal.sh does it
  resource_provider_registrations = "none"
  subscription_id                 = var.subscription_id
}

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
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 4.52"
    }
  }
}

provider "azurerm" {
  features {}
  # The identity GitHub Actions uses only has access to this project's resource groups, so
  # the provider can't register resource providers. setup.sh does it
  resource_provider_registrations = "none"
  subscription_id                 = var.subscription_id
}

# Only used when cloudflare_dns is on, see infra/cloudflare.tf. The provider insists on a token
# even when no resource uses it, so with no token it gets a placeholder that is never sent
# anywhere: with cloudflare_dns off, Terraform makes no Cloudflare call
provider "cloudflare" {
  api_token = var.cloudflare_api_token != "" ? var.cloudflare_api_token : "0000000000000000000000000000000000000000"
}

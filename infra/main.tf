locals {
  tags = merge({
    project     = var.project
    environment = var.environment
    managed_by  = "terraform"
  }, var.owner != "" ? { owner = var.owner } : {}, var.tags)
}

# The scripts create the resource group (and keep its tags), so the identity that runs
# Terraform only needs access to this group
data "azurerm_resource_group" "main" {
  name = "rg-${var.project}-${var.environment}-${var.location_short}"
}

# Projects made from an earlier version of the template had Terraform create the resource
# group. This forgets it in the state without deleting it. It does nothing on a new project
removed {
  from = azurerm_resource_group.main

  lifecycle {
    destroy = false
  }
}

resource "azurerm_static_web_app" "main" {
  name                = "stapp-${var.project}-${var.environment}-${var.location_short}"
  resource_group_name = data.azurerm_resource_group.main.name
  location            = data.azurerm_resource_group.main.location
  sku_tier            = var.sku_tier
  sku_size            = var.sku_tier
  tags                = local.tags
}

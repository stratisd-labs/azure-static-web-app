locals {
  # Same tag keys as the Vercel template: app, domain, environment, region, managedby, hosted and owner
  tags = merge({
    app         = var.project
    domain      = var.domain
    environment = var.environment
    region      = var.location_short
    hosted      = "azure"
  }, var.managedby != "" ? { managedby = var.managedby } : {}, var.owner != "" ? { owner = var.owner } : {}, var.tags)
}

# The scripts create the resource group (and keep its tags), so the identity that runs
# Terraform only needs access to this group
data "azurerm_resource_group" "main" {
  name = "rg-${var.project}-${var.domain}-${var.environment}-${var.location_short}"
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
  name                = "stapp-${var.project}-${var.domain}-${var.environment}-${var.location_short}"
  resource_group_name = data.azurerm_resource_group.main.name
  location            = data.azurerm_resource_group.main.location
  sku_tier            = var.sku_tier
  sku_size            = var.sku_tier
  tags                = local.tags
}

# Optional custom domain. It needs no role beyond Contributor on the resource group. The DNS
# record is created outside Azure, see the custom_domain_dns_records output
resource "azurerm_static_web_app_custom_domain" "main" {
  count = var.custom_domain != "" ? 1 : 0

  static_web_app_id = azurerm_static_web_app.main.id
  domain_name       = var.custom_domain
  validation_type   = var.custom_domain_validation

  # With the optional Cloudflare record on, the CNAME is in place before Azure checks it
  depends_on = [cloudflare_record.custom_domain]
}

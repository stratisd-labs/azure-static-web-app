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

# Optional redirect domains: each is added to the app as a custom domain. Azure redirects every
# domain of the app to the one marked as its default domain with a 301, keeping the path and
# query string. Azure's API and CLI have no way to set the default, so that is one step in the
# portal after the first apply, see the README
locals {
  redirect_domains = { for d in var.redirect_domains : d.domain => d }

  # How Azure checks that each domain is ours: a TXT token for an apex domain (two labels), CNAME
  # delegation for a subdomain, the same split as custom_domain_validation for the main domain
  redirect_domain_apex = { for domain in keys(local.redirect_domains) : domain => length(split(".", domain)) <= 2 }

  # Free allows 2 custom domains per app, Standard 5. One is custom_domain
  redirect_domain_limit = var.sku_tier == "Free" ? 1 : 4
}

resource "azurerm_static_web_app_custom_domain" "redirect" {
  for_each = local.redirect_domains

  static_web_app_id = azurerm_static_web_app.main.id
  domain_name       = each.key
  validation_type   = local.redirect_domain_apex[each.key] ? "dns-txt-token" : "cname-delegation"

  # With the optional Cloudflare record on, the CNAME is in place before Azure checks it
  depends_on = [cloudflare_record.redirect_domain, azurerm_static_web_app_custom_domain.main]

  lifecycle {
    precondition {
      condition     = var.custom_domain != ""
      error_message = "redirect_domains is set but custom_domain is empty: a redirect domain needs a main domain to redirect to. Set custom_domain in infra/variables.tf, or empty redirect_domains."
    }

    precondition {
      condition     = each.key != var.custom_domain
      error_message = "${each.key} is both custom_domain and a redirect domain. Remove it from redirect_domains."
    }

    precondition {
      condition     = length(local.redirect_domains) <= local.redirect_domain_limit
      error_message = "The ${var.sku_tier} plan allows at most ${local.redirect_domain_limit} redirect domain(s) (${local.redirect_domain_limit + 1} custom domains in all, with custom_domain), and redirect_domains lists ${length(local.redirect_domains)}. Remove some, or ${var.sku_tier == "Free" ? "set sku_tier to Standard (at most 4)" : "use a second app"}."
    }
  }
}

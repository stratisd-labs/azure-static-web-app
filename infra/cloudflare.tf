# Optional: the site's DNS records in Cloudflare. Off by default (cloudflare_dns = false): then
# nothing here exists, no Cloudflare token is needed and the records are created by hand, see
# the custom_domain_dns_records output and the Show DNS records task.
#
# Terraform manages only the records the site needs, never the rest of the zone. They are DNS
# only (not proxied). A record with the same name and type that already exists is taken over on
# the first apply (allow_overwrite), not duplicated.
#
# The records are the ones in custom_domain_dns_records. With cname-delegation (a subdomain) the
# CNAME is created before the custom domain, because Azure checks it when the domain is added.
# With dns-txt-token (an apex domain) the TXT token only exists once the domain does, so the
# domain comes first and the TXT record follows. Cloudflare serves a CNAME at the apex as the
# ALIAS the output lists (CNAME flattening)
locals {
  # The zone is the last two labels of the domain. Domains under a multi-part suffix such as
  # example.co.uk are not supported
  domain_labels   = split(".", var.custom_domain)
  cloudflare_zone = join(".", slice(local.domain_labels, max(length(local.domain_labels) - 2, 0), length(local.domain_labels)))
}

data "cloudflare_zones" "main" {
  count = var.cloudflare_dns ? 1 : 0

  filter {
    name = local.cloudflare_zone
  }

  lifecycle {
    precondition {
      condition     = var.custom_domain != ""
      error_message = "cloudflare_dns is on but custom_domain is empty. Set custom_domain in infra/variables.tf, or turn cloudflare_dns off."
    }

    precondition {
      condition     = var.cloudflare_api_token != ""
      error_message = "cloudflare_dns is on but there is no Cloudflare API token. Set CLOUDFLARE_API_TOKEN in .env (and run setup.sh to store it in GitHub), or turn cloudflare_dns off."
    }

    postcondition {
      condition     = length(self.zones) == 1
      error_message = "The Cloudflare zone ${local.cloudflare_zone} was not found, or the token cannot see it. Check the zone name (domains under a suffix such as .co.uk are not supported) and that the token has Zone Read and DNS Edit on that zone."
    }
  }
}

# The record that points the domain at the Static Web App: a CNAME for a subdomain, and for an
# apex domain the ALIAS of the output (a flattened CNAME in Cloudflare)
resource "cloudflare_record" "custom_domain" {
  count = var.cloudflare_dns ? 1 : 0

  zone_id         = data.cloudflare_zones.main[0].zones[0].id
  name            = var.custom_domain
  type            = "CNAME"
  content         = azurerm_static_web_app.main.default_host_name
  proxied         = false
  ttl             = 1
  allow_overwrite = true
}

# The ownership token, only for dns-txt-token
resource "cloudflare_record" "custom_domain_token" {
  count = var.cloudflare_dns && var.custom_domain_validation == "dns-txt-token" ? 1 : 0

  zone_id         = data.cloudflare_zones.main[0].zones[0].id
  name            = var.custom_domain
  type            = "TXT"
  content         = azurerm_static_web_app_custom_domain.main[0].validation_token
  proxied         = false
  ttl             = 1
  allow_overwrite = true
}

# Redirect domains with cloudflare_dns on: the same records as for the main domain, in the zone of
# each domain (the last two labels), looked up once per zone. Only these records are managed. A
# subdomain gets the CNAME before the domain is added, because Azure checks it then. An apex
# domain gets the CNAME (flattened by Cloudflare) and, once the domain exists, the TXT token
locals {
  redirect_cloudflare_domains = { for domain, d in local.redirect_domains : domain => d if d.cloudflare_dns }
  redirect_cloudflare_zone = {
    for domain in keys(local.redirect_cloudflare_domains) :
    domain => join(".", slice(split(".", domain), max(length(split(".", domain)) - 2, 0), length(split(".", domain))))
  }
  redirect_cloudflare_zones = toset(values(local.redirect_cloudflare_zone))
  redirect_cloudflare_apex_domains = {
    for domain, d in local.redirect_cloudflare_domains : domain => d if local.redirect_domain_apex[domain]
  }
}

data "cloudflare_zones" "redirect" {
  for_each = local.redirect_cloudflare_zones

  filter {
    name = each.key
  }

  lifecycle {
    precondition {
      condition     = var.cloudflare_api_token != ""
      error_message = "A redirect domain has cloudflare_dns on but there is no Cloudflare API token. Set CLOUDFLARE_API_TOKEN in .env (and run setup.sh to store it in GitHub), or turn cloudflare_dns off for it."
    }

    postcondition {
      condition     = length(self.zones) == 1
      error_message = "The Cloudflare zone ${each.key} of a redirect domain was not found, or the token cannot see it. Check the zone name (domains under a suffix such as .co.uk are not supported) and that the token has Zone Read and DNS Edit on that zone."
    }
  }
}

resource "cloudflare_record" "redirect_domain" {
  for_each = local.redirect_cloudflare_domains

  zone_id         = data.cloudflare_zones.redirect[local.redirect_cloudflare_zone[each.key]].zones[0].id
  name            = each.key
  type            = "CNAME"
  content         = azurerm_static_web_app.main.default_host_name
  proxied         = false
  ttl             = 1
  allow_overwrite = true
}

# The ownership token, only for an apex domain (dns-txt-token)
resource "cloudflare_record" "redirect_domain_token" {
  for_each = local.redirect_cloudflare_apex_domains

  zone_id         = data.cloudflare_zones.redirect[local.redirect_cloudflare_zone[each.key]].zones[0].id
  name            = each.key
  type            = "TXT"
  content         = azurerm_static_web_app_custom_domain.redirect[each.key].validation_token
  proxied         = false
  ttl             = 1
  allow_overwrite = true
}

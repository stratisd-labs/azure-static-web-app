# Plans the optional redirect domains with mocked providers: nothing here reaches Cloudflare or
# Azure (the runs that check record values apply against the mocks, because the host name and the
# validation token are only known after an apply). Run with `terraform -chdir=infra test` after
# `terraform init -backend=false`

mock_provider "azurerm" {
  mock_data "azurerm_resource_group" {
    defaults = {
      location = "westeurope"
    }
  }

  mock_resource "azurerm_static_web_app" {
    defaults = {
      id                = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.Web/staticSites/stapp-test"
      default_host_name = "happy-sea-0123.azurestaticapps.net"
    }
  }

  mock_resource "azurerm_static_web_app_custom_domain" {
    defaults = {
      validation_token = "token-123"
    }
  }
}

mock_provider "cloudflare" {
  mock_data "cloudflare_zones" {
    defaults = {
      zones = [{ id = "zone-1", name = "example.com" }]
    }
  }
}

# Standard unless a run says otherwise: the Free plan allows only 1 redirect domain
variables {
  subscription_id = "00000000-0000-0000-0000-000000000000"
  custom_domain   = "www.example.com"
  sku_tier        = "Standard"
}

run "no_redirect_domains_adds_nothing" {
  command = apply

  assert {
    condition     = length(azurerm_static_web_app_custom_domain.redirect) == 0
    error_message = "With no redirect domains there must be no redirect custom domain."
  }

  assert {
    condition     = length(cloudflare_record.redirect_domain) == 0 && length(cloudflare_record.redirect_domain_token) == 0 && length(data.cloudflare_zones.redirect) == 0
    error_message = "With no redirect domains there must be no Cloudflare record and no zone lookup."
  }

  assert {
    condition     = length(nonsensitive(output.redirect_domain_dns_records)) == 0
    error_message = "With no redirect domains the output is empty."
  }

  assert {
    condition     = length(azurerm_static_web_app_custom_domain.main) == 1 && azurerm_static_web_app_custom_domain.main[0].validation_type == "cname-delegation"
    error_message = "The main domain is unchanged: one custom domain with its own validation setting."
  }
}

run "a_subdomain_is_validated_by_cname_and_an_apex_domain_by_txt" {
  command = apply

  variables {
    redirect_domains = [{ domain = "old.example.net" }, { domain = "example.org" }]
  }

  assert {
    condition = (
      azurerm_static_web_app_custom_domain.redirect["old.example.net"].validation_type == "cname-delegation" &&
      azurerm_static_web_app_custom_domain.redirect["example.org"].validation_type == "dns-txt-token"
    )
    error_message = "The validation follows from the domain: a TXT token for an apex domain, CNAME delegation for a subdomain."
  }

  assert {
    condition     = length(azurerm_static_web_app_custom_domain.redirect) == 2
    error_message = "One custom domain per redirect domain."
  }
}

run "the_cloudflare_flag_is_off_by_default" {
  command = apply

  variables {
    redirect_domains = [{ domain = "old.example.net" }]
  }

  assert {
    condition     = length(cloudflare_record.redirect_domain) == 0 && length(data.cloudflare_zones.redirect) == 0
    error_message = "A redirect domain without the flag has no Cloudflare record and no zone lookup."
  }
}

run "a_subdomain_in_cloudflare_gets_a_cname_in_its_own_zone" {
  command = apply

  variables {
    redirect_domains     = [{ domain = "old.example.net", cloudflare_dns = true }]
    cloudflare_api_token = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  assert {
    condition     = length(data.cloudflare_zones.redirect) == 1 && contains(keys(data.cloudflare_zones.redirect), "example.net")
    error_message = "The zone is the last two labels of the redirect domain, not the main domain's."
  }

  assert {
    condition = (
      cloudflare_record.redirect_domain["old.example.net"].type == "CNAME" &&
      cloudflare_record.redirect_domain["old.example.net"].name == "old.example.net" &&
      cloudflare_record.redirect_domain["old.example.net"].content == "happy-sea-0123.azurestaticapps.net" &&
      cloudflare_record.redirect_domain["old.example.net"].zone_id == "zone-1" &&
      cloudflare_record.redirect_domain["old.example.net"].proxied == false &&
      cloudflare_record.redirect_domain["old.example.net"].allow_overwrite == true
    )
    error_message = "A subdomain in Cloudflare needs one CNAME to the app's host name, DNS only."
  }

  assert {
    condition     = length(cloudflare_record.redirect_domain_token) == 0
    error_message = "A subdomain has no ownership token record."
  }

  assert {
    condition     = length(cloudflare_record.custom_domain) == 0
    error_message = "A redirect domain's flag does not turn on the main domain's records."
  }

  assert {
    condition     = length(nonsensitive(output.redirect_domain_dns_records)) == 0
    error_message = "A domain in Cloudflare lists nothing to create by hand."
  }
}

run "an_apex_domain_in_cloudflare_gets_the_cname_and_the_txt_token" {
  command = apply

  variables {
    redirect_domains     = [{ domain = "example.net", cloudflare_dns = true }]
    cloudflare_api_token = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  assert {
    condition = (
      cloudflare_record.redirect_domain["example.net"].type == "CNAME" &&
      cloudflare_record.redirect_domain_token["example.net"].type == "TXT" &&
      cloudflare_record.redirect_domain_token["example.net"].content == "token-123" &&
      cloudflare_record.redirect_domain_token["example.net"].name == "example.net"
    )
    error_message = "An apex domain in Cloudflare gets the CNAME (flattened) and the TXT ownership token."
  }
}

run "a_domain_outside_cloudflare_is_listed_by_hand" {
  command = apply

  variables {
    redirect_domains = [{ domain = "old.example.net" }, { domain = "example.org" }]
  }

  assert {
    condition     = length(cloudflare_record.redirect_domain) == 0 && length(cloudflare_record.redirect_domain_token) == 0 && length(data.cloudflare_zones.redirect) == 0
    error_message = "Domains outside Cloudflare have no Cloudflare record."
  }

  assert {
    condition = (
      contains([for r in nonsensitive(output.redirect_domain_dns_records) : "${r.type} ${r.name} ${r.value}"], "CNAME old.example.net happy-sea-0123.azurestaticapps.net") &&
      contains([for r in nonsensitive(output.redirect_domain_dns_records) : "${r.type} ${r.name} ${r.value}"], "TXT example.org token-123") &&
      contains([for r in nonsensitive(output.redirect_domain_dns_records) : "${r.type} ${r.name} ${r.value}"], "ALIAS (also called ANAME) example.org happy-sea-0123.azurestaticapps.net")
    )
    error_message = "A subdomain lists a CNAME to the app's host name, an apex domain the TXT token and the alias."
  }
}

run "a_mix_of_both" {
  command = apply

  variables {
    redirect_domains = [
      { domain = "old.example.net", cloudflare_dns = true },
      { domain = "stratis.example.org" },
    ]
    cloudflare_api_token = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  assert {
    condition     = keys(cloudflare_record.redirect_domain) == ["old.example.net"]
    error_message = "Only the flagged domain has a Cloudflare record."
  }

  assert {
    condition = (
      contains([for r in nonsensitive(output.redirect_domain_dns_records) : "${r.type} ${r.name}"], "CNAME stratis.example.org") &&
      !contains([for r in nonsensitive(output.redirect_domain_dns_records) : r.name], "old.example.net")
    )
    error_message = "Only the unflagged domain is listed by hand."
  }
}

run "two_domains_in_one_zone_look_it_up_once" {
  command = apply

  variables {
    redirect_domains = [
      { domain = "a.example.net", cloudflare_dns = true },
      { domain = "b.example.net", cloudflare_dns = true },
    ]
    cloudflare_api_token = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  assert {
    condition     = length(data.cloudflare_zones.redirect) == 1 && length(cloudflare_record.redirect_domain) == 2
    error_message = "Two flagged domains in one zone share one lookup and get one record each."
  }
}

# The plan limits: Free allows 2 custom domains per app (custom_domain and 1 redirect domain),
# Standard 5 (custom_domain and 4)
run "the_limits_are_one_redirect_domain_on_free_and_four_on_standard" {
  command = plan

  variables {
    sku_tier = "Free"
  }

  assert {
    condition     = local.redirect_domain_limit == 1
    error_message = "The Free plan allows 1 redirect domain."
  }
}

run "standard_limit_is_four" {
  command = plan

  variables {
    sku_tier = "Standard"
  }

  assert {
    condition     = local.redirect_domain_limit == 4
    error_message = "The Standard plan allows 4 redirect domains."
  }
}

run "free_with_one_redirect_domain_passes" {
  command = plan

  variables {
    sku_tier         = "Free"
    redirect_domains = [{ domain = "old.example.net" }]
  }
}

run "free_with_two_redirect_domains_stops" {
  command = plan

  variables {
    sku_tier         = "Free"
    redirect_domains = [{ domain = "a.example.net" }, { domain = "b.example.net" }]
  }

  expect_failures = [azurerm_static_web_app_custom_domain.redirect]
}

run "standard_with_four_redirect_domains_passes" {
  command = plan

  variables {
    sku_tier = "Standard"
    redirect_domains = [
      { domain = "a.example.net" },
      { domain = "b.example.net" },
      { domain = "c.example.net" },
      { domain = "d.example.net" },
    ]
  }
}

run "standard_with_five_redirect_domains_stops" {
  command = plan

  variables {
    sku_tier = "Standard"
    redirect_domains = [
      { domain = "a.example.net" },
      { domain = "b.example.net" },
      { domain = "c.example.net" },
      { domain = "d.example.net" },
      { domain = "e.example.net" },
    ]
  }

  expect_failures = [azurerm_static_web_app_custom_domain.redirect]
}

run "stops_without_a_main_domain" {
  command = plan

  variables {
    custom_domain    = ""
    redirect_domains = [{ domain = "old.example.net" }]
  }

  expect_failures = [azurerm_static_web_app_custom_domain.redirect]
}

run "stops_when_a_redirect_domain_is_the_main_domain" {
  command = plan

  variables {
    redirect_domains = [{ domain = "www.example.com" }]
  }

  expect_failures = [azurerm_static_web_app_custom_domain.redirect]
}

run "stops_when_a_flagged_domain_has_no_token" {
  command = plan

  variables {
    redirect_domains = [{ domain = "old.example.net", cloudflare_dns = true }]
  }

  expect_failures = [data.cloudflare_zones.redirect]
}

run "stops_when_a_domain_is_listed_twice" {
  command = plan

  variables {
    redirect_domains = [{ domain = "old.example.net" }, { domain = "old.example.net" }]
  }

  expect_failures = [var.redirect_domains]
}

run "stops_when_a_domain_is_not_a_domain" {
  command = plan

  variables {
    redirect_domains = [{ domain = "https://old.example.net/" }]
  }

  expect_failures = [var.redirect_domains]
}

# Plans the optional Cloudflare records with mocked providers: nothing here reaches Cloudflare
# or Azure (the runs that check record values apply against the mocks, because the host name
# is only known after an apply). Run with `terraform -chdir=infra test` after `terraform init -backend=false`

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

variables {
  subscription_id = "00000000-0000-0000-0000-000000000000"
}

run "off_by_default_has_no_cloudflare_resources" {
  command = plan

  variables {
    custom_domain = "www.example.com"
  }

  assert {
    condition     = length(cloudflare_record.custom_domain) == 0 && length(cloudflare_record.custom_domain_token) == 0
    error_message = "With cloudflare_dns off there must be no Cloudflare record."
  }

  assert {
    condition     = length(data.cloudflare_zones.main) == 0
    error_message = "With cloudflare_dns off Terraform must not look up a zone."
  }
}

run "subdomain_gets_one_cname_that_is_not_proxied" {
  command = apply

  variables {
    custom_domain        = "www.example.com"
    cloudflare_dns       = true
    cloudflare_api_token = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  assert {
    condition     = local.cloudflare_zone == "example.com"
    error_message = "The zone is the last two labels of the domain."
  }

  assert {
    condition = (
      cloudflare_record.custom_domain[0].type == "CNAME" &&
      cloudflare_record.custom_domain[0].name == "www.example.com" &&
      cloudflare_record.custom_domain[0].content == "happy-sea-0123.azurestaticapps.net" &&
      cloudflare_record.custom_domain[0].zone_id == "zone-1"
    )
    error_message = "A subdomain needs one CNAME to the Static Web App in the zone."
  }

  assert {
    condition     = cloudflare_record.custom_domain[0].proxied == false && cloudflare_record.custom_domain[0].allow_overwrite == true
    error_message = "The record is DNS only and takes over an existing record."
  }

  assert {
    condition     = length(cloudflare_record.custom_domain_token) == 0
    error_message = "cname-delegation needs no TXT record."
  }
}

run "apex_domain_gets_the_alias_and_the_txt_token" {
  command = apply

  variables {
    custom_domain            = "example.com"
    custom_domain_validation = "dns-txt-token"
    cloudflare_dns           = true
    cloudflare_api_token     = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  assert {
    condition = (
      cloudflare_record.custom_domain[0].type == "CNAME" &&
      cloudflare_record.custom_domain[0].name == "example.com" &&
      cloudflare_record.custom_domain[0].content == "happy-sea-0123.azurestaticapps.net"
    )
    error_message = "An apex domain needs the alias, a flattened CNAME, to the Static Web App."
  }

  assert {
    condition = (
      cloudflare_record.custom_domain_token[0].type == "TXT" &&
      cloudflare_record.custom_domain_token[0].name == "example.com" &&
      cloudflare_record.custom_domain_token[0].proxied == false
    )
    error_message = "An apex domain also needs the TXT ownership token, DNS only."
  }
}

run "stops_without_a_token" {
  command = plan

  variables {
    custom_domain  = "www.example.com"
    cloudflare_dns = true
  }

  expect_failures = [data.cloudflare_zones.main]
}

run "stops_without_a_domain" {
  command = plan

  variables {
    cloudflare_dns       = true
    cloudflare_api_token = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  expect_failures = [data.cloudflare_zones.main]
}

run "stops_when_the_zone_is_not_found" {
  command = plan

  variables {
    custom_domain        = "www.example.com"
    cloudflare_dns       = true
    cloudflare_api_token = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMN"
  }

  override_data {
    target = data.cloudflare_zones.main[0]
    values = {
      zones = []
    }
  }

  expect_failures = [data.cloudflare_zones.main]
}

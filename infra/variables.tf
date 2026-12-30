variable "subscription_id" {
  description = "Azure subscription to deploy into."
  type        = string
}

variable "project" {
  description = "Project name used in resource names and tags."
  type        = string
  default     = "web-app"
}

variable "domain" {
  description = "The part of the app this project serves, or shared. A closed list: add yours here first."
  type        = string
  default     = "web"

  validation {
    condition     = contains(["web", "shared"], var.domain)
    error_message = "domain must be in the list in infra/variables.tf. Add it there first."
  }
}

variable "environment" {
  description = "Environment name used in resource names and tags."
  type        = string
  default     = "prod"
}

variable "location" {
  description = "Azure region for all resources."
  type        = string
  default     = "westeurope"
}

variable "location_short" {
  description = "Short region code used in resource names. Keep in sync with location."
  type        = string
  default     = "weu"
}

variable "owner" {
  description = "Owner of the resources, added as the owner tag. Set from RESOURCE_OWNER."
  type        = string
  default     = ""
}

variable "managedby" {
  description = "What manages the resources, added as the managedby tag: the owner/repo of the repository. Set from the repository by the scripts."
  type        = string
  default     = ""
}

variable "sku_tier" {
  description = "Static Web App SKU tier (Free or Standard)."
  type        = string
  default     = "Free"

  validation {
    condition     = contains(["Free", "Standard"], var.sku_tier)
    error_message = "sku_tier must be \"Free\" or \"Standard\"."
  }
}

variable "custom_domain" {
  description = "Optional custom domain to attach to the Static Web App, such as www.example.com. Empty means none."
  type        = string
  default     = ""
}

variable "cloudflare_dns" {
  description = "Manage the site's DNS records in Cloudflare. Off by default. The zone is the last two labels of custom_domain, so domains under a suffix such as .co.uk are not supported. Needs CLOUDFLARE_API_TOKEN."
  type        = bool
  default     = false
}

variable "redirect_domains" {
  description = "Optional extra domains that redirect to custom_domain, keeping the path and query string (a 301). Each has its own cloudflare_dns flag, off by default: on, its DNS records are created in its own Cloudflare zone; off, you create them by hand: a subdomain's CNAME to the app's default host name (the default_hostname output) before the apply, because Azure checks it when the domain is added, and an apex domain's TXT token and ALIAS after it, from the redirect_domain_dns_records output. How Azure checks each is derived from the domain: a TXT token for an apex domain, CNAME delegation for a subdomain. Needs custom_domain, and the redirect only works once custom_domain is set as the app's default domain in the Azure portal (see the README). The Free plan allows 1 redirect domain (2 custom domains in all), Standard 4 (5 in all). Example: [{ domain = \"old.example.com\" }, { domain = \"example.org\", cloudflare_dns = true }]"
  type = list(object({
    domain         = string
    cloudflare_dns = optional(bool, false)
  }))
  default = []

  validation {
    condition     = alltrue([for d in var.redirect_domains : can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?[.])+[a-z]{2,}$", d.domain))])
    error_message = "Each redirect domain must be a lowercase domain name such as old.example.com, with no scheme, port or path."
  }

  validation {
    condition     = length(distinct([for d in var.redirect_domains : d.domain])) == length(var.redirect_domains)
    error_message = "A domain is listed twice in redirect_domains."
  }
}

variable "cloudflare_api_token" {
  description = "Cloudflare API token, Zone Read and DNS Edit on every zone Terraform manages: the zone of custom_domain when cloudflare_dns is on, and the zone of each redirect domain whose cloudflare_dns is on. Only used then. Set from CLOUDFLARE_API_TOKEN, never from a file."
  type        = string
  default     = ""
  sensitive   = true
}

variable "custom_domain_validation" {
  description = "How Azure checks that you own the custom domain: cname-delegation for a subdomain such as www.example.com, dns-txt-token for an apex domain such as example.com."
  type        = string
  default     = "cname-delegation"

  validation {
    condition     = contains(["cname-delegation", "dns-txt-token"], var.custom_domain_validation)
    error_message = "custom_domain_validation must be \"cname-delegation\" or \"dns-txt-token\"."
  }
}

variable "tags" {
  description = "Extra tags merged onto the default tags."
  type        = map(string)
  default     = {}
}

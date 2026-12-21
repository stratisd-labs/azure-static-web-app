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

variable "cloudflare_api_token" {
  description = "Cloudflare API token, Zone Read and DNS Edit on the zone. Only used when cloudflare_dns is on. Set from CLOUDFLARE_API_TOKEN, never from a file."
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

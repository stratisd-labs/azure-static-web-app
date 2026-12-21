output "default_hostname" {
  description = "Default hostname of the Static Web App."
  value       = azurerm_static_web_app.main.default_host_name
}

output "deployment_token" {
  description = "API key used by the SWA CLI to deploy."
  value       = azurerm_static_web_app.main.api_key
  sensitive   = true
}

output "custom_domain_dns_records" {
  description = "DNS records to create at your DNS provider for the custom domain. Empty when no custom domain is set."
  # Azure marks the dns-txt-token validation token as sensitive, and an output that uses it has to
  # be sensitive too. terraform output -json still prints it, which is what Show DNS records reads
  sensitive = true
  value = var.custom_domain == "" ? [] : (
    var.custom_domain_validation == "cname-delegation" ? [
      {
        type  = "CNAME"
        name  = var.custom_domain
        value = azurerm_static_web_app.main.default_host_name
      }
      ] : [
      {
        type  = "TXT"
        name  = var.custom_domain
        value = azurerm_static_web_app_custom_domain.main[0].validation_token
      },
      {
        type  = "ALIAS (also called ANAME)"
        name  = var.custom_domain
        value = azurerm_static_web_app.main.default_host_name
      }
    ]
  )
}

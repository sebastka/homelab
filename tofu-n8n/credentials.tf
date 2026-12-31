# Credentials, sent write-only: n8n gets the secret, and neither the plan nor the state holds it.
# n8n never returns a credential's data, so a change of secret needs its data_wo_version bumped.

variable "anthropic_api_key" {
  description = "Claude API key used by n8n's Anthropic nodes"
  type        = string
  sensitive   = true
  ephemeral   = true
}

resource "n8n_credential" "anthropic" {
  name = "Anthropic"
  type = "anthropicApi"
  data_wo = jsonencode({
    apiKey = var.anthropic_api_key
  })
  # Bump to send the key again, after rotating it in secrets.sops.yaml.
  data_wo_version = 1
}

variable "imap_user" {
  description = "Login of the mailbox the travel-mail workflow reads"
  type        = string
  sensitive   = true
  ephemeral   = true
}

variable "imap_password" {
  description = "Password of the mailbox the travel-mail workflow reads"
  type        = string
  sensitive   = true
  ephemeral   = true
}

resource "n8n_credential" "imap" {
  name = "Domeneshop IMAP"
  type = "imap"
  data_wo = jsonencode({
    user                   = var.imap_user
    password               = var.imap_password
    host                   = "imap.domeneshop.no"
    port                   = 993
    secure                 = true
    allowUnauthorizedCerts = false
  })
  data_wo_version = 1
}

variable "carat_api_key" {
  description = "Carat API key (Settings → API keys: MCP, read and write)"
  type        = string
  sensitive   = true
  ephemeral   = true
}

resource "n8n_credential" "carat" {
  name = "Carat MCP"
  type = "httpBearerAuth"
  data_wo = jsonencode({
    token = var.carat_api_key
  })
  data_wo_version = 1
}

variable "carat_readonly_api_key" {
  description = "Carat API key (Settings → API keys: MCP, read only), for the audit"
  type        = string
  sensitive   = true
  ephemeral   = true
}

resource "n8n_credential" "carat_readonly" {
  name = "Carat MCP (read only)"
  type = "httpBearerAuth"
  data_wo = jsonencode({
    token = var.carat_readonly_api_key
  })
  data_wo_version = 1
}

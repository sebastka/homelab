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

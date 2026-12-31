terraform {
  # 1.11: write-only attributes (n8n_credential's data_wo), which keep secrets out of state and plan.
  required_version = ">= 1.11"

  # Local state, committed and encrypted, with its own passphrase.
  encryption {
    key_provider "pbkdf2" "state_key" {
      passphrase = var.state_encryption_passphrase
    }

    method "aes_gcm" "state" {
      keys = key_provider.pbkdf2.state_key
    }

    state {
      method = method.aes_gcm.state
    }

    plan {
      method = method.aes_gcm.state
    }
  }

  required_providers {
    n8n = {
      # Published on the Terraform registry only, hence the explicit host: OpenTofu's default
      # registry does not list it.
      source = "registry.terraform.io/sebastka/n8n"
      # A pre-release matches only an exact constraint.
      version = "0.1.0-rc.3"
    }
    # carat-mail.tf: the mailbox's folders, read by scripts/imap-folders.sh.
    external = {
      source  = "hashicorp/external"
      version = "~> 2.4"
    }
  }
}

# N8N_API_KEY, exported by .envrc from secrets.sops.yaml. The provider reads it itself, so it
# reaches neither state nor the plan file. The endpoint must be the final URL: the provider
# refuses redirects.
provider "n8n" {
  endpoint = "https://n8n.karlsen.app"
}

# A workspace: one pod and its home volume in coder-workspaces, with code-server, Claude Code and a Git repository.
# Pushed to Coder with its CLI (README.md), not synced by Argo CD.
#
# The pod follows the restricted Pod Security level: non-root, no privilege escalation, no Kubernetes API token.
# CiliumNetworkPolicy.workspaces.yaml decides what it may reach. Claude Code logs in with the subscription token of the
# SealedSecret claude-code (CLAUDE_CODE_OAUTH_TOKEN), never stored in Coder.

terraform {
  required_providers {
    coder      = { source = "coder/coder", version = "2.20.0" }
    kubernetes = { source = "hashicorp/kubernetes", version = "3.6.0" }
  }
}

provider "coder" {}

# In the cluster, as Coder's service account: pods, deployments and volumes in coder-workspaces only (values.yaml)
provider "kubernetes" {}

data "coder_workspace" "me" {}
data "coder_workspace_owner" "me" {}

data "coder_parameter" "repo" {
  name         = "repo"
  display_name = "Git repository"
  description  = "HTTPS URL, cloned into the home on the first start. Empty: no clone."
  type         = "string"
  default      = ""
  mutable      = false
  order        = 1
}

data "coder_parameter" "disk_size" {
  name         = "disk_size"
  display_name = "Home volume (GiB)"
  description  = "The clone, its build outputs (Rust's target/: several GiB to tens of GiB), the Nix store, caches. Fixed at creation."
  type         = "number"
  default      = "10"
  mutable      = false
  order        = 2
  validation {
    min = 5
    max = 100
  }
}

# The pod's memory, shared by the builds, rust-analyzer, code-server and Claude Code. Past it, the kernel kills the
# biggest process (often rustc). Half of it is requested: the pod goes to a node that can hold it. Mutable: applied on
# the next start. The nodes have 28 GiB (dike, hestia) and 91 GiB (hera): 24 GiB fits on hera only, in practice.
data "coder_parameter" "memory" {
  name         = "memory"
  display_name = "Memory (GiB)"
  description  = "At most. Rust builds of a few hundred crates, with rust-analyzer: 16 GiB."
  type         = "number"
  default      = "16"
  mutable      = true
  order        = 3
  option {
    name  = "4 GiB"
    value = "4"
  }
  option {
    name  = "8 GiB"
    value = "8"
  }
  option {
    name  = "16 GiB"
    value = "16"
  }
  option {
    name  = "24 GiB"
    value = "24"
  }
}

locals {
  namespace = "coder-workspaces"
  home      = "/home/coder"
  repo_name = data.coder_parameter.repo.value == "" ? "" : trimsuffix(basename(data.coder_parameter.repo.value), ".git")
  project   = local.repo_name == "" ? local.home : "${local.home}/${local.repo_name}"
  name      = "coder-${lower(data.coder_workspace_owner.me.name)}-${lower(data.coder_workspace.me.name)}"
  labels = {
    "app.kubernetes.io/name"     = "coder-workspace"
    "app.kubernetes.io/instance" = local.name
    "app.kubernetes.io/part-of"  = "coder"
    "com.coder.workspace.id"     = data.coder_workspace.me.id
    "com.coder.workspace.name"   = data.coder_workspace.me.name
    "com.coder.user.username"    = data.coder_workspace_owner.me.name
  }
}

resource "coder_agent" "main" {
  arch = "amd64"
  os   = "linux"
  dir  = local.project
  env = {
    GIT_AUTHOR_NAME     = coalesce(data.coder_workspace_owner.me.full_name, data.coder_workspace_owner.me.name)
    GIT_AUTHOR_EMAIL    = data.coder_workspace_owner.me.email
    GIT_COMMITTER_NAME  = coalesce(data.coder_workspace_owner.me.full_name, data.coder_workspace_owner.me.name)
    GIT_COMMITTER_EMAIL = data.coder_workspace_owner.me.email
  }

  metadata {
    display_name = "CPU"
    key          = "cpu"
    script       = "coder stat cpu"
    interval     = 10
    timeout      = 1
  }
  metadata {
    display_name = "Memory"
    key          = "memory"
    script       = "coder stat mem"
    interval     = 10
    timeout      = 1
  }
  metadata {
    display_name = "Home"
    key          = "home"
    script       = "coder stat disk --path ${local.home}"
    interval     = 60
    timeout      = 1
  }
}

# VS Code in the browser. Under a path of coder.karlsen.app: Coder has no wildcard hostname of its own.
#
# Extensions and settings as on the desktops (nixos repo: modules/home/programs/vscode), from Open VSX, code-server's
# registry: installed at their latest version on each start. Not yet: direnv-trusted (ours, unpublished). The Nix
# formatter comes from the Home Manager profile (coder_script.nix, below).
module "code-server" {
  count     = data.coder_workspace.me.start_count
  source    = "registry.coder.com/coder/code-server/coder"
  version   = "1.6.0"
  agent_id  = coder_agent.main.id
  folder    = local.project
  subdomain = false
  order     = 1

  extensions = [
    "jnoortheen.nix-ide",
    "anthropic.claude-code",
    "opentofu.vscode-opentofu",
  ]

  # Merged into the user's settings on each start, these winning
  settings = {
    # Editor
    "editor.formatOnSave"                    = false # Format on demand only (Ctrl+Shift+I)
    "editor.tabSize"                         = 4
    "editor.minimap.enabled"                 = false
    "editor.renderWhitespace"                = "boundary"
    "editor.bracketPairColorization.enabled" = true
    "editor.cursorBlinking"                  = "solid"
    "editor.rulers"                          = [80, 120]

    # Files
    "files.trimTrailingWhitespace" = true
    "files.insertFinalNewline"     = true
    "files.autoSave"               = "onFocusChange"

    # JSON with comments, and HuJSON (Tailscale's policy file): trailing commas allowed
    "files.associations" = { "*.hujson" = "jsonc" }
    "json.schemas" = [
      {
        fileMatch = ["*.jsonc", "*.hujson", "*.json5"]
        schema    = { allowTrailingCommas = true }
      },
    ]

    # Terminal
    "terminal.integrated.cursorBlinking"              = false
    "terminal.integrated.enableKittyKeyboardProtocol" = false # Shift+number on a Norwegian layout

    # Nix
    "nix.formatterPath" = "${local.home}/.nix-profile/bin/nixfmt"

    # Workbench, extensions, Git, telemetry
    "workbench.startupEditor"          = "none"
    "extensions.autoUpdate"            = "off"
    "extensions.ignoreRecommendations" = true
    "git.autofetch"                    = true
    "git.confirmSync"                  = false
    "telemetry.telemetryLevel"         = "off"
  }
}

# The desktops' keybindings (the module has no option for them), rewritten on each start: Ctrl+V pastes in the
# terminal, and Ctrl+Shift+C no longer opens an external terminal.
locals {
  code_server_keybindings = [
    { key = "ctrl+shift+c", command = "-workbench.action.terminal.openNativeConsole" },
    { key = "ctrl+v", command = "workbench.action.terminal.paste", when = "terminalFocus" },
  ]
}

resource "coder_script" "code_server_keybindings" {
  count        = data.coder_workspace.me.start_count
  agent_id     = coder_agent.main.id
  display_name = "code-server keybindings"
  icon         = "/icon/code.svg"
  run_on_start = true
  script       = <<-EOT
    #!/bin/sh
    set -eu
    dir="$HOME/.local/share/code-server/User"
    mkdir -p "$dir"
    printf '%s\n' '${jsonencode(local.code_server_keybindings)}' > "$dir/keybindings.json"
  EOT
}

# Nix, and bash with the desktops' prompt and tools (nixos repo: homes/coder: Starship, direnv, Neovim...), with Home
# Manager, which writes the shell's files (~/.bashrc...).
#
# Single-user Nix, no daemon: /nix is a directory of the home volume, owned by the workspace's user (the init container
# below), installed on the first start and kept with the volume. No build sandbox: it needs user namespaces, which the
# restricted pod doesn't get (NIX_CONFIG, below). The profile is reapplied on each start, from the nixos repo's main
# branch; builds run in the pod.
locals {
  nix_version          = "2.36.1"
  nix_installer_sha256 = "70747cfedea7aa9306e0aed7344736d95602c7c85578a2d4b5f23e9a3f1bcd36"
  home_manager_flake   = "github:sebastka/nixos#homeConfigurations.coder.activationPackage"
}

resource "coder_script" "nix" {
  count              = data.coder_workspace.me.start_count
  agent_id           = coder_agent.main.id
  display_name       = "Nix and Home Manager"
  icon               = "/icon/nix.svg"
  run_on_start       = true
  start_blocks_login = true
  script             = <<-EOT
    #!/bin/bash
    set -euo pipefail

    if [ ! -e "$HOME/.nix-profile/etc/profile.d/nix.sh" ]; then
      installer="$(mktemp)"
      curl -fsSL -o "$installer" "https://releases.nixos.org/nix/nix-${local.nix_version}/install"
      echo "${local.nix_installer_sha256}  $installer" | sha256sum -c -
      sh "$installer" --no-daemon --no-channel-add --no-modify-profile --yes
      rm -f "$installer"
    fi
    . "$HOME/.nix-profile/etc/profile.d/nix.sh"

    # Files Home Manager finds in its way are renamed *.hm-backup, not an error
    HOME_MANAGER_BACKUP_EXT=hm-backup nix run --refresh "${local.home_manager_flake}"
  EOT
}

module "git-clone" {
  count    = data.coder_parameter.repo.value == "" ? 0 : data.coder_workspace.me.start_count
  source   = "registry.coder.com/coder/git-clone/coder"
  version  = "2.0.6"
  agent_id = coder_agent.main.id
  url      = data.coder_parameter.repo.value
  base_dir = local.home
}

# Installs Claude Code and trusts the project. Its login: CLAUDE_CODE_OAUTH_TOKEN in the pod, below.
module "claude-code" {
  count    = data.coder_workspace.me.start_count
  source   = "registry.coder.com/coder/claude-code/coder"
  version  = "5.5.3"
  agent_id = coder_agent.main.id
  workdir  = local.project
}

# The home, with the clone and everything installed in it. Deleted with the workspace (its StorageClass): what matters
# is pushed to Git.
resource "kubernetes_persistent_volume_claim_v1" "home" {
  metadata {
    name      = "${local.name}-home"
    namespace = local.namespace
    labels    = local.labels
  }
  wait_until_bound = false
  spec {
    access_modes       = ["ReadWriteOnce"]
    storage_class_name = "longhorn-encrypted-disposable"
    resources {
      requests = {
        storage = "${data.coder_parameter.disk_size.value}Gi"
      }
    }
  }
  lifecycle {
    ignore_changes = all
  }
}

resource "kubernetes_deployment_v1" "main" {
  count            = data.coder_workspace.me.start_count
  depends_on       = [kubernetes_persistent_volume_claim_v1.home]
  wait_for_rollout = false
  metadata {
    name      = local.name
    namespace = local.namespace
    labels    = local.labels
  }
  spec {
    replicas = 1
    strategy {
      type = "Recreate" # Its volume attaches to one pod at a time
    }
    selector {
      match_labels = {
        "app.kubernetes.io/instance" = local.name
      }
    }
    template {
      metadata {
        labels = local.labels
      }
      spec {
        automount_service_account_token = false
        enable_service_links            = false
        security_context {
          run_as_non_root        = true
          run_as_user            = 1000
          run_as_group           = 1000
          fs_group               = 1000
          fs_group_change_policy = "OnRootMismatch"
          seccomp_profile {
            type = "RuntimeDefault"
          }
        }
        # /nix's directory on the home volume, owned by the workspace's user and without the setgid bit fsGroup gives the
        # volume's directories: Nix refuses a store whose directories have it
        init_container {
          name    = "nix-dir"
          image   = "docker.io/codercom/enterprise-base:ubuntu@sha256:6c8a14d74f30945ba3b03beae42b22ac5449e16a560f94497cf8fb1579f2fe9a"
          command = ["sh", "-c", "mkdir -p ${local.home}/.nix && chmod 0755 ${local.home}/.nix && chmod g-s ${local.home}/.nix"]
          security_context {
            allow_privilege_escalation = false
            run_as_non_root            = true
            capabilities {
              drop = ["ALL"]
            }
          }
          volume_mount {
            name       = "home"
            mount_path = local.home
          }
        }
        container {
          name  = "dev"
          image = "docker.io/codercom/enterprise-base:ubuntu@sha256:6c8a14d74f30945ba3b03beae42b22ac5449e16a560f94497cf8fb1579f2fe9a"
          # The agent reaches Coder inside the cluster, not through the public Gateway
          command = ["sh", "-c", replace(coder_agent.main.init_script, data.coder_workspace.me.access_url, "http://coder.coder.svc.cluster.local")]
          security_context {
            allow_privilege_escalation = false
            run_as_non_root            = true
            capabilities {
              drop = ["ALL"]
            }
          }
          env {
            name  = "CODER_AGENT_TOKEN"
            value = coder_agent.main.token
          }
          # Crates compiled at once: one per 2 GiB of the pod's memory, at most 8 (fewer than the node's 16 CPUs), so a
          # clean build's peak memory stays within the limit
          env {
            name  = "CARGO_BUILD_JOBS"
            value = tostring(min(8, max(1, floor(data.coder_parameter.memory.value / 2))))
          }
          env {
            name  = "NIX_CONFIG"
            value = "experimental-features = nix-command flakes\nsandbox = false"
          }
          env {
            name = "CLAUDE_CODE_OAUTH_TOKEN"
            value_from {
              secret_key_ref {
                name = "claude-code"
                key  = "token"
              }
            }
          }
          # Two CPUs reserved, the node's others when idle (no CPU limit: builds use them all)
          resources {
            requests = {
              cpu    = "2"
              memory = "${data.coder_parameter.memory.value / 2}Gi"
            }
            limits = {
              memory = "${data.coder_parameter.memory.value}Gi"
            }
          }
          volume_mount {
            name       = "home"
            mount_path = local.home
          }
          volume_mount {
            name       = "home"
            mount_path = "/nix"
            sub_path   = ".nix"
          }
        }
        volume {
          name = "home"
          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.home.metadata[0].name
          }
        }
      }
    }
  }
}

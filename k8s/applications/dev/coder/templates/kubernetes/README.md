---
display_name: Kubernetes
description: A pod and its home volume in coder-workspaces, with code-server, Claude Code and a Git repository
icon: /icon/k8s.png
---

# Kubernetes workspace

One pod and one encrypted Longhorn volume (`longhorn-encrypted-disposable`) per workspace, in the `coder-workspaces` namespace:

- **code-server**: VS Code in the browser, on the cloned repository, with the desktops' extensions (Nix IDE, Claude Code, OpenTofu, from Open VSX), settings and keybindings, reapplied on each start (`main.tf`).
- **Claude Code**: installed in the home, logged in with the subscription token of the SealedSecret `claude-code` (`CLAUDE_CODE_OAUTH_TOKEN`). Run `claude` in the workspace's terminal.
- **Nix and bash**: single-user Nix (no daemon, no build sandbox) in `/nix`, a directory of the home volume, installed on the first start. Then the nixos repo's Home Manager profile `homeConfigurations.coder` (`homes/coder`: bash with Starship and direnv, Neovim, Git..., unfree packages allowed), reapplied from its main branch on each start. Builds run in the pod: its memory is a workspace parameter (4, 8, 16 or 24 GiB, half of it reserved), with 2 CPUs reserved and no CPU limit; cargo compiles one crate per 2 GiB at once, at most 8 (`CARGO_BUILD_JOBS`).
- **Git**: the repository given when creating the workspace, cloned on its first start. Commits are signed with the Coder account's name and email.

The volume holds the home: the clone, the Nix store, and everything installed there. It is deleted with the workspace, so push what matters.

What the workspaces may reach: `CiliumNetworkPolicy.workspaces.yaml` (Coder, this cluster's Gateway, and the internet on 443, 80 and 22; not the LAN, the tailnet or other pods).

## Pushing a change

Templates are pushed with Coder's CLI, not synced by Argo CD:

```sh
coder login https://coder.karlsen.app
coder templates push kubernetes --directory k8s/applications/dev/coder/templates/kubernetes --yes
```

The CLI can come from the server itself, matching its version: `https://coder.karlsen.app/bin/coder-linux-arm64` (or `-amd64`).

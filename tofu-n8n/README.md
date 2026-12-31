# OpenTofu — n8n

Owns n8n's workflows and the credentials they use (`https://n8n.karlsen.app`), with the `sebastka/n8n` provider.

Not managed here (yet): projects, users, tags and the instance's settings. Workflows not in `workflows/` are left alone: the provider only touches what is in state.

## Layout

| File                | Purpose                                                              |
| ------------------- | -------------------------------------------------------------------- |
| `providers.tf`      | Provider constraints and endpoint, state encryption                  |
| `vars.tf`           | The state passphrase                                                 |
| `credentials.tf`    | Credentials, sent write-only                                         |
| `workflows.tf`      | One `n8n_workflow` per file in `workflows/`                          |
| `carat-mail.tf`     | Carat from travel mail: the IMAP triggers, and the agent they call   |
| `carat-mail-audit.tf` | Travel mail audit: a one-off check of past mail against carat, read only |
| `scripts/`          | `imap-folders.sh`: the mailbox's folders, for `carat-mail.tf`        |
| `workflows/`        | The workflows, as n8n's editor exports them (⋯ → Download)           |
| `outputs.tf`        | Each workflow's n8n id                                               |
| `secrets.sops.yaml` | Committed, PGP-encrypted: the API keys and the state passphrase      |
| `terraform.tfstate` | Committed, encrypted with the passphrase                             |

## Usage

```sh
direnv allow   # once; decrypts secrets.sops.yaml when the shell enters this directory
./run.sh       # init, fmt, validate, plan, and apply after confirmation
```

## Credentials

Everything is in **`secrets.sops.yaml`**, committed PGP-encrypted; `.envrc` exports it:

| Key                           | Exported as                          |
| ----------------------------- | ------------------------------------ |
| `state_encryption_passphrase` | `TF_VAR_state_encryption_passphrase` |
| `n8n_api_key`                 | `N8N_API_KEY`                        |
| `anthropic_api_key`           | `TF_VAR_anthropic_api_key`           |
| `imap_user`, `imap_password`  | `TF_VAR_imap_user`, `TF_VAR_imap_password` |
| `carat_api_key`               | `TF_VAR_carat_api_key`               |
| `carat_readonly_api_key`      | `TF_VAR_carat_readonly_api_key`      |
| `carat_audit_hints`           | `TF_VAR_carat_audit_hints`           |

The API key is `tofu-n8n` in n8n's **Settings → n8n API**, with the scopes of what this root manages (workflows, credentials, tags). The provider reads it itself, so it reaches neither state nor the plan file. To replace it, create a new key, put it into `secrets.sops.yaml`, then delete the old one.

The Claude API key is `n8n` in the Claude Console, used by the credential `Anthropic`. It is an ephemeral variable sent through `data_wo`: n8n gets it, and neither the plan nor the state holds it. n8n never returns it either, so tofu cannot see it change: after replacing it in `secrets.sops.yaml`, bump `data_wo_version` in `credentials.tf`.

The mailbox (`Domeneshop IMAP`) and carat's key (`Carat MCP`, made in carat's Settings → API keys for MCP, read and write) are sent the same way.

## Carat from travel mail

`carat-mail.tf`, written in HCL rather than exported: each new message in `INBOX/Travels` or any folder below it, and each one in `Sent`, goes to Claude, which updates carat through its MCP server with every tool, updates and deletions included. Two workflows:

- **Travel mail in**: one IMAP trigger per folder, as a trigger watches one folder. The folders are read from the server at each plan (`scripts/imap-folders.sh`, an `external` data source using the IMAP login from `.envrc`), so a new subfolder gets its trigger at the next apply. Each message is taken once, by UID, whether it was read or not, and left as it is. Attachments are downloaded, and the PDFs among them go to Claude as documents; others are ignored. Each folder is one IMAP connection while the workflow is published.
- **Carat from travel mail**: Claude and carat's tools, called by the first for each message. n8n only runs a called workflow's published version, so it is always published; it listens to nothing itself.

Edits made to either in the editor are overwritten by the next apply.

## Travel mail audit

`carat-mail-audit.tf`: a one-off check of the mail already in `INBOX/Travels/Flights/ST` and `Sent` against carat, read only. Each message is sorted by Claude Haiku 5.5 (relevant to carat or not), from hints kept in `secrets.sops.yaml` (`carat_audit_hints`) rather than here; the relevant ones are checked by Claude Sonnet 5 (thinking off, see `carat-mail-audit.tf`) with a read-only carat key (`Carat MCP (read only)`), which answers `OK`, `MISSING`, `MISMATCH` or `UNCLEAR` and what it would change. Every message gets a row in the data table `Travel mail audit` (Overview → Data tables), the report.

- **Run it by hand**, one trigger at a time: Execute workflow, then choose the trigger. Never publish it: its triggers read the whole folder at each connection.
- **Stop it any time**: a new run skips the messages the table already has. Stopping after a few dozen messages is the way to check the verdicts and the cost per message before the rest.
- **To run it again from scratch**, empty the table.

## Workflows

Each file in `workflows/` is one workflow, exactly as the editor downloads it: its name, without `.json`, is the resource key (`n8n_workflow.this["<file name>"]`), and the workflow's name is the one inside the file. An `active` field in the file publishes or unpublishes the workflow; without one, it is left as it is.

**Credentials** are referred to by name in the files: `workflows.tf` puts in the id of the credential of that name managed in `credentials.tf`, so an exported file works as it is. A new managed credential needs adding to `local.credential_ids`.

**Changing a workflow:** edit it in n8n's editor, download it over its file, and apply: the plan should show no change, since n8n already has it. Or edit the JSON and apply.

**Adopting a workflow that already exists in n8n:** download it into `workflows/`, then import it rather than letting tofu create a copy. Add a temporary `imports.tf`, apply, and remove it:

```hcl
import {
  to = n8n_workflow.this["daily-digest"]
  id = "VmwOO9HeTEj20kxM" # From the workflow's URL in the editor
}
```

**Renaming a file** replaces the workflow (a new id, and webhook URLs that include it change), unless a `moved` block maps the old key to the new one.

**Deleting a file** deletes the workflow from n8n. To stop managing it but keep it, `tofu state rm` it first.

## Things worth knowing

- **The provider comes from the Terraform registry** (`registry.terraform.io/sebastka/n8n`): OpenTofu's registry does not list it, so the source names the host.
- **A pre-release version needs an exact constraint**: `~> 0.1` would not match `0.1.0-rc.3`. Bump it by hand until 0.1.0 is out.
- **`settings` are merged by n8n**: removing a key from a file does not unset it in n8n.
- **`staticData` is runtime state**, such as a trigger's last poll, and is not managed.

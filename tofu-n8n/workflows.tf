# One workflow per file in workflows/, as n8n's editor exports it (⋯ → Download). The file name,
# without .json, is the resource key: renaming a file replaces the workflow, unless a `moved`
# block says otherwise. The workflow's name is the one inside the file.
locals {
  workflows = {
    for f in fileset("${path.module}/workflows", "*.json") :
    trimsuffix(f, ".json") => jsondecode(file("${path.module}/workflows/${f}"))
  }

  # A node names its credentials by name and id. The files keep the name, and the id is taken from
  # the credential of that name managed here, so that an export works as it is and a credential
  # created again does not need every file edited. A credential not managed here keeps its id.
  credential_ids = { for c in [n8n_credential.anthropic, n8n_credential.imap, n8n_credential.carat, n8n_credential.carat_readonly] : c.name => c.id }
}

resource "n8n_workflow" "this" {
  for_each = local.workflows

  name = each.value.name
  nodes = jsonencode([
    for n in each.value.nodes : merge(n, {
      for k in ["credentials"] : k => {
        for t, c in n.credentials : t => { id = lookup(local.credential_ids, c.name, try(c.id, null)), name = c.name }
      } if can(n.credentials)
    })
  ])
  connections = jsonencode(each.value.connections)
  settings    = jsonencode(try(each.value.settings, {}))

  # An export carries `active`: published when true. Without it, left as it is in n8n.
  published = try(each.value.active, null)
}

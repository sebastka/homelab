output "workflow_ids" {
  description = "n8n id of each workflow, by file name"
  value       = { for k, w in n8n_workflow.this : k => w.id }
}

# Travel mail audit: a one-off check of the mail already in two folders against carat, read only.
# Each message is sorted by a small model (relevant to carat or not); the relevant ones are
# checked against carat by a larger one, with a read-only carat key. Every message gets a row in
# the data table "Travel mail audit", the report, as the run goes: a run cut short is started
# again and skips what the table already has.
#
# Run by hand, one trigger at a time (Execute workflow → choose the trigger). Never publish it:
# its triggers read every message of their folder each time they connect.

locals {
  carat_audit_folders = ["INBOX/Travels/Flights/ST", "Sent"]

  # Generic here: the specifics are in secrets.sops.yaml (carat_audit_hints), as the classifier has
  # no tools to learn from.
  carat_audit_classifier = <<-EOT
    An email the user received or sent (its attachments are not shown: a short email announcing an attached document is judged by what it announces). Relevant: it states something the user's travel tracker would record, as described below. Not relevant: newsletters, offers, surveys, and anything without such a fact.

    ${var.carat_audit_hints}
  EOT

  carat_audit_system_message = <<-EOT
    You check whether carat, the user's travel tracker, agrees with one email. You only read carat: you cannot change it. Carat's tools, and their descriptions, tell you what it records and how. The email's PDF attachments are given to you as documents: read them too.

    Some emails are ones the user sent (their own address in From): a request they sent is not a fact, only what has been confirmed is. Dates in emails are local to the place they describe; the email's own date is only when it was sent.

    Look in carat for what the email states, then answer. The first line is one word:
    - OK: carat has it, and it agrees.
    - MISSING: carat does not have it.
    - MISMATCH: carat has it, but something differs.
    - UNCLEAR: you cannot tell, for example the email lacks a detail you need.
    Then, briefly: what the email states, what carat has, and for MISSING or MISMATCH what you would change in carat (the tool and its input).
  EOT

  carat_audit_email = "From: {{ $json.from }}\nTo: {{ $json.to }}\nDate: {{ $json.date }}\nSubject: {{ $json.subject }}"

  # The report's row for a message, filled from the message as "Not audited yet" passed it on.
  carat_audit_row = {
    messageId = "={{ $('Not audited yet').item.json.metadata['message-id'] }}"
    date      = "={{ $('Not audited yet').item.json.date }}"
    from      = "={{ $('Not audited yet').item.json.from }}"
    subject   = "={{ $('Not audited yet').item.json.subject }}"
  }
  carat_audit_schema = [
    for c in n8n_data_table.carat_audit.columns : {
      id = c.name, displayName = c.name, required = false, defaultMatch = false, display = true, type = c.type, canBeUsedToMatch = true
    }
  ]
  carat_audit_table = { __rl = true, mode = "id", value = n8n_data_table.carat_audit.id }
}

variable "carat_audit_hints" {
  description = "What makes an email relevant to carat, for the audit's classifier (kept out of the repo)"
  type        = string
  sensitive   = true
}

resource "n8n_data_table" "carat_audit" {
  name = "Travel mail audit"

  columns = [
    { name = "messageId", type = "string" },
    { name = "date", type = "string" },
    { name = "from", type = "string" },
    { name = "subject", type = "string" },
    { name = "relevant", type = "boolean" },
    { name = "verdict", type = "string" },
    { name = "details", type = "string" },
  ]
}

resource "n8n_workflow" "carat_audit" {
  name = "Travel mail audit"

  nodes = jsonencode(concat(
    [
      for i, folder in local.carat_audit_folders : {
        name        = "All mail: ${folder}"
        type        = "n8n-nodes-base.emailReadImap"
        typeVersion = 2.2
        position    = [0, i * 200]
        parameters = {
          mailbox             = folder
          postProcessAction   = "nothing"
          format              = "simple"
          downloadAttachments = true
          # Not tracking the last message: the first fetch takes every message of the folder.
          options = { customEmailConfig = "[\"ALL\"]", trackLastMessageId = false }
        }
        credentials = { imap = { id = n8n_credential.imap.id, name = n8n_credential.imap.name } }
      }
    ],
    [
      {
        name        = "Loop over messages"
        type        = "n8n-nodes-base.splitInBatches"
        typeVersion = 3
        position    = [240, 100]
        # One message at a time: each takes one branch, so the loop is fed back exactly once.
        parameters = { batchSize = 1, options = {} }
      },
      {
        name        = "Not audited yet"
        type        = "n8n-nodes-base.dataTable"
        typeVersion = 1.1
        position    = [480, 100]
        # With every message of a batch already in the report, an empty item keeps the loop going.
        alwaysOutputData = true
        parameters = {
          resource    = "row"
          operation   = "rowNotExists"
          dataTableId = local.carat_audit_table
          matchType   = "anyCondition"
          filters = {
            conditions = [{ keyName = "messageId", condition = "eq", keyValue = "={{ $json.metadata['message-id'] }}" }]
          }
        }
      },
      {
        name        = "Any left?"
        type        = "n8n-nodes-base.if"
        typeVersion = 2.2
        position    = [720, 100]
        parameters = {
          conditions = {
            options    = { caseSensitive = true, leftValue = "", typeValidation = "loose", version = 2 }
            combinator = "and"
            conditions = [{
              id         = "9b1f7a4e-3c2d-4e5f-8a6b-1c2d3e4f5a6b"
              leftValue  = "={{ $json.metadata?.['message-id'] }}"
              rightValue = ""
              operator   = { type = "string", operation = "exists", singleValue = true }
            }]
          }
          options = {}
        }
      },
      {
        name        = "Relevant?"
        type        = "@n8n/n8n-nodes-langchain.textClassifier"
        typeVersion = 1.1
        position    = [960, 0]
        parameters = {
          inputText = "=${local.carat_audit_email}\n\n{{ ($json.textPlain || $json.textHtml || '').slice(0, 4000) }}"
          categories = {
            categories = [
              { category = "relevant", description = local.carat_audit_classifier },
              { category = "not relevant", description = "Anything else." },
            ]
          }
          # Neither category: counted as not relevant, rather than dropped (which would stop the loop).
          options = { fallback = "other" }
        }
      },
      {
        name        = "Claude Haiku"
        type        = "@n8n/n8n-nodes-langchain.lmChatAnthropic"
        typeVersion = 1.6
        position    = [960, 220]
        parameters = {
          model   = { __rl = true, mode = "id", value = "claude-haiku-5-5" }
          options = { maxTokensToSample = 2000, thinkingMode = "adaptive", effort = "low" }
        }
        credentials = { anthropicApi = { id = n8n_credential.anthropic.id, name = n8n_credential.anthropic.name } }
      },
      {
        name        = "Check against carat"
        type        = "@n8n/n8n-nodes-langchain.agent"
        typeVersion = 3.1
        position    = [1240, -100]
        parameters = {
          promptType = "define"
          text       = "=${local.carat_audit_email}\n\n{{ ($('Not audited yet').item.json.textPlain || $('Not audited yet').item.json.textHtml || '').slice(0, 60000) }}"
          # The message's PDF attachments go to Claude as documents.
          options = { systemMessage = local.carat_audit_system_message, passthroughBinaryPdfs = true }
        }
      },
      {
        name        = "Claude Sonnet"
        type        = "@n8n/n8n-nodes-langchain.lmChatAnthropic"
        typeVersion = 1.6
        position    = [1160, 120]
        parameters = {
          model   = { __rl = true, mode = "id", value = "claude-sonnet-5-6" }
          options = { maxTokensToSample = 16000, thinkingMode = "adaptive", effort = "medium" }
        }
        credentials = { anthropicApi = { id = n8n_credential.anthropic.id, name = n8n_credential.anthropic.name } }
      },
      {
        name        = "Carat (read only)"
        type        = "@n8n/n8n-nodes-langchain.mcpClientTool"
        typeVersion = 1.4
        position    = [1320, 120]
        parameters = {
          endpointUrl     = "https://carat.karlsen.app/mcp"
          serverTransport = "httpStreamable"
          authentication  = "bearerAuth"
          # Every tool the key allows: a read-only key, so reads only.
          include = "all"
        }
        credentials = { httpBearerAuth = { id = n8n_credential.carat_readonly.id, name = n8n_credential.carat_readonly.name } }
      },
      {
        name        = "Report: checked"
        type        = "n8n-nodes-base.dataTable"
        typeVersion = 1.1
        position    = [1560, -100]
        parameters = {
          resource    = "row"
          operation   = "insert"
          dataTableId = local.carat_audit_table
          columns = {
            mappingMode = "defineBelow"
            value = merge(local.carat_audit_row, {
              relevant = true
              verdict  = "={{ $json.output.trim().split(/\\s/)[0].toUpperCase() }}"
              details  = "={{ $json.output }}"
            })
            matchingColumns       = []
            schema                = local.carat_audit_schema
            attemptToConvertTypes = false
            convertFieldsToString = false
          }
          options = {}
        }
      },
      {
        name        = "Report: not relevant"
        type        = "n8n-nodes-base.dataTable"
        typeVersion = 1.1
        position    = [1560, 160]
        parameters = {
          resource    = "row"
          operation   = "insert"
          dataTableId = local.carat_audit_table
          columns = {
            mappingMode           = "defineBelow"
            value                 = merge(local.carat_audit_row, { relevant = false, verdict = "NOT RELEVANT", details = "" })
            matchingColumns       = []
            schema                = local.carat_audit_schema
            attemptToConvertTypes = false
            convertFieldsToString = false
          }
          options = {}
        }
      },
    ],
  ))

  connections = jsonencode(merge(
    { for f in local.carat_audit_folders : "All mail: ${f}" => { main = [[{ node = "Loop over messages", type = "main", index = 0 }]] } },
    {
      # Output 0 is "done", output 1 the next batch.
      "Loop over messages" = { main = [[], [{ node = "Not audited yet", type = "main", index = 0 }]] }
      "Not audited yet"    = { main = [[{ node = "Any left?", type = "main", index = 0 }]] }
      "Any left?" = { main = [
        [{ node = "Relevant?", type = "main", index = 0 }],
        [{ node = "Loop over messages", type = "main", index = 0 }],
      ] }
      # Outputs: relevant, not relevant, other (the fallback).
      "Relevant?" = { main = [
        [{ node = "Check against carat", type = "main", index = 0 }],
        [{ node = "Report: not relevant", type = "main", index = 0 }],
        [{ node = "Report: not relevant", type = "main", index = 0 }],
      ] }
      "Claude Haiku"         = { ai_languageModel = [[{ node = "Relevant?", type = "ai_languageModel", index = 0 }]] }
      "Check against carat"  = { main = [[{ node = "Report: checked", type = "main", index = 0 }]] }
      "Claude Sonnet"        = { ai_languageModel = [[{ node = "Check against carat", type = "ai_languageModel", index = 0 }]] }
      "Carat (read only)"    = { ai_tool = [[{ node = "Check against carat", type = "ai_tool", index = 0 }]] }
      "Report: checked"      = { main = [[{ node = "Loop over messages", type = "main", index = 0 }]] }
      "Report: not relevant" = { main = [[{ node = "Loop over messages", type = "main", index = 0 }]] }
    },
  ))

  settings = jsonencode({ executionOrder = "v1" })

  # Run by hand only: published, its triggers would read every message again at each connection.
  published = false
}

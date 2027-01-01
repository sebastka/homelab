# Travel mail audit: a one-off check of the mail already in two folders against carat, read only.
# Each message is sorted by a small model (relevant to carat or not); the relevant ones are
# checked against carat by a larger one, with a read-only carat key. Every message gets a row in
# the data table "Travel mail audit", the report, as the run goes: a run cut short is started
# again and skips what the table already has.
#
# Run by hand, one trigger (one folder and period) at a time: Execute workflow → choose the trigger.
# Never publish it: its triggers read their whole slice each time they connect.

locals {
  # A trigger takes its whole slice at once, and the run keeps it in memory: one slice per period,
  # a few hundred messages at most. Messages of 5 MB or more (photos and the like) are skipped.
  carat_audit_slices = concat(
    [{ folder = "INBOX/Travels/Flights/ST", label = "before 2024", since = null, before = "2024-01-01" }],
    [for y in [2024, 2025, 2026] : { folder = "INBOX/Travels/Flights/ST", label = tostring(y), since = "${y}-01-01", before = "${y + 1}-01-01" }],
    [{ folder = "Sent", label = "before 2020", since = null, before = "2020-01-01" }],
    [for y in range(2020, 2027) : { folder = "Sent", label = tostring(y), since = "${y}-01-01", before = "${y + 1}-01-01" }],
  )

  # Generic here: the specifics are in secrets.sops.yaml (carat_audit_hints), as the classifier has
  # no tools to learn from.
  carat_audit_classifier = <<-EOT
    An email the user received or sent (its attachments are not shown: a short email announcing an attached document is judged by what it announces). Relevant: it states something the user's travel tracker would record, as described below. Not relevant: newsletters, offers, surveys, and anything without such a fact. Marketing is never relevant, even when it mentions points, prices or destinations: only an email about the user's own booking, trip, account or purchase can be.

    ${var.carat_audit_hints}
  EOT

  carat_audit_system_message = <<-EOT
    You check whether carat, the user's travel tracker, agrees with one email. You only read carat: you cannot change it. Carat's tools, and their descriptions, tell you what it records and how. The email's PDF attachments are given to you as documents: read them too.

    Some emails are ones the user sent (their own address in From): a request they sent is not a fact, only what has been confirmed is. Dates in emails are local to the place they describe; the email's own date is only when it was sent.

    Write no text until your final answer: until then, only call tools. If you need to know more, call a tool rather than saying what you would look at: a reply without a tool call ends your work. If no tool can give you what you need, say so in your final answer instead of guessing. Do not include internal or system XML tags in your response.
    When you call a tool, leave out the optional arguments you do not need: never pass null or an empty string for them. Dates are YYYY-MM-DD.

    An email about a request or a bid (an upgrade bid, a refund asked for) agrees with carat when carat records its outcome as done. A posting can be dated days or weeks after what it rewards: the same source and amount, close in time, is a match.

    Look in carat for what the email states, then answer. The first line is the verdict:
    - OK: carat has it, and it agrees.
    - MISSING: carat does not have it.
    - MISMATCH: carat has it, but something differs.
    - UNCLEAR: the email states something carat records, but you cannot tell whether carat agrees, for example the email lacks a detail you need.
    - NOT RELEVANT: the email states nothing carat records: marketing, a general notice, a conversation without a fact to check.
    The first line is one of these words alone. Then, briefly: what the email states, what carat has, and for MISSING or MISMATCH what you would change in carat (the tool and its input).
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
      for i, slice in local.carat_audit_slices : {
        name = "${slice.folder}, ${slice.label}"
        type = "n8n-nodes-base.emailReadImap"
        # 2.0, not 2.2: since 2.1 the trigger hands its messages over in batches of 20, and a manual
        # run takes the first batch only. 2.0 hands over the whole slice at once.
        typeVersion = 2
        position    = [0, i * 200]
        parameters = {
          mailbox             = slice.folder
          postProcessAction   = "nothing"
          format              = "simple"
          downloadAttachments = true
          # Not tracking the last message: the first fetch takes every message of the folder.
          options = {
            customEmailConfig = jsonencode(concat(
              slice.since == null ? [] : [["SINCE", slice.since]],
              [["BEFORE", slice.before], ["SMALLER", 5000000]],
            ))
          }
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
          options = { maxTokensToSample = 2000, thinkingMode = "adaptive", effort = "medium" }
        }
        credentials = { anthropicApi = { id = n8n_credential.anthropic.id, name = n8n_credential.anthropic.name } }
      },
      {
        name        = "Email for the agent"
        type        = "n8n-nodes-base.set"
        typeVersion = 3.4
        position    = [1100, -100]
        # The email's fields renamed: none may be called from or to, which n8n hands to carat's tools as
        # their date arguments of the same names. The other fields stay ("all except" the email's own),
        # as version 3.4 keeps the attachments only then.
        parameters = {
          mode               = "manual"
          includeOtherFields = true
          include            = "except"
          excludeFields      = "from, to, cc, subject, date, textHtml, textPlain, metadata, attributes"
          assignments = { assignments = [
            { id = "sender", name = "sender", type = "string", value = "={{ $json.from }}" },
            { id = "recipient", name = "recipient", type = "string", value = "={{ $json.to }}" },
            { id = "date", name = "date", type = "string", value = "={{ $json.date }}" },
            { id = "subject", name = "subject", type = "string", value = "={{ $json.subject }}" },
            { id = "body", name = "body", type = "string", value = "={{ ($json.textPlain || $json.textHtml || '').slice(0, 60000) }}" },
          ] }
          options = {}
        }
      },
      {
        name        = "PDFs by their name"
        type        = "n8n-nodes-base.code"
        typeVersion = 2
        position    = [1170, -100]
        # Some senders type their PDFs application/octet-stream, and the agent passes on only
        # application/pdf: a file named *.pdf is typed as a PDF.
        parameters = {
          mode   = "runOnceForAllItems"
          jsCode = <<-EOT
            for (const item of $input.all()) {
              for (const file of Object.values(item.binary ?? {})) {
                if (file.mimeType !== 'application/pdf' && /\.pdf$/i.test(file.fileName ?? '')) file.mimeType = 'application/pdf';
              }
            }
            return $input.all();
          EOT
        }
      },
      {
        name        = "Check against carat"
        type        = "@n8n/n8n-nodes-langchain.agent"
        typeVersion = 3.1
        position    = [1240, -100]
        # Now and then the API refuses a thinking block that n8n's agent sends back altered ("bound
        # to a different conversation"): try again, and if it still fails, write no row and go on,
        # so that the next run of the slice takes the message again.
        retryOnFail      = true
        maxTries         = 3
        waitBetweenTries = 2000
        onError          = "continueErrorOutput"
        parameters = {
          promptType = "define"
          text       = "=From: {{ $json.sender }}\nTo: {{ $json.recipient }}\nDate: {{ $json.date }}\nSubject: {{ $json.subject }}\n\n{{ $json.body }}"
          # The message's PDF attachments go to Claude as documents.
          # maxIterations: 25 rather than 10. n8n sometimes hands carat a malformed optional date, which
          # carat refuses; Claude then calls again without it, and each refusal costs a step.
          options = { systemMessage = local.carat_audit_system_message, passthroughBinaryPdfs = true, maxIterations = 25 }
        }
      },
      {
        name        = "Claude Sonnet"
        type        = "@n8n/n8n-nodes-langchain.lmChatAnthropic"
        typeVersion = 1.6
        position    = [1160, 120]
        parameters = {
          # Sonnet 5 without thinking, not Sonnet 5.6: n8n's agent keeps one thinking block per turn
          # when it sends the conversation back, and the 5.5 and 5.6 models' turns often hold
          # several (their progress notes): the API refuses them ("bound to a different
          # conversation"). Without thinking there is nothing to alter.
          model   = { __rl = true, mode = "id", value = "claude-sonnet-5" }
          options = { maxTokensToSample = 16000, thinkingMode = "disabled" }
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
              # Without thinking, the model often reasons first and gives its verdict on a later line: the
              # first line that is only a verdict word (punctuation and markdown aside), else the first
              # line starting with one and a colon, full stop or dash ("UNCLEAR: …", not "OK, this confirms…").
              # Neither: INCOMPLETE, to delete and check again.
              verdict = "={{ (($json.output.match(/^[\\W_]*(OK|MISSING|MISMATCH|UNCLEAR|NOT RELEVANT)[\\W_]*$/m) || $json.output.match(/^[\\W_]*(OK|MISSING|MISMATCH|UNCLEAR|NOT RELEVANT)[*_]*\\s*[:.—–-]/m) || [])[1]) || 'INCOMPLETE' }}"
              details = "={{ $json.output }}"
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
    { for slice in local.carat_audit_slices : "${slice.folder}, ${slice.label}" => { main = [[{ node = "Loop over messages", type = "main", index = 0 }]] } },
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
        [{ node = "Email for the agent", type = "main", index = 0 }],
        [{ node = "Report: not relevant", type = "main", index = 0 }],
        [{ node = "Report: not relevant", type = "main", index = 0 }],
      ] }
      "Claude Haiku"        = { ai_languageModel = [[{ node = "Relevant?", type = "ai_languageModel", index = 0 }]] }
      "Email for the agent" = { main = [[{ node = "PDFs by their name", type = "main", index = 0 }]] }
      "PDFs by their name"  = { main = [[{ node = "Check against carat", type = "main", index = 0 }]] }
      # Outputs: success, error (no row: taken again by the next run).
      "Check against carat" = { main = [
        [{ node = "Report: checked", type = "main", index = 0 }],
        [{ node = "Loop over messages", type = "main", index = 0 }],
      ] }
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

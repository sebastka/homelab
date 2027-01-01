# Carat from travel mail: every new message in a folder under INBOX/Travels, and every message the
# user sends (Sent), goes to Claude, which brings carat up to date through carat's MCP server, with
# all its tools (read and write).
#
# Two workflows, written here rather than exported from the editor:
# - "Travel mail in": the IMAP triggers, one per folder, as a trigger watches one folder. The
#   folders under INBOX/Travels are read from the server at each plan (scripts/imap-folders.sh), so
#   a new subfolder gets its trigger at the next apply. Each message is handed to:
# - "Carat from travel mail": Claude and carat's tools, behind an "Execute Workflow" trigger. n8n
#   runs a called workflow's published version only, so it is always published; it listens to
#   nothing itself.

data "external" "travel_folders" {
  program = ["${path.module}/scripts/imap-folders.sh"]
  query = {
    host = "imap.domeneshop.no"
    root = "INBOX/Travels"
  }
}

locals {
  # INBOX/Travels and every folder below it, as the server names them, then Sent: what the user
  # sends. Most sent mail is not about travel,
  # but all of it goes to Claude, which answers "No change" for those. Each folder is one IMAP
  # connection, kept open while "Travel mail in" is published.
  carat_mail_folders = concat(jsondecode(data.external.travel_folders.result.folders), ["Sent"])

  carat_mail_triggers = [
    for i, folder in local.carat_mail_folders : {
      name        = "New mail: ${folder}"
      type        = "n8n-nodes-base.emailReadImap"
      typeVersion = 2.2
      position    = [0, i * 200]
      parameters = {
        mailbox = folder
        # Leave the message as it is: read or not, it is taken once, by its UID.
        postProcessAction = "nothing"
        format            = "simple"
        # PDF attachments go to the agent (passthroughBinaryPdfs).
        downloadAttachments = true
        options = {
          # Every message, read or not; trackLastMessageId keeps it to those after the last one seen.
          customEmailConfig  = "[\"ALL\"]"
          trackLastMessageId = true
        }
      }
      credentials = { imap = { id = n8n_credential.imap.id, name = n8n_credential.imap.name } }
    }
  ]

  # Generic on purpose: what carat records, and how, Claude learns from the descriptions of carat's
  # tools, which its MCP server sends.
  # What Claude Haiku sorts emails by, before the agent (here and in the audit). Generic here: the
  # specifics are in secrets.sops.yaml (carat_audit_hints), as the classifier has no tools to learn from.
  carat_classifier = <<-EOT
    An email the user received or sent (its attachments are not shown: a short email announcing an attached document is judged by what it announces). Relevant: it states something the user's travel tracker would record, as described below. Not relevant: newsletters, offers, surveys, and anything without such a fact. Marketing is never relevant, even when it mentions points, prices or destinations: only an email about the user's own booking, trip, account or purchase can be.

    ${var.carat_audit_hints}
  EOT

  carat_mail_system_message = <<-EOT
    You keep carat, the user's travel tracker, up to date from their emails. Carat's tools, and their descriptions, tell you what it records and how. The email's PDF attachments are given to you as documents: read them too.

    Most emails come from the user's travel folders. Some are emails the user sent (their own address in From). Most sent emails are not about travel; and a request the user sent is not yet a fact: record only what has been confirmed, not what they asked for.

    For each email:
    - Decide first whether it holds anything carat records. If not, answer "No change" and why, in one line.
    - Read carat before any change, and look for what the email describes. If it is already there and right, change nothing; if it is there but differs, update it. Never record the same thing twice.
    - Something cancelled is removed; something changed is updated, not added again.
    - Record only what the email states. Where it leaves out a detail a tool needs, use what the tools offer to work it out, or leave it out, and say so.
    - Dates in emails are local to the place they describe; the email's own date is only when it was sent.

    Write no text until your final answer: until then, only call tools. If you need to know more, call a tool rather than saying what you would look at: a reply without a tool call ends your work. If no tool can give you what you need, say so in your final answer instead of guessing. Do not include internal or system XML tags in your response.
    When you call a tool, leave out the optional arguments you do not need: never pass null or an empty string for them. Dates are YYYY-MM-DD.

    End with a short summary of what you changed in carat (or "No change"), naming the email.
  EOT
}

resource "n8n_workflow" "carat_mail_in" {
  name = "Travel mail in"

  nodes = jsonencode(concat(local.carat_mail_triggers, [
    {
      name        = "Carat from travel mail"
      type        = "n8n-nodes-base.executeWorkflow"
      typeVersion = 1.2
      position    = [320, 0]
      parameters = {
        source     = "database"
        workflowId = { __rl = true, mode = "id", value = n8n_workflow.carat_mail.id }
        # One run of the agent per message.
        mode = "each"
        workflowInputs = {
          mappingMode           = "defineBelow"
          value                 = {}
          matchingColumns       = []
          schema                = []
          attemptToConvertTypes = false
          convertFieldsToString = true
        }
        options = { waitForSubWorkflow = true }
      }
    },
  ]))

  connections = jsonencode({
    for t in local.carat_mail_triggers : t.name => { main = [[{ node = "Carat from travel mail", type = "main", index = 0 }]] }
  })

  settings = jsonencode({ executionOrder = "v1" })

  # The triggers watch their folders while published. At first publication, each takes the mail that
  # arrived that day (n8n's time zone), then every message after the last one it saw.
  published = true
}

variable "carat_audit_hints" {
  description = "What makes an email relevant to carat, for the classifiers in front of the agents (kept out of the repo)"
  type        = string
  sensitive   = true
}

resource "n8n_workflow" "carat_mail" {
  name = "Carat from travel mail"

  nodes = jsonencode([
    {
      name        = "When called by Travel mail in"
      type        = "n8n-nodes-base.executeWorkflowTrigger"
      typeVersion = 1.1
      position    = [0, 0]
      # The message as the IMAP trigger gave it.
      parameters = { inputSource = "passthrough" }
    },
    {
      name        = "Email for the agent"
      type        = "n8n-nodes-base.set"
      typeVersion = 3.4
      position    = [160, 0]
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
      position    = [240, 0]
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
      # Claude Haiku sorts the email first, from its text: only those that may concern carat reach the
      # agent. Attachments are not shown to it, which keeps it cheap (the instructions cover a short
      # email announcing an attached document).
      name        = "Relevant?"
      type        = "@n8n/n8n-nodes-langchain.textClassifier"
      typeVersion = 1.1
      position    = [320, 0]
      parameters = {
        inputText = "=From: {{ $json.sender }}\nTo: {{ $json.recipient }}\nDate: {{ $json.date }}\nSubject: {{ $json.subject }}\n\n{{ $json.body.slice(0, 4000) }}"
        categories = {
          categories = [
            { category = "relevant", description = local.carat_classifier },
            { category = "not relevant", description = "Anything else." },
          ]
        }
        # Neither category: to the agent all the same (output "other"), rather than dropped.
        options = { fallback = "other" }
      }
    },
    {
      name        = "Claude Haiku"
      type        = "@n8n/n8n-nodes-langchain.lmChatAnthropic"
      typeVersion = 1.6
      position    = [320, 220]
      parameters = {
        model   = { __rl = true, mode = "id", value = "claude-haiku-5-5" }
        options = { maxTokensToSample = 2000, thinkingMode = "adaptive", effort = "medium" }
      }
      credentials = { anthropicApi = { id = n8n_credential.anthropic.id, name = n8n_credential.anthropic.name } }
    },
    {
      name        = "AI Agent"
      type        = "@n8n/n8n-nodes-langchain.agent"
      typeVersion = 3.1
      position    = [320, 0]
      # Now and then the API refuses a thinking block that n8n's agent sends back altered ("bound to
      # a different conversation"): try again.
      retryOnFail      = true
      maxTries         = 3
      waitBetweenTries = 2000
      parameters = {
        promptType = "define"
        text       = "=From: {{ $json.sender }}\nTo: {{ $json.recipient }}\nDate: {{ $json.date }}\nSubject: {{ $json.subject }}\n\n{{ $json.body }}"
        options = {
          systemMessage = local.carat_mail_system_message
          # The message's PDF attachments go to Claude as documents; other attachments do not.
          passthroughBinaryPdfs = true
          # 25 rather than 10: n8n sometimes hands carat a malformed optional date, which carat
          # refuses; Claude then calls again without it, and each refusal costs a step.
          maxIterations = 25
        }
      }
    },
    {
      name        = "Anthropic Chat Model"
      type        = "@n8n/n8n-nodes-langchain.lmChatAnthropic"
      typeVersion = 1.6
      position    = [240, 220]
      parameters = {
        # Opus 5 without thinking, not Opus 5.6: n8n's agent keeps one thinking block per turn when it
        # sends the conversation back, and the 5.5 and 5.6 models' turns often hold several (their
        # progress notes): the API refuses them ("bound to a different conversation"). Without
        # thinking there is nothing to alter. (Opus 5 accepts thinking off at effort high or below:
        # n8n sends no effort, so the default, high.)
        model = { __rl = true, mode = "id", value = "claude-opus-5" }
        options = {
          maxTokensToSample = 16000
          thinkingMode      = "disabled"
        }
      }
      credentials = { anthropicApi = { id = n8n_credential.anthropic.id, name = n8n_credential.anthropic.name } }
    },
    {
      name        = "Carat"
      type        = "@n8n/n8n-nodes-langchain.mcpClientTool"
      typeVersion = 1.4
      position    = [400, 220]
      parameters = {
        endpointUrl     = "https://carat.karlsen.app/mcp"
        serverTransport = "httpStreamable"
        authentication  = "bearerAuth"
        include         = "all"
      }
      credentials = { httpBearerAuth = { id = n8n_credential.carat.id, name = n8n_credential.carat.name } }
    },
  ])

  connections = jsonencode({
    "When called by Travel mail in" = { main = [[{ node = "Email for the agent", type = "main", index = 0 }]] }
    "Email for the agent"           = { main = [[{ node = "PDFs by their name", type = "main", index = 0 }]] }
    "PDFs by their name"            = { main = [[{ node = "Relevant?", type = "main", index = 0 }]] }
    # Outputs: relevant, not relevant (the end), other (to the agent: better one call too many).
    "Relevant?" = { main = [
      [{ node = "AI Agent", type = "main", index = 0 }],
      [],
      [{ node = "AI Agent", type = "main", index = 0 }],
    ] }
    "Claude Haiku"         = { ai_languageModel = [[{ node = "Relevant?", type = "ai_languageModel", index = 0 }]] }
    "Anthropic Chat Model" = { ai_languageModel = [[{ node = "AI Agent", type = "ai_languageModel", index = 0 }]] }
    "Carat"                = { ai_tool = [[{ node = "AI Agent", type = "ai_tool", index = 0 }]] }
  })

  settings = jsonencode({ executionOrder = "v1" })

  # Called workflows run in their published version only. It starts nothing by itself.
  published = true
}

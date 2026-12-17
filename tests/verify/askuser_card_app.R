# Fixture for verify_askuser_card.R (0.5.8.9059): the answered AskUserQuestion card.
# Live: the handler asks, waits for the answer, then sends the CLI's structured
# result (questions/answers/annotations, as `tool_use_result` arrives from the SDK).
# Message "decline" asks once more and answers with the CLI's rejection text.
# History threads use the tool_result texts the CLI writes to transcripts.
library(shiny)
library(shinyAssistantUI)
library(coro)
`%||%` <- function(x, y) if (is.null(x)) y else x

qs <- list(
  list(question = "Fav color?", header = "Color", multiSelect = FALSE,
       options = list(list(label = "Red"), list(label = "Blue"))),
  list(question = "Which langs?", header = "Langs", multiSelect = TRUE,
       options = list(list(label = "R"), list(label = "Python"), list(label = "Go")))
)
REJECTED <- paste(
  "The user doesn't want to proceed with this tool use. The tool use was rejected",
  "(eg. if it was a file edit, the new_string was NOT written to the file). STOP what you are doing."
)

handler <- coro::async(function(message, on_chunk, on_done, on_tool_call,
                                on_tool_result, wait_for_approval, ...) {
  tcid <- paste0("ask-", as.integer(Sys.time()), "-", sample.int(1e6, 1))
  on_chunk("asking...\n")
  args <- list(questions = qs)
  on_tool_call(tcid, "AskUserQuestion", args,
               annotations = list(requiresApproval = TRUE))
  decision <- await(wait_for_approval(tcid))
  if (isTRUE(decision$approved)) {
    answers <- decision$answers %||% list()
    # The CLI joins multi-select answers into one string.
    answers <- lapply(answers, function(a) if (length(a) > 1L) paste(a, collapse = ", ") else a)
    on_tool_result(tcid, list(
      questions = qs, answers = answers,
      annotations = list("Fav color?" = list(notes = "match the logo"))
    ), is_error = FALSE)
  } else {
    on_tool_result(tcid, REJECTED, is_error = TRUE)
  }
  on_chunk("LIVE_DONE"); on_done()
})

hist_tool <- function(id, result, is_error = FALSE, approval = "approved", answers = NULL) {
  args <- list(questions = qs)
  if (!is.null(answers)) args$answers <- answers
  list(type = "tool-call", toolCallId = id, toolName = "AskUserQuestion", args = args,
       argsText = as.character(jsonlite::toJSON(args, auto_unbox = TRUE)),
       result = result, isError = is_error,
       artifact = list(isError = is_error, approvalResult = approval))
}
history <- list(
  "h-text" = list(title = "Hist text", tool = hist_tool("h-text-tool",
    'Your questions have been answered: "Fav color?"="Red", "Which langs?"="Python, Go". You can now continue with these answers in mind.')),
  "h-declined" = list(title = "Hist declined", tool = hist_tool("h-declined-tool",
    REJECTED, is_error = TRUE, approval = "denied")),
  "h-differs" = list(title = "Hist differs", tool = hist_tool("h-differs-tool",
    'The user answered: "Fav color?"="Red". Read the answers carefully and follow what they actually say.',
    answers = list("Fav color?" = "Blue"))),
  "h-other" = list(title = "Hist other", tool = hist_tool("h-other-tool",
    'Your questions have been answered: "Fav color?"="Teal" user notes: darker please, "Which langs?"="R, Rust". You can now continue with these answers in mind.'))
)

ui <- assistantUIPage(div(style = "width: 680px;", assistantUIOutput("chat", height = "80vh")))
server <- function(input, output, session) {
  ctrl <- assistantUIServer(
    "chat",
    handler = handler,
    persistence = "server",
    show_thread_list = TRUE,
    on_session_load = function(session_id, thread_id, send_thread, ...) {
      h <- history[[session_id]]
      if (is.null(h)) return(invisible(NULL))
      send_thread(messages = list(
        list(id = paste0(session_id, "-u"), role = "user",
             content = list(list(type = "text", text = h$title))),
        list(id = paste0(session_id, "-a"), role = "assistant",
             status = list(type = "complete", reason = "stop"),
             content = list(h$tool, list(type = "text", text = paste("LOADED", session_id))))
      ), has_more = FALSE)
    }
  )
  session$onFlushed(function() {
    now <- as.numeric(Sys.time()) * 1000
    ctrl$send_sessions(list(sessions = unname(lapply(names(history), function(id) {
      list(id = id, title = history[[id]]$title, preview = history[[id]]$title, createdAt = now)
    }))))
  }, once = TRUE)
}
shinyApp(ui, server)

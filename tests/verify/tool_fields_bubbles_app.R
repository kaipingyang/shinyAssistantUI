# Fixture for verify_tool_fields_bubbles.R (0.5.8.9012). No AI provider.
# "tools": a SendMessage call, an MCP-like unknown tool with nested args and an
# object result, a TaskStop call. History "Long History": 200 rows with long user
# prompts every few turns (for the collapsed-bubble wheel-scroll probe).
library(shiny)
library(shinyAssistantUI)

handler <- function(message, on_chunk, on_done, on_tool_call, on_tool_result, ...) {
  step <- trimws(paste(unlist(message), collapse = " "))
  call <- function(id, name, args, result, annotations = list(defaultOpen = TRUE)) {
    on_tool_call(id, name, args = args, annotations = annotations)
    on_tool_result(id, result)
  }
  if (identical(step, "tools")) {
    call("sm-1", "SendMessage", list(
      to = "researcher", message = "Please **check** the build logs\n\n- step one\n- step two",
      summary = "check build logs", content = "Please **check** the build logs",
      recipient = "researcher", recipient_kind = "agent", type = "message"
    ), '{"success":true,"message":"Message sent to researcher\'s inbox"}')
    call("mcp-1", "mcp__docs__search", list(
      query = "htmlwidgets", limit = 5L,
      filters = list(lang = "R", tags = list("shiny", "widgets")),
      notes = paste(sprintf("note line %d", 1:12), collapse = "\n")
    ), '{"status":"ok","count":2,"hits":[{"id":1},{"id":2}]}')
    call("ts-1", "TaskStop", list(task_id = "bg-123"), "Stopped task bg-123")
    on_chunk("DONE_TOOLS")
    on_done()
    return(invisible(NULL))
  }
  on_chunk(paste("Echo:", substr(step, 1, 40)))
  on_done()
}

text_message <- function(id, role, text) {
  m <- list(id = id, role = role, content = list(list(type = "text", text = text)))
  if (identical(role, "assistant")) m$status <- list(type = "complete", reason = "stop")
  m
}
long_prompt <- function(i) paste(sprintf("HISTORY_PROMPT_%03d line %d of a long pasted log", i, 1:16), collapse = "\n")
history <- unlist(lapply(seq_len(100L), function(i) list(
  text_message(sprintf("h-u%03d", i), "user",
               if (i %% 3L == 0L) long_prompt(i) else sprintf("short prompt %03d", i)),
  text_message(sprintf("h-a%03d", i), "assistant",
               paste(sprintf("Answer %03d paragraph %d with enough words to wrap.", i, 1:3), collapse = "\n\n"))
)), recursive = FALSE)

ui <- bslib::page_fluid(
  tags$style("html,body,.container-fluid{margin:0;padding:0}"),
  assistantUIOutput("chat", height = "100vh")
)
server <- function(input, output, session) {
  controls <- assistantUIServer(
    "chat", handler = handler, show_thread_list = TRUE, persistence = "client",
    on_session_load = function(session_id, thread_id, send_thread, cursor = NULL, limit = 50L, ...) {
      send_thread(history, cursor = NULL, has_more = FALSE)
      invisible(NULL)
    }
  )
  session$onFlushed(function() {
    controls$send_sessions(list(sessions = list(
      list(id = "long-history", title = "Long History", createdAt = "2026-12-01T00:00:00Z")
    )))
  }, once = TRUE)
}
shinyApp(ui, server)

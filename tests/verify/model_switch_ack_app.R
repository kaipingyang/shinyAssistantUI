# Model switching acknowledgement fixture.
#
# MODEL_SWITCH_ACK_FAKE=1 (used by verify_model_switch_ack.R): a scripted local
# client replaces the SDK client, so no CLI is started and no model is contacted.
#   sonnet -> acknowledged after 0.3 s
#   opus   -> rejected by the backend
#   haiku  -> acknowledged late (after 3 s); a submit meanwhile waits for it
# Otherwise this is the original real-Claude fixture (verify_model_switch_ack.py);
# verification prompts use synthetic markers only.
suppressMessages({
  library(shiny)
  library(shinyAssistantUI)
  library(ClaudeAgentSDK)
})
fake <- identical(Sys.getenv("MODEL_SWITCH_ACK_FAKE"), "1")
if (!fake) try(readRenviron("~/.Renviron"), silent = TRUE)

if (fake) {
  ack_log <- Sys.getenv("MODEL_SWITCH_ACK_LOG", tempfile(fileext = ".log"))
  note <- function(...) cat(paste0(..., "\n"), file = ack_log, append = TRUE)
  new_fake_client <- function(options) {
    client <- new.env(parent = emptyenv())
    queue <- list()
    sid <- paste0("fake-model-session-", as.integer(stats::runif(1, 1, 1e6)))
    note("CLIENT model=", options$model %||% "default")
    client$connect <- function(...) invisible(NULL)
    client$disconnect <- function(...) invisible(NULL)
    client$deny_tool <- function(...) invisible(NULL)
    client$approve_tool <- function(...) invisible(NULL)
    client$interrupt <- function(...) invisible(NULL)
    client$get_server_info <- function() list(commands = list(), output_styles = list())
    client$poll_messages <- function() { current <- queue; queue <<- list(); current }
    client$send <- function(content) {
      note("SEND")
      queue <<- c(queue, list(
        ClaudeAgentSDK::AssistantMessage(
          content = list(ClaudeAgentSDK::TextBlock("MODEL_SWITCH_ACK_OK")),
          model = "fake-model", session_id = sid
        ),
        ClaudeAgentSDK::ResultMessage(
          subtype = "success", duration_ms = 1, duration_api_ms = 1, is_error = FALSE,
          num_turns = 1, session_id = sid, result = "MODEL_SWITCH_ACK_OK",
          stop_reason = "end_turn"
        )
      ))
      invisible(NULL)
    }
    client$set_model_async <- function(model, timeout_ms = 30000L,
                                       on_fulfilled = NULL, on_rejected = NULL) {
      note("SET_MODEL ", model)
      if (identical(model, "opus")) {
        later::later(function() on_rejected(simpleError("Backend rejected model opus")), 0.2)
      } else {
        delay <- if (identical(model, "haiku")) 3 else 0.3
        later::later(function() { note("ACK ", model); on_fulfilled(list()) }, delay)
      }
      invisible("model-request")
    }
    client
  }
  utils::assignInNamespace(".new_claude_client", new_fake_client, "shinyAssistantUI")
}

map_path <- Sys.getenv("MODEL_SWITCH_ACK_MAP", tempfile(fileext = ".rds"))
handler <- make_claude_handler(
  options = ClaudeAgentSDK::ClaudeAgentOptions(
    cwd = tempdir(),
    permission_mode = if (fake) "default" else "bypassPermissions",
    include_partial_messages = TRUE
  ),
  session_map_path = map_path
)

ui <- assistantUIPage(
  tags$head(tags$link(rel = "icon", href = "data:,")),
  assistantUIOutput("chat", height = "100vh"),
  title = "model switch acknowledgement verification"
)
server <- function(input, output, session) {
  assistantUIServer("chat", handler = handler)
}
shinyApp(ui, server)

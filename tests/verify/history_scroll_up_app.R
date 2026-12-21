# Fixture for verify_history_scroll_up.R (0.5.9.9000). One session: the real
# make_claude_session_loader() over a synthetic transcript prepared by the gate in a
# temporary HOME (long runs of single-tool Bash messages, image Reads, short texts).
library(shiny)
library(shinyAssistantUI)

scroll_project <- Sys.getenv("AUI_SCROLL_PROJECT")
session_id <- Sys.getenv("AUI_SCROLL_SESSION")
stopifnot(nzchar(scroll_project), nzchar(session_id), dir.exists(file.path(Sys.getenv("HOME"), ".claude")))

handler <- function(message, on_chunk, on_done, ...) { on_chunk(paste("Echo:", message)); on_done() }

ui <- bslib::page_fluid(assistantUIOutput("chat", height = "760px"))
server <- function(input, output, session) {
  real <- make_claude_session_loader(file.path(tempdir(), "scroll-map.rds"))
  api <- assistantUIServer(
    "chat", handler, persistence = "server", show_thread_list = TRUE,
    on_session_load = function(session_id, thread_id, send_thread, cursor = NULL,
                               limit = 50L, project = NULL, on_status = NULL) {
      real(session_id, thread_id, send_thread, cursor = cursor, limit = limit,
           project = scroll_project, on_status = on_status)
    }
  )
  session$onFlushed(function() {
    api$send_sessions(list(sessions = list(list(id = session_id, title = "Scroll history"))))
  }, once = TRUE)
}
shinyApp(ui, server)

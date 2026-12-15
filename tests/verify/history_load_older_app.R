# Fixture for verify_history_load_older.R (0.5.8.9036). Sessions:
# - "Big growing": the real make_claude_session_loader() over a synthetic large
#   transcript (HOME is a temporary directory prepared by the gate, with an old
#   pre-9027 sidecar); the gate appends turns between older pages.
# - "Slow older": the older page arrives after the browser's 15 s wait.
# - "Failing older": the first older page reports "index-failed"; Retry works.
library(shiny)
library(shinyAssistantUI)

older_project <- Sys.getenv("AUI_OLDER_PROJECT")
big_id <- Sys.getenv("AUI_OLDER_SESSION")
stopifnot(nzchar(older_project), nzchar(big_id), dir.exists(file.path(Sys.getenv("HOME"), ".claude")))

page <- function(tag) list(
  list(id = paste0("h-", tag, "-u"), role = "user", content = list(list(type = "text", text = paste("Question", tag)))),
  list(id = paste0("h-", tag, "-a"), role = "assistant", status = list(type = "complete", reason = "stop"),
       content = list(list(type = "text", text = paste("PAGE", tag, "ARRIVED"))))
)
sessions <- c("Big growing" = big_id, "Slow older" = "slow-older", "Failing older" = "failing-older")
failed_once <- FALSE

handler <- function(message, on_chunk, on_done, ...) { on_chunk(paste("Echo:", message)); on_done() }

ui <- bslib::page_fluid(assistantUIOutput("chat", height = "700px"))
server <- function(input, output, session) {
  real <- make_claude_session_loader(file.path(tempdir(), "older-map.rds"))
  api <- assistantUIServer(
    "chat", handler, persistence = "server", show_thread_list = TRUE,
    on_session_load = function(session_id, thread_id, send_thread, cursor = NULL,
                               limit = 50L, project = NULL, on_status = NULL) {
      if (identical(session_id, big_id)) {
        return(real(session_id, thread_id, send_thread, cursor = cursor, limit = limit,
                    project = older_project, on_status = on_status))
      }
      if (is.null(cursor)) return(send_thread(page("NEWEST"), cursor = "older-1", has_more = TRUE))
      if (identical(session_id, "slow-older")) {
        later::later(function() send_thread(page("SLOW"), cursor = NULL, has_more = FALSE), 19)
        return(invisible(NULL))
      }
      if (!failed_once) {
        failed_once <<- TRUE
        return(send_thread(list(), cursor = cursor, has_more = TRUE, error = "index-failed"))
      }
      send_thread(page("RETRIED"), cursor = NULL, has_more = FALSE)
    }
  )
  session$onFlushed(function() {
    api$send_sessions(list(sessions = lapply(names(sessions), function(title) {
      list(id = sessions[[title]], title = title)
    })))
  }, once = TRUE)
}
shinyApp(ui, server)

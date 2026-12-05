# Fixture for verify_history_stall.R (Plan 193): history replies that arrive after
# the browser's 15 s initial wait (R busy with a large transcript or another reply).
library(shiny)
library(shinyAssistantUI)

page <- function(tag) list(
  list(id = paste0("h-", tag, "-u"), role = "user", content = list(list(type = "text", text = paste("Question", tag)))),
  list(id = paste0("h-", tag, "-a"), role = "assistant", status = list(type = "complete", reason = "stop"),
       content = list(list(type = "text", text = paste("HISTORY", tag, "ARRIVED"))))
)
sessions <- c("Slow silent" = "slow-silent", "Slow reading" = "slow-reading", "Fast" = "fast")

handler <- function(message, on_chunk, on_done, ...) { on_chunk(paste("Echo:", message)); on_done() }

ui <- bslib::page_fluid(assistantUIOutput("chat", height = "600px"))
server <- function(input, output, session) {
  api <- assistantUIServer(
    "chat", handler, persistence = "server", show_thread_list = TRUE,
    on_session_load = function(session_id, thread_id, send_thread, cursor = NULL,
                               limit = 50L, project = NULL, on_status = NULL) {
      if (identical(session_id, "fast")) return(send_thread(page("FAST")))
      if (identical(session_id, "slow-reading") && is.function(on_status)) {
        on_status("history-reading", "Reading a large conversation history…")
      }
      tag <- if (identical(session_id, "slow-reading")) "READING" else "SILENT"
      later::later(function() send_thread(page(tag)), 19)
      invisible(NULL)
    }
  )
  session$onFlushed(function() {
    api$send_sessions(list(sessions = lapply(names(sessions), function(title) {
      list(id = sessions[[title]], title = title)
    })))
  }, once = TRUE)
}
shinyApp(ui, server)

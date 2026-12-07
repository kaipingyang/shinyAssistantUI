# Screenshot fixture (scene 5, large history). Modelled on
# tests/verify/large_history_sync_app.R: the installed package's Claude session
# loader over small synthetic transcripts in an isolated CLAUDE_CONFIG_DIR, with the
# OPT-012 test seams (background-index threshold + worker delay) so the
# "Indexing large conversation history" placeholder shows without a 300 MB file.
# Never contacts a model provider.
suppressPackageStartupMessages({
  library(shiny)
  library(shinyAssistantUI)
})
stopifnot(nzchar(Sys.getenv("CLAUDE_CONFIG_DIR")), nzchar(Sys.getenv("AUI_LARGE_HISTORY_INDEX_DIR")))
options(
  shinyAssistantUI.history_index_dir = Sys.getenv("AUI_LARGE_HISTORY_INDEX_DIR"),
  shinyAssistantUI.history_index_worker_delay =
    as.numeric(Sys.getenv("AUI_LARGE_HISTORY_WORKER_DELAY", "3")),
  shinyAssistantUI.history_index_background_bytes =
    as.numeric(Sys.getenv("AUI_LARGE_HISTORY_BACKGROUND_BYTES", "2000"))
)
sessions <- jsonlite::fromJSON(Sys.getenv("AUI_LARGE_HISTORY_SESSIONS"), simplifyVector = FALSE)
session_map <- file.path(Sys.getenv("AUI_LARGE_HISTORY_INDEX_DIR"), "session-map.rds")
# Older pages load automatically once the user scrolls near the top, so the
# "Load older" control is only on screen while a page is in flight. Delaying older
# pages (fixture-side only) keeps it on screen long enough to photograph.
older_delay <- as.numeric(Sys.getenv("AUI_LARGE_HISTORY_OLDER_DELAY", "4"))
base_loader <- make_claude_session_loader(session_map)
session_loader <- function(session_id, thread_id, send_thread, cursor = NULL, ...) {
  if (is.null(cursor) || older_delay <= 0) {
    return(base_loader(session_id, thread_id, send_thread, cursor = cursor, ...))
  }
  args <- list(...)
  later::later(function() {
    do.call(base_loader, c(list(session_id, thread_id, send_thread, cursor = cursor), args))
  }, older_delay)
  invisible(NULL)
}

ui <- bslib::page_fillable(
  padding = 0,
  assistantUIOutput("chat", height = "100vh")
)

server <- function(input, output, session) {
  controls <- assistantUIServer(
    "chat",
    handler = function(message, thread_id, on_chunk, on_done, ...) {
      on_chunk("Noted. The quarter-on-quarter comparison above still holds.")
      on_done()
    },
    show_thread_list = TRUE,
    persistence = "server",
    dark_mode = "auto",
    on_session_load = session_loader
  )
  session$onFlushed(function() {
    controls$send_sessions(list(sessions = sessions))
  }, once = TRUE)
}

shinyApp(ui, server)

# Fixture: the addin's native folder picker path. The pick observer blocks like
# rstudioapi::selectDirectory() (AUI_PICK_BLOCK seconds), then pushes :working-dir and
# :sessions from inside that observer, exactly as R/addin.R apply_working_dir() does.
# AUI_PICK_DEFER=1 uses shinyAssistantUI:::.addin_defer_to_next_tick for the push.
library(shiny)
library(shinyAssistantUI)

handler <- function(message, thread_id, on_chunk, on_done, ...) { on_chunk("ok"); on_done() }
sessions_for <- function(d) list(list(
  id = if (grepl("dir-B", d, fixed = TRUE)) "11111111-1111-1111-1111-11110000000B" else "11111111-1111-1111-1111-11110000000A",
  title = paste(basename(d), "session"), preview = "", createdAt = NULL))

block <- as.numeric(Sys.getenv("AUI_PICK_BLOCK", "1.5"))
defer <- identical(Sys.getenv("AUI_PICK_DEFER"), "1")

ui <- fluidPage(assistantUIOutput("chat", height = "100vh"))
server <- function(input, output, session) {
  dir_state <- new.env(parent = emptyenv())
  dir_state$cwd <- "/tmp/wd/dir-A"
  ctrl <- NULL
  apply_working_dir <- function(nd) {
    if (identical(nd, dir_state$cwd)) return(invisible(nd))
    dir_state$cwd <- nd
    push <- function() {
      ctrl$send_working_dir(nd, list(nd))
      ctrl$send_sessions(list(sessions = sessions_for(nd)))
    }
    if (defer) shinyAssistantUI:::.addin_defer_to_next_tick(push, session = session) else push()
    invisible(nd)
  }
  ctrl <- assistantUIServer(
    "chat", handler = handler, show_thread_list = TRUE, persistence = "server",
    working_dir = dir_state$cwd, native_picker = TRUE,
    on_pick_working_dir = function() {
      Sys.sleep(block)                      # the modal folder dialog
      next_dir <- if (grepl("dir-A", dir_state$cwd, fixed = TRUE)) "/tmp/wd/dir-B" else "/tmp/wd/dir-A"
      apply_working_dir(next_dir)
    }
  )
  shiny::observe({ ctrl$send_sessions(list(sessions = sessions_for(isolate(dir_state$cwd)))) })
}
shinyApp(ui, server)

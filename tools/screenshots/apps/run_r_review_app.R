# Screenshot fixture (scene 3, run_r output review). Modelled on
# tests/verify/run_r_review_app.R: the installed package's real review service,
# nanonext endpoint and session binding. The driver plays the Claude CLI and calls
# the real run_r MCP stdio subprocess. No AI provider.
suppressPackageStartupMessages({
  library(shiny)
  library(shinyAssistantUI)
})
`%||%` <- function(x, y) if (is.null(x)) y else x

review_url <- Sys.getenv("AUI_REVIEW_URL")
thread_file <- Sys.getenv("AUI_THREAD_FILE")
stopifnot(nzchar(review_url), nzchar(thread_file))

service <- shinyAssistantUI:::.new_run_r_review_service(
  enabled = function() shinyAssistantUI:::.read_run_r_output_review_enabled(),
  timeout = 600
)
endpoint <- shinyAssistantUI:::.start_run_r_review_server(review_url, service)
stopifnot(!is.null(endpoint))
onStop(function() endpoint$close())
bindings <- new.env(parent = emptyenv())

ui <- assistantUIPage(
  tags$head(tags$link(rel = "icon", href = "data:,")),
  assistantUIOutput("chat", height = "100vh")
)

server <- function(input, output, session) {
  key <- paste0("s", as.integer(runif(1, 1, 1e9)))
  binding <- shinyAssistantUI:::.bind_run_r_review(
    service, session, "chat_input",
    on_enabled_changed = function(enabled) {
      for (name in ls(bindings)) get(name, envir = bindings)$broadcast_enabled(enabled)
    }
  )
  assign(key, binding, envir = bindings)
  session$onSessionEnded(function() rm(list = key, envir = bindings))

  handler <- function(message, on_chunk, on_done, thread_id = NULL, ...) {
    writeLines(as.character(thread_id %||% ""), thread_file)
    on_chunk(paste(
      "I'll summarise `mpg` in your R session with `run_r`.",
      "You will see the output first and decide whether to share it."))
    on_done()
    invisible(NULL)
  }
  attr(handler, "ui_addons") <- list(runROutputReview = binding$config)
  assistantUIServer("chat", handler = handler, show_thread_list = FALSE, dark_mode = "auto")
}

shinyApp(ui, server)

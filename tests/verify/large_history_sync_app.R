# Plan 173 / OPT-002 fixture: the installed package's Claude session loader and
# index-backed reconciler snapshot reader over a synthetic large transcript in an
# isolated CLAUDE_CONFIG_DIR. Never contacts a model provider.
suppressPackageStartupMessages({
  library(shiny)
  library(shinyAssistantUI)
})

expected_package <- "/home/kaiping.yang/R/x86_64-pc-linux-gnu-library/4.4/shinyAssistantUI"
stopifnot(identical(
  normalizePath(find.package("shinyAssistantUI"), winslash = "/", mustWork = TRUE),
  expected_package
))
stopifnot(nzchar(Sys.getenv("CLAUDE_CONFIG_DIR")), nzchar(Sys.getenv("AUI_LARGE_HISTORY_INDEX_DIR")))
options(shinyAssistantUI.history_index_dir = Sys.getenv("AUI_LARGE_HISTORY_INDEX_DIR"))
session_id <- Sys.getenv("AUI_LARGE_HISTORY_SESSION")
session_map <- file.path(Sys.getenv("AUI_LARGE_HISTORY_INDEX_DIR"), "session-map.rds")
ns <- asNamespace("shinyAssistantUI")

ui <- bslib::page_fillable(
  tags$div(
    style = "position:fixed;left:-10000px;top:0;width:1px;height:1px;overflow:hidden",
    tags$span(id = "heartbeat-gap", textOutput("gap", inline = TRUE)),
    tags$span(id = "reconcile-result", textOutput("reconcile", inline = TRUE))
  ),
  assistantUIOutput("chat", height = "100vh")
)

server <- function(input, output, session) {
  # Event-loop stall probe: the largest gap between 200 ms ticks.
  last_tick <- Sys.time()
  max_gap <- reactiveVal(0)
  observe({
    invalidateLater(200)
    now <- Sys.time()
    gap <- as.numeric(difftime(now, last_tick, units = "secs"))
    last_tick <<- now
    if (gap > isolate(max_gap())) max_gap(gap)
  })
  output$gap <- renderText(sprintf("%.3f", max_gap()))
  outputOptions(output, "gap", suspendWhenHidden = FALSE)

  reader <- ns$.new_claude_history_snapshot_reader(
    fallback = function(...) stop("SDK full parse must not run in this gate")
  )
  reconcile_text <- reactiveVal("")
  output$reconcile <- renderText(reconcile_text())
  outputOptions(output, "reconcile", suspendWhenHidden = FALSE)
  # The gate triggers one reconciler snapshot read per value change.
  observeEvent(input$reconcile_probe, {
    started <- Sys.time()
    outcome <- tryCatch({
      messages <- reader("probe-thread", session_id, NULL)
      ids <- vapply(messages, function(message) as.character(message$id %||% ""), character(1))
      sprintf("%s|ok|%.3f|%d|%s", input$reconcile_probe, as.numeric(difftime(Sys.time(), started, units = "secs")),
              length(messages), utils::tail(ids, 1L))
    }, error = function(error) {
      sprintf("%s|error|%.3f|%s|%s", input$reconcile_probe, as.numeric(difftime(Sys.time(), started, units = "secs")),
              paste(class(error), collapse = ","), conditionMessage(error))
    })
    reconcile_text(outcome)
  })

  controls <- assistantUIServer(
    "chat",
    handler = function(message, on_chunk, on_done, ...) {
      on_chunk("unused")
      on_done()
    },
    show_thread_list = TRUE,
    persistence = "server",
    on_session_load = make_claude_session_loader(session_map)
  )
  session$onFlushed(function() {
    controls$send_sessions(list(sessions = list(list(
      id = session_id,
      title = "Large History Fixture",
      preview = "synthetic large transcript",
      createdAt = "2026-11-30T00:00:00Z"
    ))))
  }, once = TRUE)
}

shinyApp(ui, server)

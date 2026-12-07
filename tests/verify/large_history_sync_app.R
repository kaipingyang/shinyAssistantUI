# Plan 173 / OPT-002 fixture: the installed package's Claude session loader and
# index-backed reconciler snapshot reader over a synthetic large transcript in an
# isolated CLAUDE_CONFIG_DIR. Never contacts a model provider.
suppressPackageStartupMessages({
  library(shiny)
  library(shinyAssistantUI)
})

expected_package <- file.path(Sys.getenv("AUI_VERIFY_LIB", "/home/kaiping.yang/R/x86_64-pc-linux-gnu-library/4.4"), "shinyAssistantUI")
stopifnot(identical(
  normalizePath(find.package("shinyAssistantUI"), winslash = "/", mustWork = TRUE),
  expected_package
))
stopifnot(nzchar(Sys.getenv("CLAUDE_CONFIG_DIR")), nzchar(Sys.getenv("AUI_LARGE_HISTORY_INDEX_DIR")))
options(shinyAssistantUI.history_index_dir = Sys.getenv("AUI_LARGE_HISTORY_INDEX_DIR"))
# OPT-012 test seams: slow the background index worker so a first build outlives
# the loader's 12 s wait, and optionally lower the background threshold.
options(shinyAssistantUI.history_index_worker_delay =
          as.numeric(Sys.getenv("AUI_LARGE_HISTORY_WORKER_DELAY", "0")))
if (nzchar(Sys.getenv("AUI_LARGE_HISTORY_BACKGROUND_BYTES"))) {
  options(shinyAssistantUI.history_index_background_bytes =
            as.numeric(Sys.getenv("AUI_LARGE_HISTORY_BACKGROUND_BYTES")))
}
session_id <- Sys.getenv("AUI_LARGE_HISTORY_SESSION")
switch_session <- Sys.getenv("AUI_LARGE_HISTORY_SWITCH_SESSION")
small_session <- Sys.getenv("AUI_LARGE_HISTORY_SMALL_SESSION")
session_map <- file.path(Sys.getenv("AUI_LARGE_HISTORY_INDEX_DIR"), "session-map.rds")
ns <- asNamespace("shinyAssistantUI")

ui <- bslib::page_fillable(
  tags$div(
    style = "position:fixed;left:-10000px;top:0;width:1px;height:1px;overflow:hidden",
    tags$span(id = "heartbeat-gap", textOutput("gap", inline = TRUE)),
    tags$span(id = "reconcile-result", textOutput("reconcile", inline = TRUE)),
    tags$span(id = "publish-result", textOutput("publish", inline = TRUE))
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

  # OPT-012: the end-of-turn authoritative refresh. A browser turn in the large
  # thread registers its persistent proactive route; the probe then publishes
  # the index-backed reconciler snapshot through it, exactly as the Claude
  # handler's reconciler does after a turn.
  proactive_routes <- new.env(parent = emptyenv())
  publish_text <- reactiveVal("")
  output$publish <- renderText(publish_text())
  outputOptions(output, "publish", suspendWhenHidden = FALSE)
  observeEvent(input$publish_probe, {
    serial <- as.integer(input$publish_probe)
    outcome <- tryCatch({
      route <- get0(session_id, envir = proactive_routes, inherits = FALSE)
      if (!is.function(route)) stop("no proactive route registered")
      messages <- reader(session_id, session_id, NULL)
      page <- attr(messages, "history_page")
      route(messages = messages, revision = serial, after_run_id = NULL)
      sprintf("%d|ok|%d|%s", serial, length(messages), if (isTRUE(page$has_more)) "cursor" else "none")
    }, error = function(error) sprintf("%d|error|%s", serial, conditionMessage(error)))
    publish_text(outcome)
  })

  controls <- assistantUIServer(
    "chat",
    handler = function(message, thread_id, on_chunk, on_done, on_proactive_messages, ...) {
      assign(thread_id, on_proactive_messages, envir = proactive_routes)
      on_chunk("PROBE_REPLY")
      on_done()
    },
    show_thread_list = TRUE,
    persistence = "server",
    on_session_load = make_claude_session_loader(session_map)
  )
  session$onFlushed(function() {
    sessions <- list(list(
      id = session_id,
      title = "Large History Fixture",
      preview = "synthetic large transcript",
      createdAt = "2026-11-30T00:00:00Z"
    ))
    if (nzchar(switch_session)) sessions[[length(sessions) + 1L]] <- list(
      id = switch_session, title = "Switch Indexing Fixture",
      preview = "second never-indexed transcript", createdAt = "2026-11-29T00:00:00Z"
    )
    if (nzchar(small_session)) sessions[[length(sessions) + 1L]] <- list(
      id = small_session, title = "Small Fixture",
      preview = "small transcript", createdAt = "2026-11-28T00:00:00Z"
    )
    controls$send_sessions(list(sessions = sessions))
  }, once = TRUE)
}

shinyApp(ui, server)

# OPT-008 gate fixture: three paged synthetic sessions (no model, no real history).
suppressPackageStartupMessages({
  library(shiny)
  library(shinyAssistantUI)
})

expected_package <- file.path(Sys.getenv("AUI_VERIFY_LIB", "/home/kaiping.yang/R/x86_64-pc-linux-gnu-library/4.4"), "shinyAssistantUI")
stopifnot(identical(
  normalizePath(find.package("shinyAssistantUI"), winslash = "/", mustWork = TRUE),
  expected_package
))

session_messages <- function(prefix, needles = list()) {
  unlist(lapply(seq_len(160L), function(index) {
    answer <- sprintf("%s answer %03d. Ordinary filler text for the turn.", prefix, index)
    key <- as.character(index)
    if (!is.null(needles[[key]])) answer <- paste(answer, needles[[key]])
    list(
      list(id = sprintf("%s-user-%03d", prefix, index), role = "user",
           content = list(list(type = "text", text = sprintf("%s question %03d", prefix, index)))),
      list(id = sprintf("%s-assistant-%03d", prefix, index), role = "assistant",
           content = list(list(type = "text", text = answer)))
    )
  }), recursive = FALSE)
}
histories <- list(
  # Match inside the first (latest) page: messages 271..320 = turns 136..160.
  "jump-sapphire" = session_messages("sapphire", list("140" = "The Sapphire  HERON was seen.")),
  # Match three pages back (turn 100 = message 200; pages 271-320, 221-270, 171-220).
  "jump-cobalt" = session_messages("cobalt", list("100" = "Notes on the cobalt osprey nest.")),
  # Title was renamed: no message contains the query.
  "jump-zircon" = session_messages("zircon")
)

ui <- bslib::page_fillable(
  padding = 0,
  tags$div(
    id = "history-request-count",
    style = "position:fixed;left:-10000px;top:0;width:1px;height:1px;overflow:hidden",
    textOutput("requests")
  ),
  assistantUIOutput("chat", height = "100vh")
)

server <- function(input, output, session) {
  request_count <- reactiveVal(0L)
  output$requests <- renderText(request_count())
  outputOptions(output, "requests", suspendWhenHidden = FALSE)
  handler <- function(message, on_chunk, on_done, ...) {
    on_chunk(paste0("ECHO[", message, "]"))
    on_done()
  }
  controls <- assistantUIServer(
    "chat",
    handler = handler,
    show_thread_list = TRUE,
    persistence = "client",
    on_session_load = function(session_id, thread_id, send_thread,
                               cursor = NULL, limit = 50L, ...) {
      request_count(request_count() + 1L)
      messages <- histories[[session_id]]
      upper <- if (is.null(cursor)) length(messages) else as.integer(cursor)
      lower <- max(1L, upper - as.integer(limit) + 1L)
      next_cursor <- lower - 1L
      send_thread(
        messages[seq.int(lower, upper)],
        cursor = if (next_cursor > 0L) next_cursor else NULL,
        has_more = next_cursor > 0L
      )
    }
  )
  session$onFlushed(function() {
    controls$send_sessions(list(sessions = list(
      list(id = "jump-sapphire", title = "Sapphire heron review",
           preview = "Bird survey", createdAt = "2026-11-30T00:00:00Z"),
      list(id = "jump-cobalt", title = "Field notes",
           preview = "cobalt osprey nest follow-up", createdAt = "2026-11-29T00:00:00Z"),
      list(id = "jump-zircon", title = "Zircon renamed",
           preview = "Renamed later", createdAt = "2026-11-28T00:00:00Z")
    )))
  }, once = TRUE)
}

shinyApp(ui, server)

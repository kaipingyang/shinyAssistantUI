# OPT-009 white-screen gate fixture: large synthetic paged history (no model).
suppressPackageStartupMessages({
  library(shiny)
  library(shinyAssistantUI)
})

big_markdown <- function(index) paste(c(
  sprintf("## Analysis step %03d", index),
  rep(sprintf("Paragraph for step %03d with **bold** text, `inline code` and a [link](https://example.org/%d).", index, index), 30),
  "```r",
  sprintf("result_%03d <- lapply(seq_len(%d), function(i) i^2)", index, index),
  rep("x <- stats::rnorm(100); summary(x)", 40),
  "```",
  "| col A | col B |", "|---|---|", rep(sprintf("| %d | %d |", index, index * 2), 20)
), collapse = "\n")
write_content <- function(index) paste(sprintf("line %04d of generated file %03d", seq_len(400L), index), collapse = "\n")

messages <- unlist(lapply(seq_len(150L), function(index) {
  tool_args <- list(file_path = sprintf("/tmp/white-screen/file_%03d.R", index), content = write_content(index))
  list(
    list(id = sprintf("ws-user-%03d", index), role = "user",
         content = list(list(type = "text", text = sprintf("WHITE_USER_%03d please continue", index)))),
    list(id = sprintf("ws-tool-%03d", index), role = "assistant",
         content = list(list(type = "tool-call", toolCallId = sprintf("ws-call-%03d", index),
                             toolName = "Write", args = tool_args,
                             argsText = as.character(jsonlite::toJSON(tool_args, auto_unbox = TRUE)),
                             result = "File written", isError = FALSE))),
    list(id = sprintf("ws-assistant-%03d", index), role = "assistant",
         content = list(list(type = "text", text = paste0(big_markdown(index), sprintf("\n\nWHITE_ANSWER_%03d", index)))))
  )
}), recursive = FALSE)

ui <- bslib::page_fillable(padding = 0, assistantUIOutput("chat", height = "100vh"))
server <- function(input, output, session) {
  handler <- function(message, on_chunk, on_done, ...) {
    on_chunk(paste0("ECHO[", message, "]"))
    on_done()
  }
  controls <- assistantUIServer(
    "chat", handler = handler, show_thread_list = TRUE, persistence = "client",
    on_session_load = function(session_id, thread_id, send_thread, cursor = NULL, limit = 50L, ...) {
      upper <- if (is.null(cursor)) length(messages) else as.integer(cursor)
      lower <- max(1L, upper - as.integer(limit) + 1L)
      next_cursor <- lower - 1L
      send_thread(messages[seq.int(lower, upper)],
                  cursor = if (next_cursor > 0L) next_cursor else NULL,
                  has_more = next_cursor > 0L)
    }
  )
  session$onFlushed(function() {
    controls$send_sessions(list(sessions = c(
      list(list(id = "white-big", title = "Large white-screen history",
                preview = "450 heavy messages", createdAt = "2026-12-01T00:00:00Z")),
      lapply(seq_len(150L), function(i) list(
        id = sprintf("white-small-%03d", i), title = sprintf("Small session %03d", i),
        preview = "filler", createdAt = "2026-11-01T00:00:00Z"))
    )))
  }, once = TRUE)
}
shinyApp(ui, server)

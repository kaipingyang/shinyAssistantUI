# Fixture for verify_message_list_scroll.R (exp/upstream-message-list): one long
# synthetic history (markdown, code blocks, tables, tool cards) sent in a single page,
# so the message list mounts all of it. No model, no CLI.
suppressPackageStartupMessages({
  library(shiny)
  library(shinyAssistantUI)
})

n_messages <- as.integer(Sys.getenv("SYNTH_HISTORY_N", "200"))

markdown_answer <- function(i) {
  paste0(
    sprintf("## Step %d: summary\n\n", i),
    "The change keeps the **reading position** while rows above the reader mount. ",
    "It touches `message-window.ts` and `virtualized-messages.tsx`.\n\n",
    "- first point with *emphasis*\n- second point with `inline code`\n",
    paste(rep("- another list item that wraps onto a second line in a narrow column", 1L + i %% 4L),
          collapse = "\n"),
    "\n\n```r\n",
    paste(sprintf("value_%d <- compute(x = %d, y = \"%s\")", seq_len(6L + i %% 6L), i, "label"),
          collapse = "\n"),
    "\n```\n\n",
    "| metric | before | after |\n|---|---|---|\n",
    sprintf("| rows | %d | %d |\n| time | %d ms | %d ms |\n\n", i, i * 2L, 10L + i %% 90L, 5L + i %% 40L),
    paste(rep("A closing paragraph of ordinary prose that explains the result in a sentence or two.",
              1L + i %% 3L), collapse = " ")
  )
}

make_history <- function(n) {
  lapply(seq_len(n), function(i) {
    id <- sprintf("msg-%04d", i)
    slot <- (i - 1L) %% 5L
    if (slot == 0L) {
      return(list(id = id, role = "user", content = list(list(
        type = "text",
        text = sprintf("QUESTION_%04d: please check the scroll behaviour of part %d and explain.", i, i)
      ))))
    }
    if (slot == 1L) {
      return(list(id = id, role = "assistant", status = list(type = "complete", reason = "stop"),
                  content = list(list(type = "text", text = markdown_answer(i)))))
    }
    if (slot == 2L) {
      args <- list(command = sprintf("Rscript -e 'devtools::test(filter = \"part-%d\")'", i))
      return(list(id = id, role = "assistant", content = list(list(
        type = "tool-call", toolCallId = paste0("call-", id), toolName = "Bash",
        args = args, argsText = as.character(jsonlite::toJSON(args, auto_unbox = TRUE)),
        result = paste(sprintf("[ FAIL 0 | WARN 0 | SKIP 0 | PASS %d ] line %d", i, seq_len(20L)),
                       collapse = "\n"),
        isError = FALSE
      ))))
    }
    if (slot == 3L) {
      args <- list(file_path = sprintf("/tmp/fixture/part-%04d.R", i))
      return(list(id = id, role = "assistant", content = list(list(
        type = "tool-call", toolCallId = paste0("call-", id), toolName = "Read",
        args = args, argsText = as.character(jsonlite::toJSON(args, auto_unbox = TRUE)),
        result = paste(sprintf("%4d  fixture_line_%d <- %d", seq_len(12L + i %% 20L), i, seq_len(12L + i %% 20L)),
                       collapse = "\n"),
        isError = FALSE
      ))))
    }
    list(id = id, role = "assistant", status = list(type = "complete", reason = "stop"),
         content = list(list(type = "text", text = sprintf(
           "ANSWER_%04d: done. %s", i,
           paste(rep("Short follow-up sentence.", 1L + i %% 5L), collapse = " ")))))
  })
}
history <- make_history(n_messages)

ui <- bslib::page_fillable(
  padding = 0,
  assistantUIOutput("chat", height = "100vh")
)

server <- function(input, output, session) {
  handler <- function(message, on_chunk, on_done, ...) {
    on_chunk("ok")
    on_done()
  }
  controls <- assistantUIServer(
    "chat", handler = handler, show_thread_list = TRUE, persistence = "client",
    on_session_load = function(session_id, thread_id, send_thread,
                               cursor = NULL, limit = 50L, ...) {
      send_thread(history, cursor = NULL, has_more = FALSE)
      invisible(NULL)
    }
  )
  session$onFlushed(function() {
    controls$send_sessions(list(sessions = list(
      list(id = "long-history", title = "Long History",
           preview = sprintf("%d messages", n_messages),
           createdAt = "2026-12-01T00:00:00Z")
    )))
  }, once = TRUE)
}
shinyApp(ui, server)

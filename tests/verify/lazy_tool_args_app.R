# Fixture (OPT-005, Plan 179): large tool arguments and html results as lazy
# descriptors, live and from history. No AI backend.
library(shiny)
library(shinyAssistantUI)

cat("installed=", find.package("shinyAssistantUI"), "\n", sep = "")

write_lines <- sprintf(
  "value_%05d <- function(a, b) { paste0(\"row-%05d\", a + b) } # comment %05d",
  1:20000, 1:20000, 1:20000
)
big_write <- paste(write_lines, collapse = "\n")
edit_old <- write_lines[1:5000]
edit_new <- edit_old
edit_new[seq(10L, 5000L, by = 50L)] <- sub("paste0", "paste", edit_new[seq(10L, 5000L, by = 50L)], fixed = TRUE)
big_html <- paste0("<html><body><h3 id='big-html'>BIG_HTML_TITLE</h3>",
                   strrep("<p>cell cell cell cell cell cell</p>", 15000), "<p>BIG_HTML_END</p></body></html>")
filler <- paste(sprintf("Filler line %03d keeps the earlier turn off-screen.", 1:300), collapse = "\n\n")

part <- function(id, name, args, result, artifact = list()) {
  list(type = "tool-call", toolCallId = id, toolName = name, args = args,
       argsText = as.character(jsonlite::toJSON(args, auto_unbox = TRUE)),
       result = result, isError = FALSE, artifact = artifact)
}

history <- function() list(
  list(id = "u1", role = "user", content = list(list(type = "text", text = "Earlier turn"))),
  list(id = "a1", role = "assistant", status = list(type = "complete", reason = "stop"), content = list(
    part("edit-big", "Edit", list(file_path = "/tmp/lazy/big.R", old_string = paste(edit_old, collapse = "\n"),
                                  new_string = paste(edit_new, collapse = "\n")),
         "File edited", list(diffStartLine = 101L)),
    part("html-big", "render_report", list(index = 1L), big_html,
         list(resultType = "html", defaultOpen = TRUE, resultHeight = 200L))
  )),
  list(id = "u2", role = "user", content = list(list(type = "text", text = "Filler"))),
  list(id = "a2", role = "assistant", status = list(type = "complete", reason = "stop"),
       content = list(list(type = "text", text = filler))),
  list(id = "u3", role = "user", content = list(list(type = "text", text = "Write it"))),
  list(id = "a3", role = "assistant", status = list(type = "complete", reason = "stop"), content = list(
    part("write-big", "Write", list(file_path = "/tmp/lazy/big_write.R", content = big_write), "File written"),
    list(type = "text", text = "LAZY_HISTORY_DONE")
  ))
)

handler <- function(message, on_chunk, on_done, on_tool_call, on_tool_call_start,
                    on_tool_call_delta, on_tool_result, ...) {
  args <- list(file_path = "/tmp/lazy/live_write.R", content = big_write)
  args_text <- as.character(jsonlite::toJSON(args, auto_unbox = TRUE))
  on_tool_call_start("live-write", "Write")
  starts <- seq(1L, nchar(args_text), by = 8192L)
  for (s in starts) on_tool_call_delta("live-write", substr(args_text, s, s + 8191L))
  on_tool_call("live-write", "Write", args)
  on_tool_result("live-write", "File written", is_error = FALSE)
  on_tool_call("live-html", "render_report", list(index = 2L),
               annotations = list(resultType = "html", defaultOpen = TRUE, resultHeight = 200L))
  on_tool_result("live-html", big_html, is_error = FALSE)
  on_chunk("LAZY_LIVE_DONE")
  on_done()
}

ui <- assistantUIPage(div(style = "width: 900px;", assistantUIOutput("chat", height = "88vh")))

server <- function(input, output, session) {
  ctrl <- assistantUIServer(
    "chat", handler = handler, persistence = "server", show_thread_list = TRUE,
    on_session_load = function(session_id, thread_id, send_thread, ...) {
      send_thread(messages = history(), has_more = FALSE)
    }
  )
  session$onFlushed(function() {
    ctrl$send_sessions(list(sessions = list(list(
      id = "lazy-history", title = "Lazy args history", preview = "Lazy args history",
      createdAt = as.numeric(Sys.time()) * 1000
    ))))
  }, once = TRUE)
}

shinyApp(ui, server)

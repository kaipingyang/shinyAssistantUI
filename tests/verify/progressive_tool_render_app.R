# Fixture (OPT-004/005/006, Plans 178-180): large Write/Edit tool cards and many
# HTML results restored from history, without any AI backend.
library(shiny)
library(shinyAssistantUI)

cat("installed=", find.package("shinyAssistantUI"), "\n", sep = "")

n_lines <- as.integer(Sys.getenv("AUI_PROGRESSIVE_LINES", "5000"))
n_html <- as.integer(Sys.getenv("AUI_PROGRESSIVE_HTML", "50"))

r_lines <- sprintf(
  "value_%05d <- function(a, b) { paste0(\"row-%05d\", a + b) } # comment %05d",
  seq_len(n_lines), seq_len(n_lines), seq_len(n_lines)
)
big_r <- paste(r_lines, collapse = "\n")
old_lines <- r_lines
new_lines <- r_lines
changed <- seq(10L, n_lines, by = 50L)
new_lines[changed] <- sub("paste0", "paste", new_lines[changed], fixed = TRUE)
big_md <- paste(sprintf("Paragraph %05d with **bold** text and `code`.\n", seq_len(n_lines)),
                collapse = "\n")

tool_part <- function(id, name, args, result = "done", artifact = list()) {
  list(
    type = "tool-call", toolCallId = id, toolName = name, args = args,
    argsText = as.character(jsonlite::toJSON(args, auto_unbox = TRUE)),
    result = result, isError = FALSE, artifact = artifact
  )
}

history_thread <- function(id, parts, marker) {
  list(
    list(id = paste0(id, "-user"), role = "user",
         content = list(list(type = "text", text = paste("Show", id)))),
    list(id = paste0(id, "-assistant"), role = "assistant",
         status = list(type = "complete", reason = "stop"),
         content = c(parts, list(list(type = "text", text = marker))))
  )
}

threads <- list(
  "big-write" = function() history_thread("big-write", list(
    tool_part("big-write-tool", "Write",
              list(file_path = "/tmp/progressive/big_script.R", content = big_r),
              "File written")
  ), "BIG_WRITE_DONE"),
  "big-edit" = function() history_thread("big-edit", list(
    tool_part("big-edit-tool", "Edit",
              list(file_path = "/tmp/progressive/big_script.R",
                   old_string = paste(old_lines, collapse = "\n"),
                   new_string = paste(new_lines, collapse = "\n")),
              "File edited", artifact = list(diffStartLine = 101L))
  ), "BIG_EDIT_DONE"),
  "big-md" = function() history_thread("big-md", list(
    tool_part("big-md-tool", "Write",
              list(file_path = "/tmp/progressive/NOTES.md", content = big_md),
              "File written")
  ), "BIG_MD_DONE"),
  "many-html" = function() history_thread("many-html", lapply(seq_len(n_html), function(i) {
    tool_part(
      sprintf("html-%03d", i), "render_report", list(index = i),
      sprintf("<html><body><h3 id='h'>Report %03d</h3><p>%s</p></body></html>", i,
              strrep("cell ", 40)),
      artifact = list(resultType = "html", defaultOpen = TRUE, resultHeight = 160L)
    )
  }), "MANY_HTML_DONE")
)

titles <- c(
  "big-write" = "Big R write history",
  "big-edit" = "Big edit history",
  "big-md" = "Big markdown write history",
  "many-html" = "Many HTML results history"
)

handler <- function(message, on_chunk, on_done, on_tool_call, on_tool_result, ...) {
  text <- if (is.list(message)) as.character(message$text %||% "") else as.character(message)
  if (grepl("live-write", text, fixed = TRUE)) {
    args <- list(file_path = "/tmp/progressive/live_script.R", content = big_r)
    on_tool_call("live-write-tool", "Write", args)
    on_tool_result("live-write-tool", "File written", is_error = FALSE)
    on_chunk("LIVE_WRITE_DONE")
  } else {
    on_chunk("ok")
  }
  on_done()
}

ui <- assistantUIPage(
  div(style = "width: 900px;", assistantUIOutput("chat", height = "88vh"))
)

server <- function(input, output, session) {
  ctrl <- assistantUIServer(
    "chat",
    handler = handler,
    persistence = "server",
    show_thread_list = TRUE,
    on_session_load = function(session_id, thread_id, send_thread, ...) {
      build <- threads[[session_id]]
      if (is.null(build)) return(invisible(NULL))
      send_thread(messages = build(), has_more = FALSE)
    }
  )
  session$onFlushed(function() {
    now <- as.numeric(Sys.time()) * 1000
    ctrl$send_sessions(list(sessions = unname(lapply(seq_along(titles), function(i) {
      list(id = names(titles)[[i]], title = titles[[i]],
           preview = titles[[i]], createdAt = now - i * 1000)
    }))))
  }, once = TRUE)
}

`%||%` <- function(x, y) if (is.null(x)) y else x
shinyApp(ui, server)

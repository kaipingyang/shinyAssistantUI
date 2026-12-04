# Fixture for verify_interrupted_resume.R (Plan 191): restored conversations that
# stopped mid-turn, ended normally, or were stopped by the user. The handler
# echoes whether the message asked to resume the interrupted turn.
library(shiny)
library(shinyAssistantUI)

to_thread <- getFromNamespace(".claude_msgs_to_thread", "shinyAssistantUI")
entry <- function(type, content, uuid, model = NULL) {
  m <- list(type = type, uuid = uuid, timestamp = "2026-12-04T12:31:06.000Z",
            message = list(role = type, content = content))
  if (!is.null(model)) m$message$model <- model
  m
}
tool_use <- function(id) list(type = "tool_use", id = id, name = "Bash",
                              input = list(command = "Rscript bench.R"))
tool_result <- function(id) list(type = "tool_result", tool_use_id = id, content = "rows = 2")
interrupted <- function(tag) list(
  entry("user", paste("Benchmark the filter panel", tag), paste0(tag, "-u1")),
  entry("assistant", list(list(type = "text", text = paste("Running the benchmark", tag))), paste0(tag, "-a0")),
  entry("assistant", list(tool_use(paste0(tag, "-t1"))), paste0(tag, "-a1")),
  entry("user", list(tool_result(paste0(tag, "-t1"))), paste0(tag, "-r1")),
  # The CLI's own repair entry after an earlier resume.
  entry("assistant", list(list(type = "text", text = "No response requested.")), paste0(tag, "-syn"),
        model = "<synthetic>")
)
transcripts <- list(
  "Interrupted A" = interrupted("A"),
  "Interrupted B" = interrupted("B"),
  "Interrupted C" = interrupted("C"),
  "Interrupted D" = interrupted("D"),
  "Finished" = c(interrupted("F")[1:4], list(
    entry("assistant", list(list(type = "text", text = "Benchmark done.")), "F-a2"))),
  "Stopped by user" = c(interrupted("S")[1:4], list(
    entry("user", list(list(type = "text", text = "[Request interrupted by user for tool use]")), "S-stop")))
)
ids <- setNames(paste0("session-", seq_along(transcripts)), names(transcripts))

handler <- function(message, thread_id, on_chunk, on_done, resume_interrupted = FALSE, ...) {
  on_chunk(sprintf("ECHO resume=%s text=%s", isTRUE(resume_interrupted), message))
  on_done()
}

ui <- bslib::page_fluid(assistantUIOutput("chat", height = "640px"))
server <- function(input, output, session) {
  api <- assistantUIServer(
    "chat", handler, persistence = "server", show_thread_list = TRUE,
    on_session_load = function(session_id, thread_id, send_thread, cursor = NULL,
                               limit = 50L, project = NULL) {
      title <- names(ids)[ids == session_id]
      send_thread(to_thread(transcripts[[title]]))
    }
  )
  session$onFlushed(function() {
    api$send_sessions(list(sessions = lapply(names(ids), function(title) {
      list(id = ids[[title]], title = title)
    })))
  }, once = TRUE)
}
shinyApp(ui, server)

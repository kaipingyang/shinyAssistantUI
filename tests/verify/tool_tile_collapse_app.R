# Fixture for verify_tool_tile_collapse.R (LOCAL-004, 0.5.7.9050): tools of every
# kind (one fails), a long Read result to collapse, a thinking block, and a tool
# that keeps running for a while (spinner in its tile).
library(shiny)
library(shinyAssistantUI)
library(promises)

read_result <- paste(sprintf("%6d\t%s", 1:40, paste("x", 1:40, "<- rnorm(10)")), collapse = "\n")

handler <- function(message, on_chunk, on_done, on_tool_call, on_tool_result, on_thinking, ...) {
  step <- trimws(message)
  call <- function(id, name, args, result, is_error = FALSE) {
    on_tool_call(id, name, args = args)
    on_tool_result(id, result, is_error = is_error)
  }
  if (identical(step, "kinds")) {
    on_thinking(paste(rep("Looking at the data layout and the failing test before editing.", 8), collapse = " "))
    call("k-bash", "Bash", list(command = "ls -la"), "a\nb")
    call("k-read", "Read", list(file_path = "analysis.R"), read_result)
    call("k-edit", "Edit", list(file_path = "analysis.R", old_string = "a", new_string = "b"), "ok")
    call("k-web", "WebFetch", list(url = "https://example.org/a", prompt = "list"), "page text")
    call("k-agent", "Agent", list(description = "Check the tests"), "agent done")
    call("k-mcp", "mcp__r_session__run_r", list(code = "1 + 1"), "[1] 2")
    call("k-todo", "TodoWrite", list(todos = list()), "ok")
    call("k-fail", "Grep", list(pattern = "zzz"), "Exit code 2\nno such file", is_error = TRUE)
    on_chunk("DONE_KINDS")
    on_done()
    return(invisible(NULL))
  }
  if (identical(step, "slow")) {
    on_tool_call("s-bash", "Bash", args = list(command = "sleep 8"))
    p <- promises::promise(function(resolve, reject) later::later(function() resolve(TRUE), 8))
    return(promises::then(p, function(...) {
      on_tool_result("s-bash", "slept")
      on_chunk("DONE_SLOW")
      on_done()
    }))
  }
  on_chunk(paste("Echo:", step))
  on_done()
}

ui <- bslib::page_fluid(assistantUIOutput("chat", height = "760px"))
server <- function(input, output, session) assistantUIServer("chat", handler = handler)
shinyApp(ui, server)

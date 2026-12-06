# Fixture for verify_tool_card_header.R (Plan 205): one reply with merged runs,
# summaries, a sub-agent and an MCP tool; a second reply with a run that holds an
# approval.
library(shiny)
library(shinyAssistantUI)
library(promises)

read_result <- paste(sprintf("%6d\t%s", 1:3, c("a <- 1", "b <- 2", "c <- 3")), collapse = "\n")

handler <- function(message, on_chunk, on_done, on_tool_call, on_tool_result,
                    wait_for_approval, ...) {
  step <- trimws(message)
  call <- function(id, name, args, result, is_error = FALSE, annotations = list()) {
    on_tool_call(id, name, args = args, annotations = annotations)
    Sys.sleep(0.05)
    on_tool_result(id, result, is_error = is_error)
  }
  if (identical(step, "tools")) {
    call("ts-1", "ToolSearch", list(query = "select:WebSearch"), "loaded")
    for (i in 1:4) call(paste0("ws-", i), "WebSearch", list(query = paste("query", i)), paste0(
      "Web search results for query: \"query ", i, "\"\n\nLinks: ",
      '[{"title":"A","url":"https://www.example.org/a?q=secret"},{"title":"B","url":"https://docs.example.com/b"}]',
      "\n\nSummary ", i))
    call("bash-ok", "Bash", list(command = "ls -la"), "a\nb")
    call("bash-fail", "Bash", list(command = "false"), "Exit code 1\nboom", is_error = TRUE)
    call("read-1", "Read", list(file_path = "analysis.R"), read_result)
    call("edit-1", "Edit", list(file_path = "analysis.R", old_string = "a\nb\nc", new_string = "a\nB\nB2\nc"), "ok")
    call("agent-1", "Agent", list(description = "Check the tests"), "agent done")
    for (i in 1:2) call(paste0("child-", i), "Bash", list(command = paste("echo", i)), "ok",
                        annotations = list(parentToolCallId = "agent-1"))
    call("mcp-1", "mcp__r_session__run_r", list(code = "1 + 1"), "[1] 2")
    call("fetch-1", "WebFetch", list(url = "https://cran.r-project.org/web/packages/?x=1", prompt = "list"), "page text")
    on_chunk("DONE_TOOLS")
    on_done()
    return(invisible(NULL))
  }
  if (identical(step, "approve")) {
    call("ab-1", "Bash", list(command = "echo first"), "first")
    on_tool_call("ab-2", "Bash", args = list(command = "rm scratch.txt"),
                 annotations = list(requiresApproval = TRUE))
    return(promises::then(wait_for_approval("ab-2"), function(msg) {
      on_tool_result("ab-2", if (isTRUE(msg$approved)) "removed" else "Denied by user",
                     is_error = !isTRUE(msg$approved))
      on_chunk("APPROVAL_SETTLED")
      on_done()
    }))
  }
  on_chunk(paste("Echo:", step))
  on_done()
}

ui <- bslib::page_fluid(assistantUIOutput("chat", height = "760px"))
server <- function(input, output, session) assistantUIServer("chat", handler = handler)
shinyApp(ui, server)

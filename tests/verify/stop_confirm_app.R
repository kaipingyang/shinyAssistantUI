# Fixture for verify_stop_confirm.R (0.5.8.9057): a reply that runs until Stop,
# optionally with background agents (listed in the CLI background snapshot), a
# main shell and a Monitor, or with a foreground agent only.
suppressPackageStartupMessages({
  library(shiny)
  library(shinyAssistantUI)
})

ui <- assistantUIPage(
  tags$head(tags$link(rel = "icon", href = "data:,")),
  assistantUIOutput("chat", height = "88vh"),
  div(style = "display:none", verbatimTextOutput("cancels"))
)

server <- function(input, output, session) {
  cancels <- reactiveVal(character())
  output$cancels <- renderText(as.character(jsonlite::toJSON(cancels())))
  outputOptions(output, "cancels", suspendWhenHidden = FALSE)

  handler <- function(message, on_chunk, on_done, on_task, register_cancel, ...) {
    step <- trimws(message)
    if (identical(step, "agents")) {
      on_task("agent-1", "started", description = "Prototype A", tool_name = "local_agent",
              task_type = "local_agent", subagent_type = "general-purpose")
      on_task("agent-2", "started", description = "Prototype B", tool_name = "local_agent",
              task_type = "local_agent")
      on_task("sh-1", "started", description = "Rerun tests", tool_name = "local_bash",
              task_type = "local_bash")
      on_task("mon-1", "started", description = "Watch the log", tool_name = "monitor",
              task_type = "monitor")
      on_task("", "snapshot", tasks = list(
        list(taskId = "agent-1", taskType = "local_agent"),
        list(taskId = "agent-2", taskType = "local_agent"),
        list(taskId = "sh-1", taskType = "local_bash"),
        list(taskId = "mon-1", taskType = "monitor")
      ))
    } else if (identical(step, "foreground")) {
      # A foreground Agent call: never listed in the background snapshot.
      on_task("agent-fg", "started", description = "Explore", tool_name = "local_agent",
              task_type = "local_agent")
      on_task("", "snapshot", tasks = list())
    }
    promises::promise(function(resolve, reject) {
      settled <- FALSE
      on_chunk(paste0("working on ", step))
      register_cancel(function() {
        cancels(c(isolate(cancels()), step))
        later::later(function() {
          if (settled) return(invisible(NULL))
          settled <<- TRUE
          on_done()
          resolve(NULL)
        }, delay = 0.2)
      })
    })
  }

  assistantUIServer("chat", handler = handler, persistence = "server")
}

shinyApp(ui, server)

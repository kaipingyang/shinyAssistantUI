# 0.5.8.9009 panel resize gate: the Plan 200 artifacts app with the thread sidebar on.
# Fixture for verify_inspector_artifacts.R (Plan 200): artifacts open in the
# inspector drawer. "doc" sends a markdown artifact, "page" an HTML one.
library(shiny)
library(shinyAssistantUI)
handler <- function(message, on_chunk, on_done, on_artifact, on_usage = NULL, ...) {
  step <- trimws(message)
  if (identical(step, "doc")) {
    on_chunk("Drafted a plan.")
    on_artifact(id = "doc-1", title = "Project Plan", type = "markdown",
                content = "# Project Plan\n\n- Phase 1: research\n- Phase 2: build\n\n**Deadline:** Q3")
  } else if (identical(step, "page")) {
    on_chunk("Built a page.")
    on_artifact(id = "page-1", title = "Landing page", type = "html",
                content = "<h1>Hello</h1><p>Sandboxed page</p>")
  } else {
    on_chunk(paste("Echo:", step))
  }
  if (is.function(on_usage)) on_usage(cost_usd = 0.002, tokens = 900, context_tokens = 50000, context_window = 200000)
  on_done()
}
ui <- bslib::page_fluid(assistantUIOutput("chat", height = "620px"))
server <- function(input, output, session) assistantUIServer("chat", handler = handler, show_thread_list = TRUE)
shinyApp(ui, server)

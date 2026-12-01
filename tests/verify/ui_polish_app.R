# Plan 186 fixture for verify_ui_polish.R: a bslib host page forced into Bootstrap dark
# mode (input_dark_mode(mode = "dark") sets data-bs-theme="dark" on <html>) with two
# widgets that ask for dark (TRUE and "auto"). OPT-018: both must render light and
# readable. Local handler only; no AI provider.
suppressPackageStartupMessages({
  library(shiny)
  library(bslib)
  library(shinyAssistantUI)
})

handler <- function(message, on_chunk, on_done, on_tool_call, on_tool_result, ...) {
  on_chunk(paste0("Polish reply: ", paste(unlist(message), collapse = " "), "\n\nPlain answer text."))
  on_tool_call("p1", "Bash", list(command = "Rscript -e 'summary(cars)'"))
  on_tool_result("p1", "speed  dist\nMin. 4  Min. 2\nMax. 25 Max. 120")
  on_done()
}

ui <- page_fluid(
  tags$head(tags$link(rel = "icon", href = "data:,")),
  input_dark_mode(id = "host_mode", mode = "dark"),
  div(assistantUIOutput("chat_auto", height = "45vh")),
  div(assistantUIOutput("chat_dark", height = "45vh"))
)

server <- function(input, output, session) {
  suppressWarnings({
    assistantUIServer("chat_auto", handler = handler, dark_mode = "auto", show_thread_list = FALSE)
    assistantUIServer("chat_dark", handler = handler, dark_mode = TRUE, show_thread_list = FALSE)
  })
}

shinyApp(ui, server)

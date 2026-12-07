# Screenshot fixture (scene 4, message spacing). Modelled on
# tests/verify/message_spacing_app.R: a local coro handler, no AI provider.
# "rebuild": text -> tool -> tool -> approval tool -> tool -> text.
# anything else: a short text answer (so the first turn becomes an "earlier" turn).
suppressPackageStartupMessages({
  library(shiny)
  library(shinyAssistantUI)
  library(coro)
})

handler <- coro::async(function(message, on_chunk, on_done, on_tool_call, on_tool_result,
                                wait_for_approval, ...) {
  text <- paste(unlist(message), collapse = " ")
  if (grepl("rebuild", text, ignore.case = TRUE)) {
    on_chunk("I'll refresh the inputs, render the report and check the output.")
    on_tool_call("t1", "Bash", list(command = "Rscript R/clean_sales.R"))
    on_tool_result("t1", "Cleaned 1,248 rows (0 dropped).")
    on_tool_call("t2", "Bash", list(command = "ls output/"))
    on_tool_result("t2", "sales_clean.csv\nregion_summary.csv")
    on_tool_call("t3", "Bash", list(command = "Rscript R/render_report.R"),
                 annotations = list(requiresApproval = TRUE))
    await(wait_for_approval("t3"))
    on_tool_result("t3", "Rendered output/monthly_report.html")
    on_tool_call("t4", "Bash", list(command = "wc -l output/region_summary.csv"))
    on_tool_result("t4", "5 output/region_summary.csv")
    on_chunk("The monthly report is rebuilt: `output/monthly_report.html` now covers all four regions.")
  } else {
    on_chunk(paste(
      "Compared with last month, **North** grew 6% and **West** fell 2%;",
      "the other regions are flat. The report highlights both changes on page 1."))
  }
  on_done()
})

ui <- bslib::page_fluid(
  tags$style("html,body,.container-fluid{margin:0;padding:0}"),
  assistantUIOutput("chat", height = "100vh")
)

server <- function(input, output, session) {
  assistantUIServer("chat", handler = handler, persistence = "none", dark_mode = "auto")
}

shinyApp(ui, server)

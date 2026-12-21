# Fixture：验证 @mention 工作区搜索（优化后：内存 memo + 向量化搜索 + JS 防抖）仍正常。
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
library(shiny)
library(bslib)
library(shinyAssistantUI)

proj <- aui_source_root()
handler <- function(message, on_chunk, on_done, ...) { on_chunk("ok"); on_done() }
ws <- shinyAssistantUI:::.make_addin_workspace_search_provider(proj)

ui <- page_fluid(
  tags$style(HTML("html, body, .container-fluid { height: 100%; margin: 0; padding: 0; }")),
  div(style = "width: 640px;", assistantUIOutput("chat", height = "88vh"))
)
server <- function(input, output, session) {
  assistantUIServer("chat", handler = handler, workspace_search_provider = ws)
}
shinyApp(ui, server)

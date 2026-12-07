library(shiny)
library(bslib)
library(shinyAssistantUI)

h <- function(message, on_chunk, on_done, ...) {
  on_chunk(paste0("Theme reply: ", message, "\n\n[Theme link](https://example.invalid/theme)"))
  on_done()
}

page <- page_fluid
if (identical(Sys.getenv("AUI_THEME_HOST"), "standalone")) page <- assistantUIPage
ui <- page(
  tags$head(tags$link(rel = "icon", href = "data:,")),
  div(id = "host_theme_background", class = "bg-primary text-white", "Host background"),
  div(id = "host_theme_text", class = "text-primary", "Host text"),
  tags$a(id = "host_web_link", href = "https://example.invalid/host", "Host link"),
  div(assistantUIOutput("chat_light", height = "30vh")),
  div(assistantUIOutput("chat_dark", height = "30vh")),
  div(assistantUIOutput("chat_auto", height = "30vh"))
)

server <- function(input, output, session) {
  # 紫色按钮主色与蓝色网页链接应保持独立。
  assistantUIServer(
    "chat_light",
    handler = h,
    theme = assistant_theme(primary = "#a21caf", background = "#eff6ff", radius = "1rem")
  )
  # OPT-018: dark_mode 暂时停用,TRUE 与 "auto" 均渲染浅色(每个 R 会话警告一次)
  assistantUIServer("chat_dark", handler = h, dark_mode = TRUE)
  assistantUIServer("chat_auto", handler = h, dark_mode = "auto")
}

shinyApp(ui, server)

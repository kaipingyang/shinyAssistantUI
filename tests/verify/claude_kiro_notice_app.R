# Fixture: the addin's claude-kiro notice with the real shipped installer.
# The launcher status is forced (AUI_KIRO_STATUS: outdated | missing); the
# installer opens on localhost.
library(shiny)
library(shinyAssistantUI)
ns <- asNamespace("shinyAssistantUI")
handler <- function(message, on_chunk, on_done, ...) { on_chunk("ok"); on_done() }
ui <- assistantUIPage(assistantUIOutput("chat", height = "100%"))
server <- function(input, output, session) {
  plugin <- ns$.new_claude_kiro_addin_plugin(
    status = function() list(status = Sys.getenv("AUI_KIRO_STATUS", "outdated")),
    launch_installer = function(on_ready, on_error) {
      ns$.claude_kiro_launch_installer(on_ready, on_error,
        public_url = function(port) sprintf("http://127.0.0.1:%d/", port))
    }
  )
  session$onSessionEnded(function() plugin$dispose())
  h <- handler
  attr(h, "ui_addons") <- list(claudeKiro = plugin$config())
  plugin$bind(session, "chat_input")
  assistantUIServer("chat", handler = h)
}
shinyApp(ui, server)

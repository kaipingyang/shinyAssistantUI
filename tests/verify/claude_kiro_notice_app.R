# Fixture: the addin's claude-kiro notice with the real shipped installer.
# The launcher status is forced (AUI_KIRO_STATUS: outdated | missing), or read
# from the file AUI_KIRO_STATUS_FILE when set (the gate flips it to "current");
# the installer opens on localhost. AUI_KIRO_GC=1 runs gc() every second, so a
# dropped installer handle would be collected (and its process killed) at once.
library(shiny)
library(shinyAssistantUI)
ns <- asNamespace("shinyAssistantUI")
handler <- function(message, on_chunk, on_done, ...) { on_chunk("ok"); on_done() }
ui <- assistantUIPage(assistantUIOutput("chat", height = "100%"))
status_now <- function() {
  f <- Sys.getenv("AUI_KIRO_STATUS_FILE")
  if (nzchar(f) && file.exists(f)) trimws(readLines(f, warn = FALSE)[[1L]])
  else Sys.getenv("AUI_KIRO_STATUS", "outdated")
}
if (nzchar(Sys.getenv("AUI_KIRO_GC"))) {
  collect <- function() { gc(); later::later(collect, 1) }
  collect()
}
server <- function(input, output, session) {
  plugin <- ns$.new_claude_kiro_addin_plugin(
    status = function() list(status = status_now()),
    launch_installer = function(on_ready, on_error) {
      ns$.claude_kiro_launch_installer(on_ready, on_error,
        public_url = function(port) sprintf("http://127.0.0.1:%d/", port))
    },
    recheck_interval = 1,
    key_files = function() file.path(tempdir(), c("fixture.bashrc", "fixture.Renviron"))
  )
  session$onSessionEnded(function() plugin$dispose())
  h <- handler
  attr(h, "ui_addons") <- list(claudeKiro = plugin$config())
  plugin$bind(session, "chat_input")
  assistantUIServer("chat", handler = h, show_thread_list = TRUE, composer_density = "compact")
}
shinyApp(ui, server)

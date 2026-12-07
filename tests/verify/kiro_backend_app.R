# Fixture: the real Claude Code addin app on the Kiro backend (installed package,
# real claude CLI, real claude-kiro proxy). HOME is a throwaway directory with
# links to the real ~/.local (claude, claude-kiro, kiro-rs) and ~/.bashrc (Kiro
# key), so the user's ~/.claude_addin and ~/.claude are not touched. The backend
# choice is kept in AUI_BACKEND_FILE.
suppressMessages({ library(shiny); library(shinyAssistantUI) })
real_home <- Sys.getenv("AUI_REAL_HOME"); home <- Sys.getenv("AUI_HOME")
dir.create(home, showWarnings = FALSE, recursive = TRUE)
for (name in c(".local", ".bashrc")) {
  link <- file.path(home, name)
  if (!file.exists(link)) file.symlink(file.path(real_home, name), link)
}
Sys.setenv(HOME = home, SHINYASSISTANTUI_BACKEND_FILE = Sys.getenv("AUI_BACKEND_FILE"),
           PATH = paste(file.path(real_home, ".local", "bin"), Sys.getenv("PATH"), sep = ":"))
proj <- Sys.getenv("AUI_PROJECT"); dir.create(proj, showWarnings = FALSE, recursive = TRUE)
app <- shinyAssistantUI:::.claude_chat_app(project = proj, prewarm = FALSE)
shiny::runApp(app, host = "127.0.0.1", port = as.integer(Sys.getenv("AUI_PORT")), launch.browser = FALSE)

# Deny 测试 fixture:permission_mode="default" 使工具触发审批卡。
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
suppressMessages({ library(shiny); library(shinyAssistantUI); library(ClaudeAgentSDK) })
PROJ <- aui_source_root()
readRenviron(file.path(PROJ, ".Renviron"))
app <- shinyAssistantUI:::.claude_chat_app(
  PROJ, prewarm = FALSE,
  options = ClaudeAgentSDK::ClaudeAgentOptions(
    cwd                         = PROJ,
    permission_mode             = "default",
    permission_prompt_tool_name = "stdio",
    settings                    = '{"permissions":{"ask":["*"]}}',
    include_partial_messages    = TRUE
  )
)
shiny::runApp(app, host = "127.0.0.1", port = as.integer(Sys.getenv("AUI_PORT", "9472")),
              launch.browser = FALSE)

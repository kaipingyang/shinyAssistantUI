# Fixture for verify_inspector_mcp.R (Plan 197): a handler whose action
# dispatcher runs the real MCP code path (.claude_mcp_action /
# .claude_run_mcp_action) against a fake SDK client. The fake CLI reply carries
# server `config` with a secret sentinel that must never reach the browser.
library(shiny)
library(shinyAssistantUI)

servers <- list(
  list(name = "r_session", status = "connected", serverInfo = list(name = "r", version = "1.4.0"),
       scope = "dynamic", tools = list(list(name = "run_r"), list(name = "view"), list(name = "plot")),
       config = list(command = "Rscript", env = list(TOKEN = "MCP_CONFIG_SECRET_SENTINEL"))),
  list(name = "github", status = "failed", error = "spawn github-mcp ENOENT", scope = "user",
       config = list(command = "github-mcp", env = list(GITHUB_TOKEN = "MCP_CONFIG_SECRET_SENTINEL"))),
  list(name = "old_notes", status = "disabled", scope = "project")
)
set_status <- function(name, status, error = NULL) {
  for (i in seq_along(servers)) if (identical(servers[[i]]$name, name)) {
    servers[[i]]$status <<- status
    servers[[i]]$error <<- error
  }
}
transport_env <- new.env()
transport_env$private <- new.env()
transport_env$private$transport <- list(send_async_callback = function(request, on_fulfilled, on_rejected, timeout_ms) {
  later::later(function() on_fulfilled(list(mcpServers = servers)), delay = 0.1)
})
context_usage <- list(
  categories = list(
    list(name = "System prompt", tokens = 3200L, color = "promptBorder"),
    list(name = "System tools", tokens = 16800L),
    list(name = "Messages", tokens = 130000L),
    list(name = "Free space", tokens = 50000L)
  ),
  totalTokens = 150000L, maxTokens = 200000L, rawMaxTokens = 200000L, percentage = 75L,
  model = "claude-fixture", autoCompactThreshold = 187000L, isAutoCompactEnabled = TRUE,
  messageBreakdown = list(toolCallTokens = 4100L, toolResultTokens = 58000L),
  memoryFiles = list(list(path = "/home/CONTEXT_PATH_PRIVACY_SENTINEL/proj/CLAUDE.md", tokens = 900L)),
  mcpTools = list(list(name = "run_r")),
  skills = list(totalSkills = 4L, includedSkills = 4L)
)
fake_client <- list(
  .__enclos_env__ = transport_env,
  get_context_usage_async = function(timeout_ms = 5000L, on_fulfilled = NULL, on_rejected = NULL) {
    later::later(function() on_fulfilled(context_usage), delay = 0.1)
  },
  reconnect_mcp_server = function(name) set_status(name, "connected"),
  toggle_mcp_server = function(name, enabled) set_status(name, if (isTRUE(enabled)) "connected" else "disabled")
)
connected <- FALSE

handler <- function(message, on_chunk, on_done, on_usage = NULL, ...) {
  connected <<- TRUE
  on_chunk(paste("Echo:", trimws(message)))
  if (is.function(on_usage)) on_usage(cost_usd = 0.0123, tokens = 1500, context_tokens = 150000,
                                      context_window = 200000, turns = 1)
  on_done()
}
attr(handler, "action_handler") <- function(id, thread_id, send_action_result = function(...) {}) {
  if (identical(id, "context_view")) {
    return(shinyAssistantUI:::.claude_run_context_view(
      if (connected) fake_client else NULL,
      ok = function(msg, value = NULL) send_action_result(msg, "ok", value = value),
      err = function(msg) send_action_result(msg, "error")
    ))
  }
  action <- shinyAssistantUI:::.claude_mcp_action(id)
  if (is.null(action)) return(send_action_result(paste("Unknown action:", id), "error"))
  shinyAssistantUI:::.claude_run_mcp_action(
    action, if (connected) fake_client else NULL,
    ok = function(msg, value = NULL) send_action_result(msg, "ok", value = value),
    err = function(msg) send_action_result(msg, "error"),
    progress = function(msg) send_action_result(msg, "progress"),
    settle_delay = 0.6
  )
}
attr(handler, "ui_capabilities") <- list(mcp = list(version = 1L), context_view = list(version = 1L),
                                         agent_label = "Claude")

ui <- bslib::page_fluid(assistantUIOutput("chat", height = "620px"))
server <- function(input, output, session) assistantUIServer("chat", handler = handler)
shinyApp(ui, server)

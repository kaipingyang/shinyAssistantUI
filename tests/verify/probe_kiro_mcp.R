#!/usr/bin/env Rscript
# Plan 201 probe: what Kiro's ACP reports about MCP servers, and whether
# `_kiro/mcp/resetServer` reconnects one. Real kiro-cli, temporary HOME; the
# Kiro API key is read in-process (R/kiro-api-key.R rules) and only passed to
# kiro-cli. Prints notification methods and MCP fields only, never params that
# could hold environment values.
#   Rscript tests/verify/probe_kiro_mcp.R            # v3 engine
#   AUI_PROBE_ENGINE=v2 Rscript tests/verify/probe_kiro_mcp.R
suppressPackageStartupMessages({ library(jsonlite); library(promises); library(later) })
pkg <- asNamespace("shinyAssistantUI")
real_home <- Sys.getenv("HOME")
engine <- Sys.getenv("AUI_PROBE_ENGINE", "v3")
work <- tempfile("kiro-mcp-probe-"); dir.create(file.path(work, "home"), recursive = TRUE)
dir.create(file.path(work, "proj"))
out_log <- Sys.getenv("AUI_PROBE_LOG", file.path(work, "notifications.jsonl"))

# A minimal stdio MCP server with one tool.
server_file <- file.path(work, "mini_mcp.R")
writeLines(c(
  'con <- file("stdin"); open(con)',
  'send <- function(x) { cat(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null"), "\\n", sep = ""); flush(stdout()) }',
  'while (length(line <- readLines(con, n = 1L, warn = FALSE))) {',
  '  m <- tryCatch(jsonlite::fromJSON(line, simplifyVector = FALSE), error = function(e) NULL)',
  '  if (is.null(m) || is.null(m$id)) next',
  '  if (identical(m$method, "initialize")) send(list(jsonrpc = "2.0", id = m$id, result = list(',
  '    protocolVersion = m$params$protocolVersion %||% "2024-11-05", capabilities = list(tools = setNames(list(), character())),',
  '    serverInfo = list(name = "probe_ok", version = "0.0.1"))))',
  '  else if (identical(m$method, "tools/list")) send(list(jsonrpc = "2.0", id = m$id, result = list(tools = list(',
  '    list(name = "echo", description = "Echo text", inputSchema = list(type = "object", properties = list(text = list(type = "string"))))))))',
  '  else send(list(jsonrpc = "2.0", id = m$id, result = setNames(list(), character())))',
  '}'
), server_file)
writeLines('`%||%` <- function(x, y) if (is.null(x)) y else x', file.path(work, "prelude.R"))
rscript <- file.path(R.home("bin"), "Rscript")
mcp_servers <- list(
  list(name = "probe_ok", command = rscript,
       args = list("-e", sprintf("source('%s'); source('%s')", file.path(work, "prelude.R"), server_file)), env = list()),
  list(name = "probe_broken", command = file.path(work, "no-such-mcp-server"), args = list(), env = list())
)

env <- c(HOME = file.path(work, "home"), SHINYASSISTANTUI_HOME = file.path(work, "home", ".shinyassistantui"))
key <- pkg$.kiro_api_key_env(home = real_home)
if (!is.null(key)) env <- c(env, key)
args <- if (identical(engine, "v2")) c("acp", "--agent-engine", "v2") else pkg$.kiro_default_acp_args("kiro-cli")
cat("engine:", engine, " args:", paste(args, collapse = " "), " key:", if (nzchar(Sys.getenv("KIRO_API_KEY")) || !is.null(key)) "<set>" else "<none>", "\n")

seen <- list()
summarise <- function(method, params) {
  keep <- if (grepl("mcp", method, ignore.case = TRUE)) params else NULL
  if (!is.null(keep)) keep <- rapply(keep, function(x) if (is.character(x)) substr(x, 1L, 300L) else x, how = "replace")
  line <- list(t = round(as.numeric(Sys.time()), 2), method = method, params = keep)
  cat(toJSON(line, auto_unbox = TRUE, null = "null"), "\n", file = out_log, append = TRUE)
  seen[[length(seen) + 1L]] <<- line
}
client <- pkg$.acp_client("kiro-cli", args, env = env, wd = file.path(work, "proj"),
  on_notification = function(method, params) summarise(method, params),
  on_request = function(method, params) NULL, on_stderr = function(text) invisible(NULL))
pump <- function(secs) { end <- Sys.time() + secs; while (Sys.time() < end) { later::run_now(0.1) } }
result <- new.env()
settle <- function(p, name) then(p, function(v) result[[name]] <- list(ok = TRUE, value = v),
                                 function(e) result[[name]] <- list(ok = FALSE, error = conditionMessage(e)))
settle(client$request("initialize", list(protocolVersion = 1L, clientCapabilities = list(),
  clientInfo = list(name = "shinyAssistantUI", version = "probe"))), "init")
pump(8)
cat("initialize:", if (isTRUE(result$init$ok)) "ok" else result$init$error, "\n")
settle(client$request("session/new", list(cwd = file.path(work, "proj"), mcpServers = mcp_servers)), "session")
pump(25)
sid <- result$session$value$sessionId %||% ""
cat("session/new:", if (isTRUE(result$session$ok)) "ok" else result$session$error, "\n")

show_mcp <- function(from = 1L) {
  for (line in seen[seq(from, length.out = max(0L, length(seen) - from + 1L))]) {
    if (grepl("mcp", line$method, ignore.case = TRUE)) cat(toJSON(line, auto_unbox = TRUE, null = "null"), "\n")
  }
}
cat("== MCP notifications after session/new\n"); show_mcp()
methods <- unique(vapply(seen, function(x) x$method, ""))
cat("== all notification methods:", paste(methods, collapse = ", "), "\n")

for (variant in list(list(serverName = "probe_ok", startOAuth = FALSE),
                     list(sessionId = sid, serverName = "probe_ok", startOAuth = FALSE),
                     list(sessionId = sid, serverName = "probe_broken"))) {
  mark <- length(seen) + 1L
  label <- paste(names(variant), collapse = "+")
  method <- if (identical(engine, "v2")) "_kiro.dev/mcp/resetServer" else "_kiro/mcp/resetServer"
  settle(client$request(method, variant), label)
  pump(10)
  r <- result[[label]]
  cat("== resetServer(", label, "):", if (is.null(r)) "no reply" else if (isTRUE(r$ok)) paste("ok", toJSON(r$value, auto_unbox = TRUE, null = "null")) else paste("error:", r$error), "\n")
  show_mcp(mark)
}
client$close()
cat("log:", out_log, "\n")

# Plan 201 (OPT-038): MCP server status for the inspector's MCP tab, Kiro backend.
#
# Probe (tests/verify/probe_kiro_mcp.R, kiro-cli 3.8.1, v3 engine):
# - `_kiro/mcp/status` {sessionId, servers: [{name, status, tools?, errorMessage?,
#   failedAuthorization?, _meta}]} is pushed as the whole list on every change;
#   status goes connecting -> connected | failed.
# - `_kiro/mcp/resetServer` {sessionId?, serverName, startOAuth} answers
#   {success: true} and restarts that server (connecting -> connected).
# - Kiro has no enable/disable method; that stays a Claude-only action.
# Only display fields leave R: server definitions (command, env, headers) are
# never part of the view, and error text is shortened and scrubbed.

.KIRO_MCP_STATUS <- c(
  connecting = "pending", pending = "pending", starting = "pending", initializing = "pending",
  connected = "connected", running = "connected", ready = "connected",
  failed = "failed", error = "failed", disabled = "disabled",
  "needs-auth" = "needs-auth", unauthorized = "needs-auth"
)

#' Shorten MCP error text and drop URLs and token-like strings (pure).
#' @noRd
.kiro_mcp_scrub_error <- function(text) {
  if (!is.character(text) || length(text) != 1L || is.na(text) || !nzchar(trimws(text))) return(NULL)
  text <- gsub("[A-Za-z][A-Za-z0-9+.-]*://[^[:space:]\"'<>()]+", "<url>", text, perl = TRUE)
  text <- gsub("(?i)(bearer|token|key|secret|password)([=: ]+)[^[:space:],;]+", "\\1\\2<redacted>", text, perl = TRUE)
  text <- gsub("[A-Za-z0-9_\\-]{32,}", "<redacted>", text, perl = TRUE)
  text <- trimws(text)
  if (nchar(text) > .MCP_ERROR_MAX_CHARS) text <- paste0(substr(text, 1L, .MCP_ERROR_MAX_CHARS), "\u2026")
  text
}

#' Browser view of one Kiro MCP server entry (pure).
#' @noRd
.kiro_mcp_server_view <- function(server) {
  if (!is.list(server)) return(NULL)
  name <- .claude_mcp_scalar(server$name)
  if (is.null(name)) return(NULL)
  raw <- tolower(.claude_mcp_scalar(server$status) %||% "unknown")
  status <- if (raw %in% names(.KIRO_MCP_STATUS)) .KIRO_MCP_STATUS[[raw]] else "unknown"
  if (isTRUE(server$failedAuthorization)) status <- "needs-auth"
  tools <- server$tools
  list(
    name = name,
    status = status,
    error = .kiro_mcp_scrub_error(.claude_mcp_scalar(server$errorMessage) %||% .claude_mcp_scalar(server$error)),
    toolCount = if (is.list(tools)) length(tools) else NULL
  )
}

#' Views for a `_kiro/mcp/status` server list (pure).
#' @noRd
.kiro_mcp_servers_view <- function(servers) {
  if (!is.list(servers)) return(list())
  Filter(Negate(is.null), lapply(servers, .kiro_mcp_server_view))
}

#' Update one server in a view list (v2 engine notifications, pure).
#' @noRd
.kiro_mcp_upsert <- function(view, name, status, error = NULL) {
  view <- view %||% list()
  entry <- list(name = name, status = status, error = .kiro_mcp_scrub_error(error), toolCount = NULL)
  names_now <- vapply(view, function(server) server$name, "")
  hit <- match(name, names_now)
  if (is.na(hit)) view[[length(view) + 1L]] <- entry else {
    entry$toolCount <- view[[hit]]$toolCount
    view[[hit]] <- entry
  }
  view
}

#' Run one MCP action for the Kiro backend.
#'
#' `status_of(thread_id)` returns the thread's view list, or NULL before its
#' session exists; `reset(thread_id, name)` returns a promise. After a reset the
#' status is reported once the server has left "pending" (or after `settle_max`
#' seconds).
#' @noRd
.kiro_run_mcp_action <- function(action, thread_id, status_of, reset, ok, err, progress,
                                 settle_max = 10, poll = 0.5, first_delay = 1.5,
                                 schedule = later::later) {
  report <- function() {
    servers <- tryCatch(status_of(thread_id), error = function(error) NULL)
    if (is.null(servers)) {
      ok("No active session yet", value = list(servers = NULL, connected = FALSE))
    } else {
      ok(sprintf("%d MCP server%s", length(servers), if (length(servers) == 1L) "" else "s"),
         value = list(servers = servers, connected = TRUE))
    }
  }
  if (identical(action$kind, "status")) return(invisible(report()))
  if (!identical(action$kind, "reconnect")) {
    err("Enabling or disabling MCP servers is not available with Kiro")
    return(invisible(NULL))
  }
  if (is.null(tryCatch(status_of(thread_id), error = function(error) NULL))) {
    err("No active Kiro session yet")
    return(invisible(NULL))
  }
  started <- tryCatch(reset(thread_id, action$name), error = function(error) error)
  if (inherits(started, "error")) {
    err(conditionMessage(started))
    return(invisible(NULL))
  }
  progress(paste0("Reconnecting ", action$name, "\u2026"))
  deadline <- Sys.time() + settle_max
  pending <- function() {
    servers <- tryCatch(status_of(thread_id), error = function(error) NULL) %||% list()
    hit <- Filter(function(server) identical(server$name, action$name), servers)
    length(hit) > 0L && identical(hit[[1L]]$status, "pending")
  }
  wait <- function() {
    if (Sys.time() < deadline && pending()) schedule(wait, delay = poll) else report()
  }
  promises::then(
    promises::as.promise(started),
    # The reply arrives before the first "connecting" status; wait a moment.
    function(value) schedule(wait, delay = first_delay),
    function(error) err(conditionMessage(error))
  )
  invisible(NULL)
}

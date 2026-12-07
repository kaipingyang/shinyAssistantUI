# Plan 197 (OPT-038 step 3): MCP server status for the inspector's MCP tab.
#
# The SDK's get_mcp_status() blocks the R event loop (send_and_wait); the
# transport's send_async_callback() does not, so it is used when available.
# Only display fields leave R: server `config` can hold environment values or
# tokens and is never sent to the browser.

.MCP_ERROR_MAX_CHARS <- 300L
.MCP_STATUSES <- c("connected", "failed", "needs-auth", "pending", "disabled")

.claude_mcp_scalar <- function(value) {
  if (is.character(value) && length(value) == 1L && !is.na(value) && nzchar(value)) value else NULL
}

#' Browser view of one CLI `mcp_status` response (pure).
#' @noRd
.claude_mcp_servers_view <- function(response) {
  servers <- tryCatch(
    response$mcpServers %||% response$mcp_servers %||% list(),
    error = function(error) list()
  )
  if (!is.list(servers)) return(list())
  view <- lapply(servers, function(server) {
    if (!is.list(server)) return(NULL)
    name <- .claude_mcp_scalar(server$name)
    if (is.null(name)) return(NULL)
    status <- .claude_mcp_scalar(server$status) %||% "unknown"
    if (!status %in% .MCP_STATUSES) status <- "unknown"
    error <- .claude_mcp_scalar(server$error)
    if (!is.null(error) && nchar(error) > .MCP_ERROR_MAX_CHARS) {
      error <- paste0(substr(error, 1L, .MCP_ERROR_MAX_CHARS), "\u2026")
    }
    info <- if (is.list(server$serverInfo)) server$serverInfo else list()
    tools <- server$tools
    list(
      name = name,
      status = status,
      error = error,
      toolCount = if (is.list(tools)) length(tools) else NULL,
      scope = .claude_mcp_scalar(server$scope),
      version = .claude_mcp_scalar(info$version)
    )
  })
  Filter(Negate(is.null), view)
}

#' Ask a connected client for its MCP status without blocking when possible.
#' @noRd
.claude_mcp_status_async <- function(client, on_ok, on_err, timeout_ms = 5000L) {
  transport <- tryCatch(client$.__enclos_env__$private$transport, error = function(error) NULL)
  send_async <- tryCatch(transport$send_async_callback, error = function(error) NULL)
  if (is.function(send_async)) {
    send_async(
      list(subtype = "mcp_status"),
      on_fulfilled = function(response) {
        tryCatch(on_ok(.claude_mcp_servers_view(response)), error = function(error) NULL)
      },
      on_rejected = function(error) {
        tryCatch(on_err(conditionMessage(error)), error = function(callback_error) NULL)
      },
      timeout_ms = timeout_ms
    )
    return(invisible(TRUE))
  }
  # Older SDKs: one short blocking read.
  response <- tryCatch(client$get_mcp_status(timeout_ms = 3000L), error = function(error) error)
  if (inherits(response, "error")) on_err(conditionMessage(response))
  else on_ok(.claude_mcp_servers_view(response))
  invisible(FALSE)
}

#' Parse `mcp_status`, `mcp_reconnect:<name>` and `mcp_toggle:<on|off>:<name>`.
#' @noRd
.claude_mcp_action <- function(id) {
  if (identical(id, "mcp_status")) return(list(kind = "status"))
  if (startsWith(id, "mcp_reconnect:")) {
    name <- substring(id, nchar("mcp_reconnect:") + 1L)
    if (nzchar(name)) return(list(kind = "reconnect", name = name))
  }
  match <- regmatches(id, regexec("^mcp_toggle:(on|off):(.+)$", id))[[1L]]
  if (length(match) == 3L) return(list(kind = "toggle", name = match[[3L]], enabled = identical(match[[2L]], "on")))
  NULL
}

#' Run one MCP action against `client` and report through ok()/err()/progress().
#' Reconnect and toggle are fire-and-forget in the SDK, so the status is read
#' again after `settle_delay` seconds.
#' @noRd
.claude_run_mcp_action <- function(action, client, ok, err, progress,
                                   settle_delay = 1.5, schedule = later::later) {
  if (is.null(client)) {
    ok("No active session yet", value = list(servers = NULL, connected = FALSE))
    return(invisible(NULL))
  }
  report <- function(servers) ok(
    sprintf("%d MCP server%s", length(servers), if (length(servers) == 1L) "" else "s"),
    value = list(servers = servers, connected = TRUE)
  )
  if (identical(action$kind, "status")) {
    .claude_mcp_status_async(client, report, err)
    return(invisible(NULL))
  }
  sent <- tryCatch({
    if (identical(action$kind, "reconnect")) client$reconnect_mcp_server(action$name)
    else client$toggle_mcp_server(action$name, isTRUE(action$enabled))
    TRUE
  }, error = function(error) {
    err(conditionMessage(error))
    FALSE
  })
  if (!sent) return(invisible(NULL))
  progress(if (identical(action$kind, "reconnect")) paste0("Reconnecting ", action$name, "\u2026")
           else paste0(if (isTRUE(action$enabled)) "Enabling " else "Disabling ", action$name, "\u2026"))
  schedule(function() .claude_mcp_status_async(client, report, err), delay = settle_delay)
  invisible(NULL)
}

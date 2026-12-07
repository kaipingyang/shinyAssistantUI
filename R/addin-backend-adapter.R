# Addin shell -> backend adapter wiring (spec addin-backend-decoupling task 1.3).
#
# The addin shell no longer reads `attr(handler, "...")` directly; it calls the
# backend adapter (R/backend-adapter.R) through `.addin_adapter_call()`. A
# failing member keeps the historical fallback (the call's result is dropped and
# the shell carries on), but the failure is no longer silent: it is kept in a
# small in-process ring and, when the addin has a diagnostics service, recorded
# as a backend `backend_adapter_call_error` event (normalised onto the existing
# canonical `window_error_category`/`unknown` row; the v1 schema is unchanged
# and, by design, carries no free text, member names or paths).

.addin_adapter_failure_state <- new.env(parent = emptyenv())
.addin_adapter_failure_state$records <- list()
.addin_adapter_failure_limit <- 20L

# Most recent adapter call failures in this R process (newest last). Each record
# is list(time, adapter_id, member, message). In-memory only; never logged.
.addin_adapter_failures <- function() .addin_adapter_failure_state$records

.addin_adapter_failures_reset <- function() {
  .addin_adapter_failure_state$records <- list()
  invisible(NULL)
}

.record_addin_adapter_failure <- function(condition, diagnostics_service = NULL) {
  record <- list(
    time = Sys.time(),
    adapter_id = condition$adapter_id %||% NA_character_,
    member = condition$member %||% NA_character_,
    message = conditionMessage(condition)
  )
  records <- c(.addin_adapter_failure_state$records, list(record))
  .addin_adapter_failure_state$records <-
    utils::tail(records, .addin_adapter_failure_limit)
  if (is.list(diagnostics_service) && is.function(diagnostics_service$emit)) {
    tryCatch(diagnostics_service$emit("backend_adapter_call_error", list()),
             error = function(error) FALSE)
  }
  invisible(record)
}

# Accept an adapter, or wrap a bare Claude handler (internal callers and tests
# that still hand over the handler); anything else -> NULL (no backend yet).
.addin_as_adapter <- function(backend) {
  if (inherits(backend, "aui_backend_adapter")) return(backend)
  if (is.function(backend)) return(claude_adapter(backend))
  NULL
}

# Synchronous adapter call for the addin shell: same timing as the old direct
# attribute call (no promise, no deferral). Absent member / no adapter ->
# `default`; a member error -> recorded, warning muffled, `default`.
.addin_adapter_call <- function(adapter, member, ..., default = NULL,
                                diagnostics_service = NULL) {
  if (!inherits(adapter, "aui_backend_adapter")) return(default)
  withCallingHandlers(
    adapter_call(adapter, member, ..., default = default),
    aui_backend_adapter_call_error = function(condition) {
      .record_addin_adapter_failure(condition, diagnostics_service)
      invokeRestart("muffleWarning")
    }
  )
}

# Spec 1.4: merge shell-owned MCP servers (run_r `r_session`, AskUserForm `ui`)
# into the backend's existing server list after the backend converts them to its
# own format. For Claude the conversion is the identity, so this is exactly the
# historical `ms <- x %||% list(); ms[[name]] <- server`.
.addin_merge_mcp_servers <- function(existing, servers, mcp_config) {
  converted <- if (is.function(mcp_config)) mcp_config(servers) else servers
  merged <- existing %||% list()
  for (name in names(converted)) merged[[name]] <- converted[[name]]
  merged
}

# Spec 1.4: sidebar session listing through the adapter. An unsupported member
# lists nothing; errors propagate exactly as the direct helper call did.
.addin_adapter_list_sessions <- function(adapter, project, archived_ids) {
  if (!adapter_supports(adapter, "list_sessions")) return(list())
  .call_compatible_callback(adapter$list_sessions, list(
    project = project, limit = NULL, archived_ids = archived_ids
  ))
}

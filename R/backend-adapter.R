# Backend adapter contract (spec addin-backend-decoupling §2/§3).
#
# The addin shell talks to a backend (Claude Code, Kiro, ...) through an S3
# adapter: a plain list of functions + a capability table, validated at
# construction. Backend state stays in the backend's closures; the adapter only
# makes the formerly implicit `attr(handler, ...)` contract explicit so that a
# missing or misspelled member fails loudly at build time instead of silently
# inside `tryCatch(attr(handler, x)(), error = function(e) NULL)`.
#
# This layer is separate from the per-turn handler contract consumed by
# assistantUIServer(), which is unchanged (R5.1).

# Known capability keys: type checker + default. Unknown keys are an error
# (typo protection).
.backend_capability_schema <- function() {
  flag <- function(x) is.logical(x) && length(x) == 1L && !is.na(x)
  chr <- function(x) is.character(x) && !anyNA(x)
  list(
    permission_modes   = list(check = chr, type = "character", default = character(0)),
    models             = list(check = function(x) is.null(x) || chr(x),
                              type = "character or NULL", default = NULL),
    slash_actions      = list(check = chr, type = "character", default = character(0)),
    concurrent_threads = list(check = flag, type = "logical(1)", default = FALSE),
    mcp_injection      = list(check = flag, type = "logical(1)", default = FALSE),
    compaction         = list(check = flag, type = "logical(1)", default = FALSE),
    history_paging     = list(check = flag, type = "logical(1)", default = FALSE),
    image_input        = list(check = flag, type = "logical(1)", default = FALSE)
  )
}

# Optional function-valued members; NULL means "not supported" (shell hides it).
.backend_optional_members <- c(
  "list_sessions", "load_session", "new_session_loader",
  "delete_session", "rename_session",
  "commands", "mcp_config",
  "warmup", "reset", "release", "cleanup", "teardown",
  "set_permission_mode", "set_autorun", "set_run_r_enabled"
)

.backend_core_fields <- c("id", "label", "capabilities", "new_handler",
                          "job_record_prefix")

.backend_adapter_abort <- function(message, member = NULL) {
  stop(structure(
    class = c("aui_backend_adapter_error", "error", "condition"),
    list(message = message, call = NULL, member = member)
  ))
}

.normalize_backend_capabilities <- function(capabilities) {
  if (is.null(capabilities)) capabilities <- list()
  if (!is.list(capabilities) ||
      (length(capabilities) && (is.null(names(capabilities)) ||
                                any(!nzchar(names(capabilities)))))) {
    .backend_adapter_abort(
      "Backend adapter member `capabilities` must be a named list.",
      "capabilities")
  }
  schema <- .backend_capability_schema()
  unknown <- setdiff(names(capabilities), names(schema))
  if (length(unknown)) {
    .backend_adapter_abort(sprintf(
      "Backend adapter `capabilities` has unknown key(s): %s. Known keys: %s.",
      paste(unknown, collapse = ", "), paste(names(schema), collapse = ", ")),
      "capabilities")
  }
  out <- list()
  for (key in names(schema)) {
    spec <- schema[[key]]
    value <- if (key %in% names(capabilities)) capabilities[[key]] else spec$default
    if (!spec$check(value)) {
      .backend_adapter_abort(sprintf(
        "Backend adapter capability `%s` must be %s.", key, spec$type),
        paste0("capabilities$", key))
    }
    out[key] <- list(value)
  }
  out
}

#' Construct a backend adapter (internal)
#'
#' @param id Lower-case identifier (`^[a-z][a-z0-9_]*$`), e.g. `"claude"`.
#' @param label Human-readable name.
#' @param capabilities Named list; see `.backend_capability_schema()`.
#' @param new_handler `function(project, options)` returning a handler that
#'   satisfies the assistantUIServer() handler contract.
#' @param new_session_loader `NULL` or `function()` returning a fresh
#'   `on_session_load` callback (per browser session; the shell creates it at the
#'   same point it used to build the backend loader directly).
#' @param job_record_prefix `NULL` or a single string: prefix of background
#'   Job records (e.g. `".claude_bg_"`). The only non-function optional member.
#' @param ... Extra backend-specific members; each must be a function or NULL.
#' @return An object of class `c("aui_backend_<id>", "aui_backend_adapter")`.
#' @noRd
new_backend_adapter <- function(id, label, capabilities, new_handler,
                                list_sessions = NULL, load_session = NULL,
                                new_session_loader = NULL,
                                delete_session = NULL, rename_session = NULL,
                                commands = NULL, mcp_config = NULL,
                                warmup = NULL, reset = NULL, release = NULL,
                                cleanup = NULL, teardown = NULL,
                                set_permission_mode = NULL, set_autorun = NULL,
                                set_run_r_enabled = NULL,
                                job_record_prefix = NULL, ...) {
  extras <- list(...)
  if (length(extras) && (is.null(names(extras)) || any(!nzchar(names(extras))))) {
    .backend_adapter_abort("Extra backend adapter members must be named.", "...")
  }
  clash <- intersect(names(extras), c(.backend_core_fields, .backend_optional_members))
  if (length(clash)) {
    .backend_adapter_abort(sprintf("Duplicate backend adapter member(s): %s.",
                                   paste(clash, collapse = ", ")), clash[[1L]])
  }
  # Validate id first so the class suffix below is well-formed.
  .validate_backend_adapter_id(id)
  x <- list(
    id = id, label = label, capabilities = capabilities, new_handler = new_handler,
    list_sessions = list_sessions, load_session = load_session,
    new_session_loader = new_session_loader,
    delete_session = delete_session, rename_session = rename_session,
    commands = commands, mcp_config = mcp_config,
    warmup = warmup, reset = reset, release = release, cleanup = cleanup,
    teardown = teardown, set_permission_mode = set_permission_mode,
    set_autorun = set_autorun, set_run_r_enabled = set_run_r_enabled,
    job_record_prefix = job_record_prefix
  )
  # `list(a = NULL)` keeps the slot; `c()` with extras would too.
  x <- c(x, extras)
  x$capabilities <- .normalize_backend_capabilities(capabilities)
  class(x) <- c(paste0("aui_backend_", id), "aui_backend_adapter")
  validate_backend_adapter(x)
}

.validate_backend_adapter_id <- function(id) {
  if (!is.character(id) || length(id) != 1L || is.na(id) ||
      !grepl("^[a-z][a-z0-9_]*$", id)) {
    .backend_adapter_abort(
      "Backend adapter member `id` must be a single string matching ^[a-z][a-z0-9_]*$.",
      "id")
  }
  invisible(id)
}

#' Validate a backend adapter (internal); returns it invisibly-unchanged.
#' @noRd
validate_backend_adapter <- function(x) {
  if (!inherits(x, "aui_backend_adapter") || !is.list(x)) {
    .backend_adapter_abort("Not a backend adapter (class `aui_backend_adapter`).")
  }
  .validate_backend_adapter_id(x$id)
  if (!is.character(x$label) || length(x$label) != 1L || is.na(x$label)) {
    .backend_adapter_abort("Backend adapter member `label` must be a single string.",
                           "label")
  }
  if (!is.function(x$new_handler)) {
    .backend_adapter_abort("Backend adapter member `new_handler` must be a function.",
                           "new_handler")
  }
  .normalize_backend_capabilities(x$capabilities)
  prefix <- x$job_record_prefix
  if (!is.null(prefix) && (!is.character(prefix) || length(prefix) != 1L ||
                           is.na(prefix) || !nzchar(prefix))) {
    .backend_adapter_abort(
      "Backend adapter member `job_record_prefix` must be NULL or a single non-empty string.",
      "job_record_prefix")
  }
  for (member in setdiff(names(x), .backend_core_fields)) {
    value <- x[[member]]
    if (!is.null(value) && !is.function(value)) {
      .backend_adapter_abort(sprintf(
        "Backend adapter member `%s` must be NULL or a function.", member), member)
    }
  }
  x
}

.backend_adapter_members_present <- function(x) {
  members <- setdiff(names(x), .backend_core_fields)
  members[vapply(members, function(m) is.function(x[[m]]), logical(1))]
}

# Prints only structural facts (id, label, member names, capability values);
# never member bodies, closure environments, or paths.
#' @export
format.aui_backend_adapter <- function(x, ...) {
  present <- .backend_adapter_members_present(x)
  absent <- setdiff(setdiff(names(x), .backend_core_fields), present)
  cap_line <- function(key, value) {
    shown <- if (is.null(value)) "NULL"
             else if (is.logical(value)) as.character(value)
             else if (!length(value)) "(none)"
             else paste(value, collapse = ", ")
    sprintf("  %s: %s", key, shown)
  }
  caps <- x$capabilities
  c(
    sprintf("<aui_backend_adapter> %s (%s)", x$id, x$label),
    sprintf("members: %s", if (length(present)) paste(present, collapse = ", ") else "(none)"),
    sprintf("unsupported: %s", if (length(absent)) paste(absent, collapse = ", ") else "(none)"),
    sprintf("job_record_prefix: %s", if (is.null(x$job_record_prefix)) "NULL" else "<set>"),
    "capabilities:",
    unlist(Map(cap_line, names(caps), caps), use.names = FALSE)
  )
}

#' @export
print.aui_backend_adapter <- function(x, ...) {
  cat(format(x, ...), sep = "\n")
  invisible(x)
}

#' Does the adapter implement `member`? (internal)
#' @noRd
adapter_supports <- function(adapter, member) {
  is.list(adapter) && is.character(member) && length(member) == 1L &&
    is.function(adapter[[member]])
}

#' Call an optional adapter member with graceful degradation (internal)
#'
#' Absent member → `default`. Erroring member → a classed warning
#' (`aui_backend_adapter_call_error`, carrying `adapter_id`, `member`,
#' `parent`) and `default`. Replaces the addin's silent
#' `tryCatch(attr(handler, x)(), error = function(e) NULL)`: callers that hold a
#' diagnostics service can catch that warning class and record it.
#' @noRd
adapter_call <- function(adapter, member, ..., default = NULL) {
  if (!inherits(adapter, "aui_backend_adapter")) {
    .backend_adapter_abort("adapter_call() needs a backend adapter.")
  }
  fn <- adapter[[member]]
  if (!is.function(fn)) return(default)
  tryCatch(fn(...), error = function(e) {
    warning(structure(
      class = c("aui_backend_adapter_call_error", "warning", "condition"),
      list(
        message = sprintf("Backend adapter `%s` member `%s` failed: %s",
                          adapter$id, member, conditionMessage(e)),
        call = NULL, adapter_id = adapter$id, member = member, parent = e
      )
    ))
    default
  })
}

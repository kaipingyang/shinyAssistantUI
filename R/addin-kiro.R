# Kiro Chat / Kiro Workspace addin entries (spec addin-backend-decoupling 3.1).
#
# The entries run the same addin shell as Claude Code Chat (`.claude_chat_app()`
# with `backend = "kiro"`). Everything Kiro-specific the shell needs lives here:
# the per-project handler router, the permission-mode action, the history
# loader wrapper and the "kiro-cli is missing" notice.

.kiro_addin_command <- function(options) {
  command <- if (is.list(options)) options$command else NULL
  if (is.character(command) && length(command) == 1L && !is.na(command) && nzchar(command)) {
    command
  } else {
    "kiro-cli"
  }
}

# TRUE when `command` resolves to an executable (absolute path or on PATH).
# Checked on every turn/load so installing kiro-cli mid-session just works.
.kiro_cli_available <- function(command = "kiro-cli") {
  if (!is.character(command) || length(command) != 1L || is.na(command) || !nzchar(command)) {
    return(FALSE)
  }
  if (grepl("/", command, fixed = TRUE) || grepl("\\", command, fixed = TRUE)) {
    return(file.exists(command) && !dir.exists(command) &&
             isTRUE(file.access(command, 1L) == 0L))
  }
  if (nzchar(Sys.which(command))) return(TRUE)
  # Plan 189: the official installer puts kiro-cli in ~/.local/bin, which the R
  # session's PATH often lacks (it comes from the login shell at session start).
  .kiro_cli_use_local_bin(command) && nzchar(Sys.which(command))
}

# Prepends ~/.local/bin to this process's PATH when `command` is only found there.
.kiro_cli_use_local_bin <- function(command = "kiro-cli", home = Sys.getenv("HOME", unset = "~")) {
  if (!is.character(command) || length(command) != 1L || is.na(command) || !nzchar(command) ||
      grepl("/", command, fixed = TRUE) || grepl("\\", command, fixed = TRUE)) return(FALSE)
  dir <- file.path(path.expand(home), ".local", "bin")
  candidate <- file.path(dir, command)
  if (!file.exists(candidate) || dir.exists(candidate) || !isTRUE(file.access(candidate, 1L) == 0L)) {
    return(FALSE)
  }
  path <- Sys.getenv("PATH")
  parts <- strsplit(path, .Platform$path.sep, fixed = TRUE)[[1L]]
  if (!dir %in% parts) Sys.setenv(PATH = paste(c(dir, parts), collapse = .Platform$path.sep))
  TRUE
}

# Plan 189: kiro-cli's "not logged in" answer (ACP -32000).
.kiro_is_auth_error <- function(text) {
  is.character(text) && length(text) == 1L && !is.na(text) &&
    grepl("-32000", text, fixed = TRUE) &&
    grepl("Authentication required|Not logged in", text, ignore.case = TRUE)
}

.kiro_auth_hint <- paste0(
  "Kiro needs an API key: click \"Set Kiro API key\" above (or run `kiro-cli login` ",
  "in a terminal), then send the message again."
)

.kiro_cli_missing_message <- function(command = "kiro-cli") {
  paste0(
    "Kiro CLI (`", basename(command), "`) was not found. Click \"Install kiro-cli\" ",
    "above (or install it from a terminal), then send the message again."
  )
}

.kiro_permission_options <- function() {
  list(
    list(value = "ask", label = "Ask",
         description = "Ask before each tool call Kiro wants to run"),
    list(value = "trust_all", label = "Trust all",
         description = "Approve every Kiro tool call automatically (use with care)")
  )
}

# Kiro's own slash commands (/compact, /context, ...) arrive through
# `adapter$commands()`; the Claude client actions (context ring, compact, model,
# MCP status) have no Kiro implementation and are not offered.
.kiro_action_items <- function(include_export = TRUE) {
  Filter(function(item) identical(item$id, "export-support-bundle"),
         .claude_action_items(include_export = include_export))
}

# The shell's single handler for the Kiro backend. Each turn is routed to the
# handler of the thread's project (one ACP process per project, created on first
# use by the adapter); the handler contract (R5.1) is unchanged.
.kiro_shell_handler <- function(adapter, project_for,
                                cli_available = function() TRUE,
                                command = "kiro-cli",
                                permission_mode = "ask",
                                cli_gate = function() NULL,
                                on_auth_error = NULL) {
  state <- new.env(parent = emptyenv())
  state$mode <- if (identical(permission_mode, "trust_all")) "trust_all" else "ask"

  handler <- function(message, thread_id, ..., project = NULL) {
    args <- list(message = message, thread_id = thread_id, ...)
    on_error <- args$on_error
    if (!isTRUE(cli_available())) {
      if (is.function(on_error)) on_error(.kiro_cli_missing_message(command))
      return(invisible(NULL))
    }
    # OPT-022: no v2-engine fallback for new turns.
    blocked <- tryCatch(cli_gate(), error = function(e) NULL)
    if (is.character(blocked) && length(blocked) == 1L && nzchar(blocked)) {
      if (is.function(on_error)) on_error(blocked)
      return(invisible(NULL))
    }
    # Plan 189: an authentication error shows the "Set Kiro API key" notice.
    if (is.function(on_error) && is.function(on_auth_error)) {
      args$on_error <- function(message, ...) {
        if (.kiro_is_auth_error(message)) {
          tryCatch(on_auth_error(), error = function(e) NULL)
          message <- paste0(message, "\n\n", .kiro_auth_hint)
        }
        on_error(message, ...)
      }
    }
    target <- project_for(thread_id, project)
    inner <- adapter$handler_for(target)
    params <- names(formals(inner))
    call_args <- if ("..." %in% params) args else args[names(args) %in% params]
    do.call(inner, call_args)
  }

  attr(handler, "supports_concurrent_threads") <- TRUE
  attr(handler, "action_handler") <- function(id, thread_id = NULL,
                                              send_action_result = function(...) NULL) {
    id <- as.character(id)[[1L]]
    mcp_action <- .claude_mcp_action(id)
    if (!is.null(mcp_action)) {
      # Plan 201: inspector MCP tab (status / reconnect; no enable/disable in Kiro).
      tryCatch({
        inner <- adapter$handler_for(project_for(thread_id, NULL))
        status_of <- attr(inner, "mcp_status", exact = TRUE)
        reset <- attr(inner, "mcp_reset", exact = TRUE)
        if (!is.function(status_of)) status_of <- function(thread_id) NULL
        .kiro_run_mcp_action(
          mcp_action, thread_id, status_of, reset,
          ok = function(msg, value = NULL) send_action_result(msg, "ok", value = value),
          err = function(msg) send_action_result(msg, "error"),
          progress = function(msg) send_action_result(msg, "progress")
        )
      }, error = function(error) send_action_result(conditionMessage(error), "error"))
      return(invisible(NULL))
    }
    if (!startsWith(id, "permissions:")) {
      send_action_result(paste0("Not available with Kiro: ", id), "error")
      return(invisible(NULL))
    }
    mode <- sub("^permissions:", "", id)
    failure <- tryCatch({
      adapter$set_permission_mode(mode)
      NULL
    }, error = function(error) conditionMessage(error))
    if (is.null(failure)) {
      state$mode <- mode
      send_action_result(paste0("Kiro permission mode: ", mode), "ok", value = mode)
    } else {
      send_action_result(failure, "error")
    }
    invisible(NULL)
  }
  attr(handler, "ui_capabilities") <- list(
    permission_mode = list(value = state$mode, options = .kiro_permission_options()),
    # OPT-019: user-facing text names Kiro, not Claude.
    agent_label = "Kiro",
    # Plan 201: inspector MCP tab; Kiro has no enable/disable method.
    mcp = list(version = 1L, toggle = FALSE)
  )
  # Current (adapter-wide) mode, so a browser session opened later shows it.
  attr(handler, "permission_mode") <- function() state$mode
  handler
}

# History loader with the shell's project routing. A missing CLI answers with
# one assistant notice instead of failing inside the ACP spawn.
.kiro_shell_session_loader <- function(adapter, project_for,
                                       cli_available = function() TRUE,
                                       command = "kiro-cli",
                                       on_loaded = NULL) {
  function(session_id, thread_id, send_thread, cursor = NULL, limit = 50L,
           project = NULL, on_status = NULL) {
    if (!isTRUE(cli_available())) {
      text <- .kiro_cli_missing_message(command)
      if (is.function(on_status)) tryCatch(on_status("error", text), error = function(e) NULL)
      send_thread(list(list(
        id = paste0("h-", session_id, "-cli-missing"), role = "assistant",
        content = list(list(type = "text", text = text)),
        status = list(type = "complete", reason = "stop")
      )), cursor = NULL, has_more = FALSE)
      return(invisible(NULL))
    }
    target <- project_for(thread_id, project)
    result <- adapter$load_session(
      session_id, thread_id, send_thread, cursor = cursor, limit = limit,
      project = target, on_status = on_status
    )
    if (is.function(on_loaded) && inherits(result, "promise")) {
      result <- promises::then(result, function(value) {
        tryCatch(on_loaded(target), error = function(error) NULL)
        value
      })
    }
    result
  }
}

#' Open a project-rooted Kiro chat inside RStudio
#'
#' Launches the same chat shell as [claude_addin()] (sidebar history, working
#' directory and favourites, settings, `run_r` with output review, AskUserForm,
#' diagnostics, background Job) with **Kiro** (`kiro-cli acp`) as the backend.
#' The sidebar lists Kiro sessions whose working directory is the project
#' (`~/.kiro/sessions/cli`), opening one replays it through ACP `session/load`,
#' and the slash menu shows Kiro's own commands once a session has started.
#'
#' Registered as the RStudio addin **"Kiro Chat"**; also callable
#' programmatically. Requires `kiro-cli` on `PATH` (signed in); when it is
#' missing the chat opens and explains how to install it instead of failing.
#'
#' @inheritParams claude_addin
#' @param project Project root (Kiro's working directory). Defaults to the
#'   active RStudio project, else [getwd()].
#' @param permission_mode Kiro tool-use policy: `"ask"` (default; every tool
#'   call Kiro requests shows an approval card) or `"trust_all"` (approve every
#'   request automatically). Can be changed in the composer while chatting; the
#'   composer choice is remembered and used when this argument is not given.
#'   An explicit value applies to this launch only.
#' @param options Optional list of Kiro process options: `command` (default
#'   `"kiro-cli"`), `args` (default `"acp"`) and `env` (named character vector
#'   of extra environment variables for the Kiro process).
#' @return Invisibly, the result of [shiny::runGadget()] or the background-job
#'   launcher metadata.
#' @export
#' @examples
#' \dontrun{
#'   kiro_addin()
#'   kiro_addin(permission_mode = "trust_all")
#' }
kiro_addin <- function(project = NULL,
                       viewer = c("pane", "dialog", "browser"),
                       permission_mode = c("ask", "trust_all"),
                       options = NULL,
                       background = TRUE) {
  .launch_claude_addin(
    project = project,
    viewer = match.arg(viewer),
    # Plan 176: NULL (not given) -> persisted kiro/settings.json mode at launch.
    permission_mode = if (missing(permission_mode)) NULL else match.arg(permission_mode),
    prewarm = FALSE,
    models = NULL,
    options = options,
    background = background,
    backend = "kiro"
  )
}

#' Open a multi-project Kiro Workspace inside RStudio
#'
#' Launches the same Kiro chat as [kiro_addin()] in workspace mode: sessions
#' are grouped and routed by project (one Kiro process per project), and up to
#' four different threads may run concurrently.
#'
#' @inheritParams kiro_addin
#' @inheritParams claude_workspace_addin
#' @return Invisibly, the result of [shiny::runGadget()] or the background-job
#'   launcher metadata.
#' @export
#' @examples
#' \dontrun{
#'   kiro_workspace_addin()
#'   kiro_workspace_addin(projects = c("~/project-a", "~/project-b"))
#' }
kiro_workspace_addin <- function(project = NULL,
                                 projects = NULL,
                                 viewer = c("pane", "dialog", "browser"),
                                 permission_mode = c("ask", "trust_all"),
                                 options = NULL,
                                 background = TRUE) {
  .launch_claude_addin(
    project = project,
    viewer = match.arg(viewer),
    # Plan 176: NULL (not given) -> persisted kiro/settings.json mode at launch.
    permission_mode = if (missing(permission_mode)) NULL else match.arg(permission_mode),
    prewarm = FALSE,
    models = NULL,
    options = options,
    background = background,
    workspace = TRUE,
    projects = projects,
    backend = "kiro"
  )
}

# Claude Code backend adapter (spec addin-backend-decoupling task 1.2).
#
# Pure delegation: every member forwards to an existing handler attribute
# (set by make_claude_handler()) or an existing helper. No logic is moved here;
# the addin keeps building the handler and passes it in.

.claude_adapter_option_values <- function(capability) {
  options <- if (is.list(capability)) capability$options else NULL
  if (!is.list(options) || !length(options)) return(NULL)
  values <- vapply(options, function(option) {
    value <- if (is.list(option)) option$value else option
    if (is.character(value) && length(value) == 1L && !is.na(value)) value
    else NA_character_
  }, character(1))
  values <- values[!is.na(values)]
  if (length(values)) unname(values) else NULL
}

#' Build the Claude backend adapter around an already-built handler (internal)
#'
#' @param handler The handler returned by `make_claude_handler()`. For now
#'   `new_handler()` ignores its arguments and returns this handler; moving
#'   handler construction behind the adapter is a later step.
#' @param session_map_path,archived_path Addin persistence paths. When NULL the
#'   path-bound session members (`load_session`, `rename_session`,
#'   `delete_session`) are NULL (unsupported) rather than guessing a location.
#' @noRd
claude_adapter <- function(handler, session_map_path = NULL, archived_path = NULL) {
  if (!is.function(handler)) {
    .backend_adapter_abort("claude_adapter(): `handler` must be a function.",
                           "handler")
  }
  forward <- function(name) {
    fn <- attr(handler, name, exact = TRUE)
    if (is.function(fn)) function(...) fn(...) else NULL
  }
  ui_caps <- attr(handler, "ui_capabilities", exact = TRUE)
  permission_modes <- .claude_adapter_option_values(
    if (is.list(ui_caps)) ui_caps$permission_mode else NULL)

  has_map <- is.character(session_map_path) && length(session_map_path) == 1L
  has_archive <- is.character(archived_path) && length(archived_path) == 1L

  load_session <- NULL
  if (has_map) {
    loader <- NULL
    load_session <- function(session_id, thread_id, send_thread, cursor = NULL,
                             limit = 50L, project = NULL) {
      if (is.null(loader)) {
        loader <<- make_claude_session_loader(session_map_path = session_map_path)
      }
      .call_compatible_callback(loader, list(
        session_id = session_id, thread_id = thread_id, send_thread = send_thread,
        cursor = cursor, limit = limit, project = project
      ))
    }
  }

  new_backend_adapter(
    id = "claude",
    label = "Claude Code",
    capabilities = list(
      permission_modes = permission_modes %||% character(0),
      models = .claude_adapter_option_values(
        if (is.list(ui_caps)) ui_caps$model else NULL),
      slash_actions = character(0),
      concurrent_threads = isTRUE(attr(handler, "supports_concurrent_threads",
                                       exact = TRUE)),
      mcp_injection = TRUE,
      compaction = TRUE,
      history_paging = TRUE,
      image_input = TRUE
    ),
    new_handler = function(project = NULL, options = NULL) handler,
    list_sessions = function(project, limit = NULL, cursor = NULL,
                             archived_ids = character(0)) {
      .call_compatible_callback(list_claude_sessions, list(
        directory = project, limit = limit, archived_ids = archived_ids
      ))
    },
    load_session = load_session,
    delete_session = if (has_map && has_archive) {
      function(session_id, project = NULL, on_reappear = function() invisible(NULL)) {
        .claude_delete_session(session_id, project, handler,
                               archived_path = archived_path,
                               session_map_path = session_map_path,
                               on_reappear = on_reappear)
      }
    },
    rename_session = if (has_map) {
      function(thread_id, title, project = NULL) {
        .claude_rename_session(thread_id, title, session_map_path,
                               directory = project)
      }
    },
    commands = function(project) load_claude_skills(project_dir = project),
    # Claude's ClaudeAgentOptions$mcp_servers already uses the shell's format.
    mcp_config = function(servers) servers,
    warmup = forward("warmup"),
    reset = forward("reset_clients"),
    release = forward("release_session"),
    cleanup = forward("cleanup"),
    teardown = forward("teardown"),
    set_permission_mode = forward("set_default_permission_mode"),
    set_autorun = forward("set_autorun"),
    set_run_r_enabled = forward("set_run_r_enabled"),
    job_record_prefix = ".claude_bg_"
  )
}

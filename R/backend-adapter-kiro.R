# Kiro backend adapter (spec addin-backend-decoupling task 2.2, design §4).
#
# Wraps make_kiro_handler() (ACP over `kiro-cli acp`). Session list reads only
# the small header json files Kiro keeps next to each transcript
# (`~/.kiro/sessions/cli/<id>.json`, plus the v2 store, R/kiro-session-files.R).
# History is displayed from the transcript files (OPT-016); the thread is bound
# to the session and ACP `session/load` runs lazily on the first send (R2.3).
# Without a transcript on disk the ACP replay below is the fallback.
#
# v1 decisions (plan 175):
# - delete_session / rename_session are NULL: Kiro owns its session files and
#   has no ACP method for either; the shell hides both entries.
# - Thoughts are not part of reloaded history (same as Claude history).
# - Kiro replays the whole conversation; paging slices the converted messages
#   newest-first in R (cursor = 1-based index of the oldest message already
#   sent). Converted messages of the last few threads are kept for "load older".

.kiro_default_sessions_root <- function() {
  file.path(path.expand("~"), ".kiro", "sessions", "cli")
}

# Root override for tests/diagnostics: argument > option > env var > default.
.kiro_sessions_root <- function(root = NULL) {
  if (is.character(root) && length(root) == 1L && !is.na(root) && nzchar(root)) return(root)
  opt <- getOption("shinyAssistantUI.kiro_sessions_dir")
  if (is.character(opt) && length(opt) == 1L && !is.na(opt) && nzchar(opt)) return(opt)
  env <- Sys.getenv("SHINYASSISTANTUI_KIRO_SESSIONS_DIR", "")
  if (nzchar(env)) return(env)
  .kiro_default_sessions_root()
}

.kiro_normalize_dir <- function(path) {
  if (!is.character(path) || length(path) != 1L || is.na(path) || !nzchar(path)) return(NA_character_)
  out <- tryCatch(normalizePath(path.expand(path), winslash = "/", mustWork = FALSE),
                  error = function(error) path)
  sub("(.)/+$", "\\1", out)
}

# ISO-8601 (nanosecond precision, "Z") -> epoch milliseconds (numeric), the unit
# list_claude_sessions() uses for createdAt. NA when unparsable.
.kiro_epoch_ms <- function(value) {
  if (!is.character(value) || length(value) != 1L || is.na(value)) return(NA_real_)
  base <- as.POSIXct(substr(value, 1L, 19L), format = "%Y-%m-%dT%H:%M:%S", tz = "UTC")
  if (is.na(base)) return(NA_real_)
  frac <- regmatches(value, regexpr("^[^.]*\\.([0-9]+)", value))
  frac <- if (length(frac)) suppressWarnings(as.numeric(paste0("0.", sub("^[^.]*\\.", "", frac)))) else 0
  if (is.na(frac)) frac <- 0
  (as.numeric(base) + frac) * 1000
}

.kiro_parse_json <- function(text) {
  tryCatch(jsonlite::fromJSON(text, simplifyVector = FALSE), error = function(error) NULL)
}

# Read the top-level scalar fields of one header file with bounded I/O. The
# scalars precede the (possibly multi-MB) `session_state` object, so only a
# prefix is read and cut just before that key. Without the key in the prefix
# the whole file is parsed only when it is at most `max_full_bytes`.
.kiro_read_session_header <- function(path, prefix_bytes = 65536L,
                                      max_full_bytes = 2 * 1024^2) {
  size <- suppressWarnings(file.size(path))
  if (is.na(size) || size <= 0) return(NULL)
  raw <- tryCatch({
    con <- file(path, "rb")
    on.exit(close(con), add = TRUE)
    readBin(con, "raw", n = min(size, prefix_bytes))
  }, error = function(error) NULL)
  if (!length(raw)) return(NULL)
  as_text <- function(bytes) {
    text <- tryCatch(rawToChar(bytes), error = function(error) NULL)
    if (is.null(text)) return(NULL)
    Encoding(text) <- "UTF-8"
    text
  }
  header <- NULL
  if (size <= prefix_bytes) {
    text <- as_text(raw)
    if (!is.null(text)) header <- .kiro_parse_json(text)
  } else {
    pos <- grepRaw("\"session_state\"[[:space:]]*:", raw)
    if (length(pos) && pos > 1L) {
      text <- as_text(raw[seq_len(pos - 1L)])
      if (!is.null(text)) header <- .kiro_parse_json(paste0(sub(",[[:space:]]*$", "", text), "}"))
    }
    if (is.null(header) && size <= max_full_bytes) {
      text <- tryCatch(paste(readLines(path, warn = FALSE, encoding = "UTF-8"), collapse = "\n"),
                       error = function(error) NULL)
      if (!is.null(text)) header <- .kiro_parse_json(text)
    }
  }
  if (!is.list(header) || is.null(names(header))) return(NULL)
  text_field <- function(name) {
    value <- header[[name]]
    if (is.character(value) && length(value) == 1L && !is.na(value)) value else NULL
  }
  id <- text_field("session_id")
  if (is.null(id) || !nzchar(id)) return(NULL)
  list(
    session_id = id,
    cwd = text_field("cwd"),
    created_at = text_field("created_at"),
    updated_at = text_field("updated_at"),
    title = text_field("title"),
    parent_session_id = text_field("parent_session_id"),
    session_created_reason = text_field("session_created_reason"),
    transcript = sub("\\.json$", ".jsonl", path),
    store = "v1"
  )
}

# Top-level (user) sessions only. Kiro 3.7.1 writes
# session_created_reason = "subagent" for top-level ACP/CLI sessions too, so a
# set parent_session_id is the subagent marker (plan 175 §2).
.kiro_is_subagent_header <- function(header) {
  parent <- header$parent_session_id
  is.character(parent) && length(parent) == 1L && nzchar(parent)
}

#' List Kiro CLI sessions for a project (internal)
#'
#' @param project Project directory; sessions whose normalized `cwd` equals it
#'   are returned. `NULL` returns every top-level session.
#' @param limit Maximum number of sessions, or `NULL` for all.
#' @param cursor `NULL` or the `next_cursor` attribute of a previous page.
#' @param archived_ids Session ids marked `archived = TRUE`.
#' @param root Sessions directory (see `.kiro_sessions_root()`).
#' @return Same element shape as [list_claude_sessions()] (`id`, `title`,
#'   `preview`, `createdAt` in epoch ms, `archived`), newest first. Attribute
#'   `next_cursor` is set when more sessions remain.
#' @noRd
list_kiro_sessions <- function(project = NULL, limit = NULL, cursor = NULL,
                               archived_ids = character(), root = NULL) {
  dir <- .kiro_sessions_root(root)
  files <- tryCatch(list.files(dir, pattern = "\\.json$", full.names = TRUE),
                    error = function(error) character())
  target <- if (is.null(project)) NULL else .kiro_normalize_dir(project)
  # v1 headers (`cli/<id>.json`) and v2 headers (`<hash>/<id>/session.json`,
  # OPT-016); one row per id, the most recently updated copy wins.
  headers <- c(
    lapply(files, function(path) tryCatch(.kiro_read_session_header(path), error = function(e) NULL)),
    lapply(.kiro_v2_header_paths(root), function(path) {
      tryCatch(.kiro_read_v2_header(path), error = function(e) NULL)
    })
  )
  rows <- list()
  for (header in headers) {
    if (is.null(header) || .kiro_is_subagent_header(header)) next
    if (!is.null(target) && !identical(.kiro_normalize_dir(header$cwd %||% ""), target)) next
    # OPT-017: sessions Kiro created but never prompted are not history.
    if (!.kiro_has_transcript(header)) next
    updated <- .kiro_epoch_ms(header$updated_at %||% NA_character_)
    if (is.na(updated)) updated <- .kiro_epoch_ms(header$created_at %||% NA_character_)
    sort_key <- if (is.na(updated)) -Inf else updated
    previous <- rows[[header$session_id]]
    if (!is.null(previous) && previous$.sort >= sort_key) next
    display <- .kiro_session_display(header)
    rows[[header$session_id]] <- list(
      id = header$session_id,
      title = display$title,
      preview = display$preview,
      createdAt = if (is.na(updated)) NULL else updated,
      .sort = sort_key
    )
  }
  rows <- unname(rows)
  if (length(rows)) {
    keys <- vapply(rows, function(row) row$.sort, numeric(1))
    ids <- vapply(rows, function(row) row$id, character(1))
    rows <- rows[order(-keys, ids)]
  }
  rows <- lapply(rows, function(row) { row$.sort <- NULL; row })
  offset <- suppressWarnings(as.integer(cursor %||% 0L))
  if (length(offset) != 1L || is.na(offset) || offset < 0L) offset <- 0L
  total <- length(rows)
  rows <- if (offset >= total) list() else rows[seq.int(offset + 1L, total)]
  next_cursor <- NULL
  if (!is.null(limit) && is.numeric(limit) && length(limit) == 1L && !is.na(limit) &&
      length(rows) > limit) {
    rows <- rows[seq_len(max(0L, as.integer(limit)))]
    next_cursor <- as.character(offset + length(rows))
  }
  out <- .annotate_archived(rows, archived_ids)
  attr(out, "next_cursor") <- next_cursor
  out
}

# Find one header by id (for the cwd of a session loaded outside a project).
.kiro_session_header <- function(session_id, root = NULL) {
  if (!is.character(session_id) || length(session_id) != 1L ||
      !grepl("^[A-Za-z0-9_-]+$", session_id)) return(NULL)
  path <- file.path(.kiro_sessions_root(root), paste0(session_id, ".json"))
  if (!file.exists(path)) return(NULL)
  .kiro_read_session_header(path)
}

# Replayed ACP session/update payloads -> ThreadMessageLike list, the shape
# .claude_msgs_to_thread() produces for the shell's history path.
.kiro_updates_to_thread <- function(updates, session_id = "kiro") {
  messages <- list()
  current <- NULL
  tool_index <- list()   # toolCallId -> part index in `current`
  serial <- 0L
  flush <- function() {
    if (!is.null(current) && length(current$content)) {
      messages[[length(messages) + 1L]] <<- current
    }
    current <<- NULL
    tool_index <<- list()
  }
  open <- function(role) {
    if (!is.null(current) && identical(current$role, role)) return(invisible(NULL))
    flush()
    serial <<- serial + 1L
    current <<- list(id = paste0("h-", session_id, "-", serial), role = role, content = list())
    if (identical(role, "assistant")) current$status <<- list(type = "complete", reason = "stop")
    invisible(NULL)
  }
  append_text <- function(text) {
    n <- length(current$content)
    if (n && identical(current$content[[n]]$type, "text")) {
      current$content[[n]]$text <<- paste0(current$content[[n]]$text, text)
    } else {
      current$content[[n + 1L]] <<- list(type = "text", text = text)
    }
  }
  args_text <- function(args) {
    tryCatch(as.character(jsonlite::toJSON(args, auto_unbox = TRUE)), error = function(error) "{}")
  }
  for (update in updates) {
    if (!is.list(update)) next
    kind <- .kiro_scalar_text(update$sessionUpdate)
    if (kind %in% c("user_message_chunk", "agent_message_chunk")) {
      content <- update$content
      if (!is.list(content) || !identical(content$type, "text")) next
      text <- .kiro_scalar_text(content$text)
      if (!nzchar(text)) next
      open(if (identical(kind, "user_message_chunk")) "user" else "assistant")
      append_text(text)
    } else if (identical(kind, "tool_call")) {
      id <- .kiro_scalar_text(update$toolCallId)
      if (!nzchar(id)) next
      open("assistant")
      args <- if (is.list(update$rawInput)) update$rawInput else list()
      name <- .kiro_scalar_text(update$title)
      if (!nzchar(name)) name <- .kiro_scalar_text(update$kind, "Kiro tool")
      current$content[[length(current$content) + 1L]] <- list(
        type = "tool-call", toolCallId = id, toolName = name,
        args = args, argsText = args_text(args),
        result = "Session ended", isError = FALSE,
        artifact = list(isError = FALSE)
      )
      tool_index[[id]] <- length(current$content)
    } else if (identical(kind, "tool_call_update")) {
      id <- .kiro_scalar_text(update$toolCallId)
      at <- tool_index[[id]]
      if (is.null(at)) next
      part <- current$content[[at]]
      if (is.list(update$rawInput) && length(update$rawInput) && !length(part$args)) {
        part$args <- update$rawInput
        part$argsText <- args_text(part$args)
      }
      status <- .kiro_scalar_text(update$status)
      if (status %in% c("completed", "failed")) {
        text <- .kiro_tool_result_text(update)
        failed <- identical(status, "failed")
        part$result <- if (nzchar(text)) .claude_ui_tool_result(text) else "(no output)"
        part$isError <- failed
        part$artifact <- list(isError = failed)
      }
      current$content[[at]] <- part
    }
    # agent_thought_chunk, plan, available_commands_update, ...: not history.
  }
  flush()
  messages
}

# Newest-first paging over an already converted message list.
.kiro_history_page <- function(messages, cursor = NULL, limit = 50L) {
  n <- length(messages)
  end <- if (is.null(cursor)) n else suppressWarnings(as.integer(cursor)) - 1L
  if (length(end) != 1L || is.na(end) || end < 0L) end <- 0L
  end <- min(end, n)
  limit <- suppressWarnings(as.integer(limit %||% 50L))
  if (length(limit) != 1L || is.na(limit) || limit < 1L) limit <- 50L
  if (end < 1L) return(list(messages = list(), cursor = NULL, has_more = FALSE))
  start <- max(1L, end - limit + 1L)
  list(
    messages = messages[seq.int(start, end)],
    cursor = if (start > 1L) as.character(start) else NULL,
    has_more = start > 1L
  )
}

# Shell MCP server list (named list, Claude ClaudeAgentOptions$mcp_servers
# format: list(type, command, args, env)) -> ACP `mcpServers` (spike plan 175:
# Kiro 3.7.1 loads stdio servers in this shape). HTTP servers map to ACP http;
# in-process ("sdk") servers cannot cross the process boundary and are dropped.
.kiro_mcp_config <- function(servers) {
  if (!is.list(servers) || !length(servers)) return(list())
  pairs <- function(values) {
    if (is.null(values) || !length(values)) return(list())
    values <- as.list(values)
    keys <- names(values)
    if (is.null(keys)) return(list())
    unname(Map(function(key, value) list(name = key, value = as.character(value)[1L]),
               keys, values))
  }
  out <- list()
  for (name in names(servers)) {
    server <- servers[[name]]
    if (!is.list(server) || !nzchar(name)) next
    type <- .kiro_scalar_text(server$type, "stdio")
    if (identical(type, "stdio") && is.character(server$command) && length(server$command) == 1L) {
      out[[length(out) + 1L]] <- list(
        name = name, command = server$command,
        args = as.list(as.character(unlist(server$args %||% list()))),
        env = pairs(server$env)
      )
    } else if (type %in% c("http") && is.character(server$url) && length(server$url) == 1L) {
      out[[length(out) + 1L]] <- list(type = "http", name = name, url = server$url,
                                      headers = pairs(server$headers))
    }
  }
  out
}

# Claude-style MCP tool name (`mcp__server__tool`) -> Kiro tool id (`server::tool`).
.kiro_tool_pin <- function(tool) sub("^mcp__([^_]+(?:_[^_]+)*?)__", "\\1::", tool, perl = TRUE)

# OPT-015: the shell tools Kiro must never defer (run_r, AskUserForm). Pinning a
# tool whose server is not attached (run_r switched off) is harmless.
.kiro_shell_tool_pins <- function() {
  .kiro_tool_pin(c("mcp__r_session__run_r", .ASK_FORM_TOOL))
}

# OPT-015: Kiro steering text for the attached shell MCP servers (`r_session`,
# `ui`). Even with the tools pinned, real Kiro first went looking for run_r in
# the shell / its MCP config. Short and UI-first, like `.addin_context_text`.
.kiro_shell_steering <- function(server_names) {
  server_names <- as.character(server_names %||% character())
  lines <- character()
  if ("r_session" %in% server_names) {
    lines <- c(lines, paste0(
      "- `run_r` (MCP server `r_session`) runs R code in the user's live RStudio ",
      "R session (their .GlobalEnv) and returns the console output. Use it whenever ",
      "you need to evaluate R code or inspect the user's R objects."))
  }
  if ("ui" %in% server_names) {
    lines <- c(lines, paste0(
      "- `AskUserForm` (MCP server `ui`) asks the user through a form in the chat. ",
      "Whenever you need the user's input, a decision or a confirmation, use it ",
      "instead of writing a plain-text question and stopping."))
  }
  if (!length(lines)) return("")
  paste(c(
    "You are assisting a user inside the RStudio IDE through the shinyAssistantUI chat.",
    "These tools are already in your tool list; call them directly (do not look for them in the shell, on PATH or in MCP config files):",
    lines
  ), collapse = "\n")
}

.kiro_command_items <- function(commands) {
  items <- list()
  for (command in commands %||% list()) {
    name <- sub("^/", "", .kiro_scalar_text(if (is.list(command)) command$name else NULL))
    if (!nzchar(name)) next
    items[[length(items) + 1L]] <- list(
      name = name,
      description = .kiro_scalar_text(command$description),
      prompt = paste0("/", name),
      category = "Kiro Commands",
      source = "kiro",
      kind = "command"
    )
  }
  items
}

# Handler-independent parts of the Kiro backend (spec 3.1): the main-session
# Background Job manager needs the id and record prefix before any handler.
.kiro_backend_static <- function() {
  list(id = "kiro", job_record_prefix = ".kiro_bg_", mcp_config = .kiro_mcp_config)
}

#' Build the Kiro backend adapter (internal)
#'
#' @param options Default handler options merged under the `options` passed to
#'   `new_handler()`: `command`, `args`, `env`, `permission_mode` (`"ask"` /
#'   `"trust_all"`), `mcp_servers` (shell format, or `function(thread_id)`
#'   returning it), `pin_tools` (Kiro tool ids never deferred; defaults to the
#'   shell's run_r and AskUserForm when `mcp_servers` is given, `character()`
#'   turns it off), `steering` (string or `function(thread_id)`; defaults to
#'   `.kiro_shell_steering()` of the attached shell servers, `""` turns it off),
#'   `mcp_ready_timeout` (seconds; see make_kiro_handler()), `client_factory`.
#' @param sessions_root Header directory override (tests).
#' @noRd
# ACP launch args for the addin. kiro-cli >= 3.x picks the agent engine by
# itself: v3 (the current KAS engine) by default, but it silently falls back
# to the older v2 engine for some client names or when a v2-only flag is
# given. Pin v3 explicitly when this kiro-cli knows `--agent-engine`; older
# CLIs without the flag keep plain "acp". Probed once per command (cached).
.kiro_acp_args_cache <- new.env(parent = emptyenv())

.kiro_acp_args_cache_reset <- function() {
  rm(list = ls(.kiro_acp_args_cache, all.names = TRUE), envir = .kiro_acp_args_cache)
  invisible(NULL)
}

.kiro_acp_help_text <- function(command) {
  if (!requireNamespace("processx", quietly = TRUE)) return("")
  out <- processx::run(command, c("acp", "--help"), error_on_status = FALSE,
                       timeout = 10, stdin = NULL)
  paste(out$stdout, out$stderr)
}

.kiro_default_acp_args <- function(command = "kiro-cli", help = .kiro_acp_help_text) {
  key <- as.character(command)[[1L]]
  cached <- .kiro_acp_args_cache[[key]]
  if (!is.null(cached)) return(cached)
  text <- tryCatch(paste(help(key), collapse = "\n"), error = function(e) "")
  args <- if (grepl("--agent-engine", text, fixed = TRUE)) c("acp", "--agent-engine", "v3") else "acp"
  assign(key, args, envir = .kiro_acp_args_cache)
  args
}

kiro_adapter <- function(options = list(), sessions_root = NULL) {
  state <- new.env(parent = emptyenv())
  state$handlers <- list()      # normalized project -> handler
  state$history <- list()       # thread id -> list(session_id, messages)
  state$permission_mode <- options$permission_mode %||% "ask"
  options$permission_mode <- NULL
  history_entries <- 3L

  project_key <- function(project) {
    key <- .kiro_normalize_dir(project %||% "")
    if (is.na(key)) "" else key
  }

  new_handler <- function(project = NULL, options = NULL) {
    opts <- utils::modifyList(state$default_options, options %||% list())
    mode <- (options %||% list())$permission_mode %||% state$permission_mode
    servers <- opts$mcp_servers
    acp_servers <- if (is.function(servers)) {
      function(thread_id) .kiro_mcp_config(servers(thread_id))
    } else {
      .kiro_mcp_config(servers)
    }
    handler <- make_kiro_handler(
      command = opts$command %||% "kiro-cli",
      args = opts$args %||% .kiro_default_acp_args(opts$command %||% "kiro-cli"),
      cwd = project %||% getwd(),
      # The ~/.bashrc key fallback is read when kiro-cli starts (field report 2026-12-02).
      env = local({ base <- opts$env; function() .kiro_child_env(base) }),
      approval = !identical(mode, "trust_all"),
      client_factory = opts$client_factory %||% .acp_client,
      mcp_servers = acp_servers,
      mcp_ready_timeout = opts$mcp_ready_timeout %||% 10,
      # OPT-015: keep the shell's own tools out of Kiro's deferred tool search.
      pin_tools = if (!is.null(opts$pin_tools)) {
        opts$pin_tools
      } else if (!is.null(servers)) {
        .kiro_shell_tool_pins()
      },
      # OPT-015: short per-thread note naming the attached shell tools.
      steering = if (!is.null(opts$steering)) {
        opts$steering
      } else if (is.function(servers)) {
        function(thread_id) .kiro_shell_steering(names(servers(thread_id)))
      } else if (!is.null(servers)) {
        .kiro_shell_steering(names(servers))
      }
    )
    key <- project_key(project)
    previous <- state$handlers[[key]]
    state$handlers[[key]] <- handler
    if (is.function(previous) && !identical(previous, handler)) {
      teardown <- attr(previous, "teardown", exact = TRUE)
      if (is.function(teardown)) tryCatch(teardown(), error = function(error) NULL)
    }
    handler
  }
  state$default_options <- options

  handler_for <- function(project, create = TRUE) {
    handler <- state$handlers[[project_key(project)]]
    if (is.null(handler) && length(state$handlers) == 1L && is.null(project)) {
      handler <- state$handlers[[1L]]
    }
    if (is.null(handler) && isTRUE(create)) handler <- new_handler(project)
    handler
  }

  remember <- function(thread_id, session_id, messages) {
    history <- state$history
    history[[thread_id]] <- NULL
    history[[thread_id]] <- list(session_id = session_id, messages = messages)
    if (length(history) > history_entries) {
      history <- history[seq.int(length(history) - history_entries + 1L, length(history))]
    }
    state$history <- history
  }

  send_page <- function(send_thread, messages, cursor, limit) {
    page <- .kiro_history_page(messages, cursor, limit)
    send_thread(page$messages, cursor = page$cursor, has_more = page$has_more)
    invisible(page)
  }

  load_session <- function(session_id, thread_id, send_thread, cursor = NULL,
                           limit = 50L, project = NULL, on_status = NULL) {
    cached <- state$history[[thread_id %||% ""]]
    if (!is.null(cursor) && !is.null(cached) && identical(cached$session_id, session_id)) {
      return(promises::promise_resolve(send_page(send_thread, cached$messages, cursor, limit)))
    }
    cwd <- project
    if (is.null(cwd)) cwd <- .kiro_session_header(session_id, sessions_root)$cwd
    handler <- handler_for(project)
    # OPT-016: display history straight from Kiro's transcript file (bounded,
    # newest page first) and only bind the thread; ACP session/load (a full
    # replay, ~7-12 s for a large session) runs lazily on the first send.
    page <- tryCatch(.kiro_transcript_page(session_id, cursor = cursor, limit = limit,
                                           root = sessions_root),
                     error = function(error) NULL)
    if (!is.null(page)) {
      bind <- attr(handler, "bind_session", exact = TRUE)
      if (is.function(bind)) bind(session_id, thread_id, cwd = cwd)
      send_thread(page$messages, cursor = page$cursor, has_more = page$has_more)
      return(promises::promise_resolve(invisible(page)))
    }
    loader <- attr(handler, "load_session", exact = TRUE)
    promises::then(
      loader(session_id, thread_id, cwd = cwd),
      function(updates) {
        messages <- .kiro_updates_to_thread(updates, session_id)
        remember(thread_id, session_id, messages)
        send_page(send_thread, messages, NULL, limit)
      },
      function(error) {
        text <- paste("Could not load this Kiro session:", conditionMessage(error))
        if (is.function(on_status)) tryCatch(on_status("error", text), error = function(e) NULL)
        send_thread(list(list(
          id = paste0("h-", session_id, "-load-error"), role = "assistant",
          content = list(list(type = "text", text = text)),
          status = list(type = "complete", reason = "stop")
        )), cursor = NULL, has_more = FALSE)
        invisible(NULL)
      }
    )
  }

  each_handler <- function(attr_name, ...) {
    for (handler in state$handlers) {
      fn <- attr(handler, attr_name, exact = TRUE)
      if (is.function(fn)) fn(...)
    }
    invisible(NULL)
  }

  new_backend_adapter(
    id = "kiro",
    label = "Kiro",
    capabilities = list(
      permission_modes = c("ask", "trust_all"),
      models = NULL,
      slash_actions = character(0),
      concurrent_threads = TRUE,
      mcp_injection = TRUE,
      compaction = FALSE,
      history_paging = TRUE,
      image_input = TRUE
    ),
    new_handler = new_handler,
    list_sessions = function(project, limit = NULL, cursor = NULL,
                             archived_ids = character(0)) {
      list_kiro_sessions(project = project, limit = limit, cursor = cursor,
                         archived_ids = archived_ids, root = sessions_root)
    },
    load_session = load_session,
    delete_session = NULL,
    rename_session = NULL,
    commands = function(project) {
      handler <- handler_for(project, create = FALSE)
      fn <- if (is.function(handler)) attr(handler, "commands", exact = TRUE) else NULL
      .kiro_command_items(if (is.function(fn)) fn() else list())
    },
    mcp_config = .kiro_mcp_config,
    # OPT-016: start the project's kiro-cli and ACP `initialize` ahead of the
    # first message (no session is created, so nothing is written to disk).
    warmup = function(project = NULL, ...) {
      handler <- handler_for(project, create = TRUE)
      prewarm <- attr(handler, "prewarm", exact = TRUE)
      if (is.function(prewarm)) prewarm()
      invisible(TRUE)
    },
    set_permission_mode = function(mode) {
      if (!mode %in% c("ask", "trust_all")) {
        stop("Kiro permission mode must be \"ask\" or \"trust_all\".", call. = FALSE)
      }
      state$permission_mode <- mode
      each_handler("set_permission_mode", mode)
      invisible(mode)
    },
    teardown = function() {
      handlers <- state$handlers
      state$handlers <- list()
      state$history <- list()
      for (handler in handlers) {
        fn <- attr(handler, "teardown", exact = TRUE)
        if (is.function(fn)) tryCatch(fn(), error = function(error) NULL)
      }
      invisible(TRUE)
    },
    # Spec 3.1: the addin shell routes each turn to the project's handler
    # (created on first use, shared with load_session/commands).
    handler_for = function(project) handler_for(project, create = TRUE),
    job_record_prefix = .kiro_backend_static()$job_record_prefix
  )
}

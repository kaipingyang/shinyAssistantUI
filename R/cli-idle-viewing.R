# 0.5.8.9048: idle CLI reclaim (Plan 204) keeps the conversation a page is
# looking at, and says which conversation it closed.
#
# A page reports the conversation it shows (`<id>_page_view`, threadId), whether
# it is visible (`<id>_page_state`) and that it is alive (`<id>_page_ping`). A
# thread shown by a page with a recent heartbeat is not closed for being idle,
# unless that page has been hidden for `cli_idle_minutes` or longer. Option
# `shinyAssistantUI.cli_idle_keep_viewed = FALSE` turns this off.

.claude_cli_idle_keep_viewed <- function() {
  !identical(getOption("shinyAssistantUI.cli_idle_keep_viewed", TRUE), FALSE)
}

# Seconds without a page heartbeat after which a page no longer counts (two
# missed beats at the network-watch period, at least 60 s).
.claude_view_heartbeat_window <- function() {
  beat <- suppressWarnings(as.numeric(getOption("shinyAssistantUI.network_heartbeat_secs", 15))[[1L]])
  if (length(beat) != 1L || !is.finite(beat) || beat <= 0) beat <- 15
  max(60, 3 * beat)
}

# Page registry: owner (Shiny session token) -> list(thread_id, visible,
# hidden_since, seen_at). `now` is seconds since the epoch.
.new_claude_view_registry <- function() {
  pages <- new.env(parent = emptyenv())
  note <- function(owner, thread_id = NULL, visibility = NULL, heartbeat = FALSE,
                   ended = FALSE, now = as.numeric(Sys.time())) {
    owner <- as.character(owner %||% "")[[1L]]
    if (is.na(owner) || !nzchar(owner)) return(invisible(FALSE))
    if (isTRUE(ended)) {
      if (exists(owner, envir = pages, inherits = FALSE)) rm(list = owner, envir = pages)
      return(invisible(TRUE))
    }
    entry <- get0(owner, envir = pages, inherits = FALSE) %||%
      list(thread_id = NULL, visible = TRUE, hidden_since = NULL, seen_at = now)
    if (is.character(thread_id) && length(thread_id) == 1L && !is.na(thread_id) && nzchar(thread_id)) {
      entry$thread_id <- thread_id
    }
    if (is.character(visibility) && length(visibility) == 1L && visibility %in% c("visible", "hidden")) {
      if (identical(visibility, "hidden")) {
        if (isTRUE(entry$visible) || is.null(entry$hidden_since)) entry$hidden_since <- now
        entry$visible <- FALSE
      } else {
        entry$visible <- TRUE
        entry$hidden_since <- NULL
      }
    }
    entry$seen_at <- now
    assign(owner, entry, envir = pages)
    invisible(TRUE)
  }
  # TRUE when a live page shows `thread_id` and has not been hidden for
  # `minutes` or longer.
  viewed <- function(thread_id, minutes, now = as.numeric(Sys.time()),
                     window = .claude_view_heartbeat_window()) {
    for (owner in ls(pages, all.names = TRUE)) {
      entry <- get(owner, envir = pages, inherits = FALSE)
      if (!identical(entry$thread_id, thread_id)) next
      if (!is.numeric(entry$seen_at) || now - entry$seen_at > window) next
      if (!isTRUE(entry$visible) && is.numeric(entry$hidden_since) &&
          now - entry$hidden_since >= minutes * 60) next
      return(TRUE)
    }
    FALSE
  }
  list(note = note, viewed = viewed,
       snapshot = function() mget(ls(pages, all.names = TRUE), envir = pages))
}

# Per Shiny session (addin): feed the handler's registry from the page inputs.
.bind_cli_viewing <- function(handler, session, input_id, now = function() as.numeric(Sys.time())) {
  note <- attr(handler, "note_viewing", exact = TRUE)
  if (!is.function(note)) return(invisible(FALSE))
  owner <- paste0("page-", as.character(session$token %||% "")[[1L]])
  base <- as.character(input_id)[[1L]]
  shiny::observeEvent(session$input[[paste0(base, "_page_view")]], {
    msg <- session$input[[paste0(base, "_page_view")]]
    thread <- if (is.list(msg)) msg$threadId else NULL
    tryCatch(note(owner, thread_id = thread, now = now()), error = function(e) NULL)
  }, ignoreNULL = TRUE, ignoreInit = FALSE)
  shiny::observeEvent(session$input[[paste0(base, "_page_state")]], {
    msg <- session$input[[paste0(base, "_page_state")]]
    visibility <- if (is.list(msg)) msg$visibility else NULL
    tryCatch(note(owner, visibility = visibility, now = now()), error = function(e) NULL)
  }, ignoreNULL = TRUE, ignoreInit = FALSE)
  shiny::observeEvent(session$input[[paste0(base, "_page_ping")]], {
    tryCatch(note(owner, heartbeat = TRUE, now = now()), error = function(e) NULL)
  }, ignoreNULL = TRUE, ignoreInit = FALSE)
  session$onSessionEnded(function() {
    tryCatch(note(owner, ended = TRUE), error = function(e) NULL)
  })
  invisible(TRUE)
}

# ── which conversation was closed ─────────────────────────────────────────────
# Title from the session-list memo already in memory (no file read).
.claude_cached_session_title <- function(session_id) {
  if (!is.character(session_id) || length(session_id) != 1L || is.na(session_id) ||
      !nzchar(session_id)) return(NULL)
  dirs <- .session_list_cache$claude_dirs
  target <- paste0(session_id, ".jsonl")
  for (key in ls(dirs, all.names = TRUE)) {
    memo <- get(key, envir = dirs, inherits = FALSE)
    hit <- memo[basename(names(memo)) == target]
    for (entry in hit) {
      info <- entry$info
      title <- info$custom_title %||% info$summary %||% info$first_prompt
      if (is.character(title) && length(title) == 1L && !is.na(title) && nzchar(trimws(title))) {
        return(title)
      }
    }
  }
  NULL
}

.claude_short_title <- function(title, session_id = NULL, max_chars = 40L) {
  title <- if (is.character(title) && length(title) == 1L && !is.na(title)) title else ""
  title <- trimws(gsub("[[:space:]]+", " ", gsub("[[:cntrl:]]", " ", title)))
  if (!nzchar(title)) {
    sid <- as.character(session_id %||% "")[[1L]]
    return(if (is.na(sid) || !nzchar(sid)) "conversation" else substr(sid, 1L, 8L))
  }
  if (nchar(title) > max_chars) title <- paste0(substr(title, 1L, max_chars - 1L), "\u2026")
  title
}

# Short numeric keys for logs (no names or titles): a 32-bit hash of the project
# path or of the session id, the same value in the lifecycle log and diagnostics.
.claude_short_key <- function(value) {
  value <- as.character(value %||% "")[[1L]]
  if (is.na(value) || !nzchar(value)) return(NULL)
  hash <- 2166136261
  for (byte in as.integer(charToRaw(enc2utf8(value)))) {
    hash <- (hash * 16777619 + byte) %% 4294967296
  }
  as.numeric(hash)
}

.claude_idle_close_line <- function(project, title, session_id, idle_minutes,
                                    rss_bytes = NULL, at = Sys.time()) {
  folder <- if (is.character(project) && length(project) == 1L && !is.na(project) && nzchar(project))
    basename(project) else ""
  label <- .claude_short_title(title, session_id)
  label <- if (nzchar(folder)) paste0(folder, " \u00b7 ", label) else label
  parts <- sprintf("%d min idle", as.integer(round(idle_minutes)))
  if (is.numeric(rss_bytes) && length(rss_bytes) == 1L && is.finite(rss_bytes) && rss_bytes > 0) {
    parts <- paste0(parts, sprintf(", %d MB", as.integer(round(rss_bytes / 1024^2))))
  }
  sprintf("[CLAUDE] %s closed the idle Claude Code process for \"%s\" (%s). The next message resumes it.",
          format(at, "%H:%M"), label, parts)
}

# 0.5.9.9002: metrics of the `history_snapshot` diagnostics row. `thread_key`
# is the same 32-bit hash the page computes (`shortKey()` in srcjs/diagnostics.ts).
.history_snapshot_metrics <- function(origin, outcome, thread_id, message_count) {
  list(
    origin = origin,
    outcome = outcome,
    threadKey = .claude_short_key(thread_id) %||% 0,
    messageCount = as.numeric(message_count %||% 0)
  )
}

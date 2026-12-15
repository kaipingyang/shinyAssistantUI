# 0.5.8.9026: cached session-list metadata for the sidebar.
#
# Claude: `ClaudeAgentSDK::list_sessions(directory)` reads the head and tail
# of every transcript of the project (and of each git worktree, found with a
# `git worktree list` subprocess) on every call; Workspace mode does that for
# every project at every sidebar push. `.claude_list_sessions_cached()` runs
# the same steps with the SDK's own helpers, but keeps each transcript's
# parsed metadata keyed by path + size + mtime (only new or changed files are
# read again) and the worktree list keyed by the mtime of the repository's
# `worktrees` folder. It falls back to the SDK function when a helper it needs
# is missing or has another signature.
#
# Kiro: `list_kiro_sessions()` parsed every v1/v2 header before filtering by
# cwd. `.kiro_cached_headers()` keeps parsed headers keyed by path + size +
# mtime and only reads headers that are new or changed.

.session_list_cache <- new.env(parent = emptyenv())
.session_list_cache$claude_dirs <- new.env(parent = emptyenv())
.session_list_cache$worktrees <- new.env(parent = emptyenv())
.session_list_cache$kiro <- list()
.session_list_cache$kiro_display <- new.env(parent = emptyenv())
.session_list_cache$worktree_jobs <- new.env(parent = emptyenv())

# 0.5.8.9042: time budget for one sidebar scan step. A cold list (13 projects,
# 96 transcripts) read every transcript head/tail and ran `git worktree list`
# synchronously: 2.3-4.7 s on the main loop. Inside `.session_list_budgeted()`
# the scan stops reading transcripts once the step's deadline passes and runs
# `git worktree list` as a child process instead of waiting for it; the step
# reports itself incomplete and the caller runs another step later (the memo
# keeps what was read). Outside a budget (public `list_claude_sessions()`) the
# scan is complete and synchronous as before.
.session_list_budget <- new.env(parent = emptyenv())
.session_list_budget$active <- FALSE

.session_list_tick_secs <- function() {
  value <- suppressWarnings(as.numeric(getOption(
    "shinyAssistantUI.session_list_tick_secs", 0.25
  ))[[1L]])
  if (!is.finite(value) || value <= 0) value <- 0.25
  value
}

# Run `fn()` as one budgeted step. Returns list(value, complete, waits): `waits`
# are the git children the scan is waiting for.
.session_list_budgeted <- function(fn, secs = .session_list_tick_secs()) {
  state <- .session_list_budget
  previous <- as.list(state)
  state$active <- TRUE
  state$deadline <- as.numeric(Sys.time()) + secs
  state$incomplete <- FALSE
  state$waits <- list()
  state$reads <- 0L
  on.exit({
    for (name in c("active", "deadline", "incomplete", "waits", "reads")) {
      assign(name, previous[[name]], envir = state)
    }
  }, add = TRUE)
  value <- fn()
  list(value = value, complete = !isTRUE(state$incomplete), waits = state$waits)
}

.session_list_out_of_time <- function() {
  state <- .session_list_budget
  if (!isTRUE(state$active)) return(FALSE)
  # Every step reads at least one transcript or starts one git child, so a
  # scan always progresses.
  if (as.numeric(Sys.time()) < state$deadline || !isTRUE(state$reads > 0L)) {
    state$reads <- state$reads + 1L
    return(FALSE)
  }
  state$incomplete <- TRUE
  TRUE
}

.session_list_wait_for <- function(process) {
  state <- .session_list_budget
  state$incomplete <- TRUE
  state$waits <- c(state$waits, list(process))
  invisible(NULL)
}

# Call `callback()` once: when one of the git children in `waits` exits (its
# stdout closes; `later::later_fd()`), after at most 5 s, or on the next loop
# turn when there is nothing to wait for (a step that ran out of time).
.session_list_schedule <- function(waits, callback) {
  fds <- unlist(lapply(waits, function(process) tryCatch(
    processx::conn_get_fileno(process$get_output_connection()),
    error = function(error) NULL
  )), use.names = FALSE)
  if (length(fds) && "later_fd" %in% getNamespaceExports("later")) {
    later::later_fd(function(ready) callback(), readfds = fds, timeout = 5)
  } else {
    later::later(callback, delay = if (length(waits)) 0.5 else 0)
  }
  invisible(NULL)
}

# `git worktree list --porcelain` in a child (the SDK's `.get_worktree_paths()`
# runs it with system2 and a 5 s timeout). Returns the paths, or NULL while
# the child runs (the scan step is then incomplete).
.claude_worktree_paths_async <- function(canonical, timeout = 5) {
  jobs <- .session_list_cache$worktree_jobs
  job <- get0(canonical, envir = jobs, inherits = FALSE)
  if (is.null(job)) {
    # Starting a child costs 10-30 ms; past the step's deadline the next step
    # starts it instead (each step does at least one unit of work).
    if (.session_list_out_of_time()) return(NULL)
    git <- Sys.which("git")
    if (!nzchar(git) || !requireNamespace("processx", quietly = TRUE)) return(character(0))
    process <- tryCatch(processx::process$new(
      git, c("-C", canonical, "worktree", "list", "--porcelain"),
      stdout = "|", stderr = NULL, cleanup = TRUE
    ), error = function(error) NULL)
    if (is.null(process)) return(character(0))
    job <- list(process = process, started = as.numeric(Sys.time()), out = character())
    assign(canonical, job, envir = jobs)
  }
  process <- job$process
  lines <- tryCatch(process$read_output_lines(), error = function(error) character())
  if (length(lines)) {
    job$out <- c(job$out, lines)
    assign(canonical, job, envir = jobs)
  }
  if (process$is_alive()) {
    if (as.numeric(Sys.time()) - job$started < timeout) {
      .session_list_wait_for(process)
      return(NULL)
    }
    tryCatch(process$kill(), error = function(error) NULL)
    rm(list = canonical, envir = jobs)
    return(character(0))
  }
  rest <- tryCatch(process$read_all_output_lines(), error = function(error) character())
  out <- c(job$out, rest)
  rm(list = canonical, envir = jobs)
  status <- tryCatch(process$get_exit_status(), error = function(error) NA_integer_)
  if (!identical(as.integer(status), 0L) || !length(out)) return(character(0))
  sub("^worktree ", "", out[grepl("^worktree ", out)])
}

.session_file_stamps <- function(paths) {
  if (!length(paths)) return(character())
  info <- suppressWarnings(file.info(paths, extra_cols = FALSE))
  # sprintf() formats each element on its own; format() on the vector padded and
  # rounded all elements to a common width, so a new file changed every stamp.
  sprintf("%.0f %.17g", as.numeric(info$size), as.numeric(info$mtime))
}

# ---- Claude ---------------------------------------------------------------

.claude_session_list_helpers <- c(
  ".canonicalize_path", ".get_worktree_paths", ".find_project_dir", ".validate_uuid",
  ".read_session_lite", ".parse_session_info_from_lite", ".deduplicate_sessions",
  ".sort_and_slice"
)

# The SDK helpers this cache uses, or NULL (use the SDK function) when one is
# missing or its leading arguments differ from the 0.2.5-0.3.x shape.
.claude_session_list_api <- function() {
  if (!requireNamespace("ClaudeAgentSDK", quietly = TRUE)) return(NULL)
  ns <- asNamespace("ClaudeAgentSDK")
  expected <- list(
    .canonicalize_path = "d", .get_worktree_paths = "cwd",
    .find_project_dir = "project_path", .validate_uuid = "s",
    .read_session_lite = "file_path",
    .parse_session_info_from_lite = c("session_id", "lite", "project_path"),
    .deduplicate_sessions = "sessions",
    .sort_and_slice = c("sessions", "limit", "offset")
  )
  api <- list()
  for (name in names(expected)) {
    fn <- get0(name, envir = ns, inherits = FALSE)
    if (!is.function(fn)) return(NULL)
    arg_names <- names(formals(fn)) %||% character()
    want <- expected[[name]]
    if (length(arg_names) < length(want) || !identical(arg_names[seq_along(want)], want)) {
      return(NULL)
    }
    api[[name]] <- fn
  }
  api
}

# Common git dir of a checkout root (handles linked worktrees, whose `.git`
# is a file pointing at `<common>/worktrees/<name>`). NULL when `path` is not
# a checkout root.
.claude_git_common_dir <- function(path) {
  git <- file.path(path, ".git")
  if (dir.exists(git)) return(git)
  if (!file.exists(git)) return(NULL)
  line <- tryCatch(readLines(git, n = 1L, warn = FALSE), error = function(e) character())
  if (!length(line) || !startsWith(line, "gitdir:")) return(NULL)
  gitdir <- trimws(sub("^gitdir:", "", line))
  if (!grepl("^(/|[A-Za-z]:)", gitdir)) gitdir <- file.path(path, gitdir)
  commondir <- file.path(gitdir, "commondir")
  if (!file.exists(commondir)) return(gitdir)
  rel <- tryCatch(readLines(commondir, n = 1L, warn = FALSE), error = function(e) character())
  if (!length(rel)) return(gitdir)
  if (grepl("^(/|[A-Za-z]:)", rel)) rel else file.path(gitdir, rel)
}

# Worktree paths of `canonical`. `git worktree add/remove/prune` change the
# `<common>/worktrees` folder, so its mtime (and the common dir) keys the
# cache; outside a checkout root the answer is kept for `ttl` seconds.
.claude_worktree_paths_cached <- function(api, canonical, ttl = 30) {
  common <- .claude_git_common_dir(canonical)
  stamp <- if (is.null(common)) NULL else paste(
    common, .session_file_stamps(file.path(common, "worktrees")), sep = "\034"
  )
  now <- as.numeric(Sys.time())
  hit <- get0(canonical, envir = .session_list_cache$worktrees, inherits = FALSE)
  if (is.list(hit) && ((!is.null(stamp) && identical(hit$stamp, stamp)) ||
                       (is.null(stamp) && is.null(hit$stamp) && now - hit$at < ttl))) {
    return(hit$paths)
  }
  if (isTRUE(.session_list_budget$active)) {
    paths <- .claude_worktree_paths_async(canonical)
    if (is.null(paths)) return(if (is.list(hit)) hit$paths else character(0))
  } else {
    paths <- tryCatch(api$.get_worktree_paths(canonical), error = function(e) character(0))
  }
  assign(canonical, list(stamp = stamp, at = now, paths = paths),
         envir = .session_list_cache$worktrees)
  paths
}

# `.read_sessions_from_dir()` with per-file memo: same files, same order, same
# info objects; only files whose size or mtime changed are read again.
.claude_sessions_from_dir_cached <- function(api, project_dir, project_path = NULL) {
  files <- tryCatch(list.files(project_dir, pattern = "\\.jsonl$", full.names = TRUE),
                    error = function(e) character(0))
  stamps <- .session_file_stamps(files)
  key <- paste(project_dir, project_path %||% "", sep = "\034")
  old <- get0(key, envir = .session_list_cache$claude_dirs, inherits = FALSE) %||% list()
  memo <- vector("list", length(files))
  names(memo) <- files
  results <- list()
  for (i in seq_along(files)) {
    path <- files[[i]]
    hit <- old[[path]]
    if (is.list(hit) && identical(hit$stamp, stamps[[i]])) {
      info <- hit$info
    } else if (.session_list_out_of_time()) {
      # Budget spent: keep the old entry (read again next step) and skip it.
      if (is.list(hit)) memo[[i]] <- hit
      next
    } else {
      info <- NULL
      session_id <- api$.validate_uuid(tools::file_path_sans_ext(basename(path)))
      if (!is.null(session_id)) {
        lite <- api$.read_session_lite(path)
        if (!is.null(lite)) info <- api$.parse_session_info_from_lite(session_id, lite, project_path)
      }
    }
    memo[[i]] <- list(stamp = stamps[[i]], info = info)
    if (!is.null(info)) results <- c(results, list(info))
  }
  assign(key, memo, envir = .session_list_cache$claude_dirs)
  results
}

# `ClaudeAgentSDK::list_sessions(directory, limit)` for one directory, cached.
.claude_list_sessions_cached <- function(directory, limit = NULL,
                                         api = .claude_session_list_api()) {
  if (is.null(directory) || is.null(api)) {
    return(ClaudeAgentSDK::list_sessions(directory = directory, limit = limit))
  }
  canonical <- api$.canonicalize_path(directory)
  worktrees <- .claude_worktree_paths_cached(api, canonical)
  all_sessions <- list()
  project_dir <- api$.find_project_dir(canonical)
  if (!is.null(project_dir)) {
    all_sessions <- c(all_sessions, .claude_sessions_from_dir_cached(api, project_dir, canonical))
  }
  seen_dirs <- if (is.null(project_dir)) character(0) else basename(project_dir)
  for (wt in worktrees) {
    if (wt == canonical) next
    wd <- api$.find_project_dir(wt)
    if (is.null(wd)) next
    if (basename(wd) %in% seen_dirs) next
    seen_dirs <- c(seen_dirs, basename(wd))
    all_sessions <- c(all_sessions, .claude_sessions_from_dir_cached(api, wd, wt))
  }
  api$.sort_and_slice(api$.deduplicate_sessions(all_sessions), limit, 0L)
}

# ---- Kiro -----------------------------------------------------------------

# Parsed v1 + v2 headers (NULL entries dropped), reading only headers whose
# path is new or whose size/mtime changed since the previous call. The memo
# holds exactly the current header files.
.kiro_cached_headers <- function(root = NULL) {
  dir <- .kiro_sessions_root(root)
  v1 <- tryCatch(list.files(dir, pattern = "\\.json$", full.names = TRUE),
                 error = function(error) character())
  v2 <- .kiro_v2_header_paths(root)
  paths <- c(v1, v2)
  stores <- c(rep("v1", length(v1)), rep("v2", length(v2)))
  stamps <- .session_file_stamps(paths)
  old <- .session_list_cache$kiro
  memo <- vector("list", length(paths))
  names(memo) <- paths
  for (i in seq_along(paths)) {
    hit <- old[[paths[[i]]]]
    if (is.list(hit) && identical(hit$stamp, stamps[[i]])) {
      memo[[i]] <- hit
      next
    }
    header <- tryCatch(
      if (identical(stores[[i]], "v1")) .kiro_read_session_header(paths[[i]])
      else .kiro_read_v2_header(paths[[i]]),
      error = function(e) NULL
    )
    cwd <- NA_character_
    updated <- NA_real_
    if (!is.null(header)) {
      cwd <- .kiro_normalize_dir(header$cwd %||% "")
      updated <- .kiro_epoch_ms(header$updated_at %||% NA_character_)
      if (is.na(updated)) updated <- .kiro_epoch_ms(header$created_at %||% NA_character_)
    }
    memo[[i]] <- list(path = paths[[i]], stamp = stamps[[i]], header = header, cwd = cwd,
                      updated = updated)
  }
  .session_list_cache$kiro <- memo
  Filter(function(entry) !is.null(entry$header), unname(memo))
}

# `.kiro_has_transcript()` for many headers with one vectorized stat.
.kiro_has_transcripts <- function(headers) {
  if (!length(headers)) return(logical())
  paths <- vapply(headers, function(header) {
    path <- header$transcript
    if (is.character(path) && length(path) == 1L && !is.na(path)) path else NA_character_
  }, character(1))
  stores <- vapply(headers, function(header) as.character(header$store %||% "v1")[[1L]],
                   character(1))
  sizes <- rep(NA_real_, length(paths))
  known <- !is.na(paths)
  if (any(known)) sizes[known] <- suppressWarnings(file.info(paths[known], extra_cols = FALSE)$size)
  out <- !is.na(sizes) & sizes > 0
  out[!known] <- TRUE                              # no transcript field: keep
  out[known & is.na(sizes)] <- stores[known & is.na(sizes)] != "v2"
  attr(out, "sizes") <- sizes
  out
}

# `.kiro_session_display()` memoized per header file; recomputed when the
# header or the transcript size changes (a first prompt may appear later).
.kiro_session_display_cached <- function(entry, transcript_size) {
  key <- paste(entry$stamp, sprintf("%.0f", transcript_size))
  hit <- get0(entry$path, envir = .session_list_cache$kiro_display, inherits = FALSE)
  if (is.list(hit) && identical(hit$key, key)) return(hit$display)
  display <- .kiro_session_display(entry$header)
  assign(entry$path, list(key = key, display = display), envir = .session_list_cache$kiro_display)
  display
}

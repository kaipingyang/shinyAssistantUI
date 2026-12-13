# 0.5.8.9020: files a turn changed through commands (Bash), for the end-of-turn card.
#
# Edit/Write/MultiEdit changes come from the tool calls the page already has. A
# file that only a command changed (styler, a build, `sed -i`) is found with git:
# once per turn that used Bash, and only when the project folder is the root of a
# git work tree (`<project>/.git` exists).
#
# Every step runs as a child process (processx), never in the Shiny loop. The loop
# is woken by the child's stdout pipe (`later::later_fd()`), not by a timer, and
# the whole check shares one time budget (3 s by default). Past the budget the
# children are killed and the page offers "Check now".
#
# 1. `git status --porcelain=v1 -z` (GIT_OPTIONAL_LOCKS=0, so a read never takes
#    the index lock). Deleted files, untracked folders and paths that are absolute
#    or contain `..` are dropped; at most `max_files` candidates are kept.
# 2. `stat` (lstat: symbolic links are not followed) gives each candidate's mtime
#    and type; files older than the turn start (1 s tolerance for second-resolution
#    mtimes) and paths the page already lists from Edit/Write are dropped.
# 3. In parallel: `git diff --numstat -z HEAD -- <tracked>` for +/- counts against
#    the last commit, and `wc -l -- <untracked regular files>` for new files.

.TURN_FILES_TIMEOUT_SECS <- 3
.TURN_FILES_MAX_FILES <- 200L

.turn_files_config <- function(checker) if (is.function(checker)) 1L else NULL

# A project-relative path git reported that is safe to use: no absolute path, no
# `.`/`..` component, no control characters.
.turn_files_safe_rel <- function(path) {
  is.character(path) && length(path) == 1L && !is.na(path) && nzchar(path) &&
    !startsWith(path, "/") && !grepl("[\001-\037]", path) &&
    !grepl("(^|/)\\.\\.?(/|$)", path) && !endsWith(path, "/")
}

.turn_files_split_nul <- function(raw) {
  if (!length(raw)) return(character())
  ends <- which(raw == as.raw(0L))
  if (!length(ends)) return(character())
  starts <- c(1L, utils::head(ends, -1L) + 1L)
  out <- vapply(seq_along(ends), function(i) {
    if (ends[[i]] <= starts[[i]]) return("")
    text <- rawToChar(raw[starts[[i]]:(ends[[i]] - 1L)])
    Encoding(text) <- "UTF-8"
    text
  }, character(1))
  out
}

# `git status --porcelain=v1 -z` -> data.frame(path, untracked). Renames and
# copies keep the new path (the old one follows as its own field).
.turn_files_parse_status <- function(raw) {
  fields <- .turn_files_split_nul(raw)
  paths <- character(); untracked <- logical()
  i <- 1L
  while (i <= length(fields)) {
    field <- fields[[i]]
    i <- i + 1L
    if (nchar(field) < 4L) next
    xy <- substr(field, 1L, 2L)
    path <- substring(field, 4L)
    if (grepl("[RC]", xy)) i <- i + 1L
    if (grepl("D", xy) || identical(xy, "!!")) next
    if (!.turn_files_safe_rel(path)) next
    paths <- c(paths, path)
    untracked <- c(untracked, identical(xy, "??"))
  }
  keep <- !duplicated(paths)
  data.frame(path = paths[keep], untracked = untracked[keep], stringsAsFactors = FALSE)
}

# `stat --printf '%Y\t%F\t%n\0'` -> data.frame(path, mtime, regular).
.turn_files_parse_stat <- function(raw) {
  fields <- .turn_files_split_nul(raw)
  parts <- regmatches(fields, regexec("^([0-9]+)\t([^\t]*)\t(.*)$", fields))
  parts <- parts[lengths(parts) == 4L]
  data.frame(
    path = vapply(parts, `[[`, "", 4L),
    mtime = as.numeric(vapply(parts, `[[`, "", 2L)),
    regular = vapply(parts, function(p) startsWith(p[[3L]], "regular"), logical(1)),
    stringsAsFactors = FALSE
  )
}

# `git diff --numstat -z --no-renames` -> list keyed by path of c(added, removed);
# binary files give NA counts.
.turn_files_parse_numstat <- function(raw) {
  fields <- .turn_files_split_nul(raw)
  out <- list()
  for (field in fields) {
    m <- regmatches(field, regexec("^(-|[0-9]+)\t(-|[0-9]+)\t(.*)$", field))[[1L]]
    if (length(m) != 4L) next
    out[[m[[4L]]]] <- suppressWarnings(c(as.numeric(m[[2L]]), as.numeric(m[[3L]])))
  }
  out
}

# `wc -l -- f1 f2 ...` -> list keyed by path of the line count (the "total" row is
# only printed for several files and never matches a requested path).
.turn_files_parse_wc <- function(text, paths) {
  lines <- strsplit(text, "\n", fixed = TRUE)[[1L]]
  m <- regmatches(lines, regexec("^\\s*([0-9]+) (.*)$", lines))
  out <- list()
  for (x in m) if (length(x) == 3L && x[[3L]] %in% paths) out[[x[[3L]]]] <- as.numeric(x[[2L]])
  out
}

# Paths the page already lists (Edit/Write file paths, absolute or relative) as
# project-relative paths; anything outside the project is ignored.
.turn_files_relative <- function(paths, root) {
  paths <- unlist(paths, use.names = FALSE)
  paths <- paths[is.character(paths) & !is.na(paths) & nzchar(paths)]
  if (!length(paths)) return(character())
  prefix <- paste0(sub("/+$", "", root), "/")
  out <- vapply(paths, function(path) {
    path <- gsub("\\\\", "/", path)
    if (startsWith(path, "~")) path <- path.expand(path)
    if (startsWith(path, "/")) {
      if (startsWith(path, prefix)) return(substring(path, nchar(prefix) + 1L))
      real <- tryCatch(normalizePath(path, winslash = "/", mustWork = FALSE), error = function(e) path)
      if (startsWith(real, prefix)) return(substring(real, nchar(prefix) + 1L))
      return(NA_character_)
    }
    sub("^\\./", "", path)
  }, character(1), USE.NAMES = FALSE)
  unique(out[!is.na(out)])
}

# Start one child; `done(list(ok, timeout, status, out))` is called once, from the
# later loop, when its stdout closes or the deadline passes (then it is killed).
# Returns a function that kills the child (no callback afterwards).
.turn_files_exec <- function(command, args, wd, deadline, done,
                             env = c("current", GIT_OPTIONAL_LOCKS = "0", LC_ALL = "C")) {
  finished <- FALSE
  finish <- function(value) {
    if (finished) return(invisible(NULL))
    finished <<- TRUE
    done(value)
  }
  proc <- tryCatch(
    processx::process$new(command, args, wd = wd, stdin = NULL, stdout = "|", stderr = NULL,
                          env = env, cleanup = TRUE, cleanup_tree = TRUE),
    error = function(e) e
  )
  if (inherits(proc, "error")) {
    later::later(function() finish(list(ok = FALSE, timeout = FALSE, error = conditionMessage(proc))), 0)
    return(function() finished <<- TRUE)
  }
  chunks <- list()
  conn <- proc$get_output_connection()
  fd <- processx::conn_get_fileno(conn)
  step <- function(ready = NULL) {
    if (finished) return(invisible(NULL))
    repeat {
      chunk <- tryCatch(proc$read_output_bytes(), error = function(e) raw())
      if (!length(chunk)) break
      chunks[[length(chunks) + 1L]] <<- chunk
    }
    if (!proc$is_incomplete_output()) {
      tryCatch(proc$wait(500L), error = function(e) NULL)
      status <- tryCatch(proc$get_exit_status(), error = function(e) NA_integer_)
      return(finish(list(ok = TRUE, timeout = FALSE, status = status %||% NA_integer_,
                         out = if (length(chunks)) do.call(c, chunks) else raw())))
    }
    left <- as.numeric(difftime(deadline, Sys.time(), units = "secs"))
    if (left <= 0) {
      tryCatch(proc$kill_tree(), error = function(e) NULL)
      return(finish(list(ok = FALSE, timeout = TRUE)))
    }
    later::later_fd(step, readfds = fd, timeout = left)
    invisible(NULL)
  }
  later::later_fd(step, readfds = fd,
                  timeout = max(0, as.numeric(difftime(deadline, Sys.time(), units = "secs"))))
  function() {
    finished <<- TRUE
    tryCatch(proc$kill_tree(), error = function(e) NULL)
    invisible(NULL)
  }
}

# The git work tree root for `project`, or NULL (not a folder, or not the root of
# a git work tree).
.turn_files_git_root <- function(project) {
  if (!is.character(project) || length(project) != 1L || is.na(project) || !nzchar(project)) return(NULL)
  root <- tryCatch(normalizePath(project, winslash = "/", mustWork = TRUE), error = function(e) NULL)
  if (is.null(root) || !dir.exists(root) || !file.exists(file.path(root, ".git"))) return(NULL)
  root
}

# Check which files commands changed in `project` since `since` (POSIX seconds).
# `on_done(result)` is called exactly once from the later loop:
#   list(ok = TRUE, status = "ok", files = list(list(path, added, removed,
#        created, binary)), elapsedMs, truncated)
#   list(ok = FALSE, status = "timeout" | "not_git" | "error", elapsedMs, detail)
# Returns a function that cancels the check (on_done is not called then).
.turn_files_check <- function(project, since, exclude = character(), on_done,
                              timeout = getOption("shinyAssistantUI.turn_files_timeout",
                                                  .TURN_FILES_TIMEOUT_SECS),
                              git = getOption("shinyAssistantUI.git_command", "git"),
                              max_files = .TURN_FILES_MAX_FILES) {
  started <- Sys.time()
  deadline <- started + timeout
  elapsed <- function() round(as.numeric(difftime(Sys.time(), started, units = "secs")) * 1000)
  cancelled <- FALSE
  kills <- list()
  reply <- function(value) {
    if (cancelled) return(invisible(NULL))
    cancelled <<- TRUE
    tryCatch(on_done(c(value, list(elapsedMs = elapsed()))), error = function(e) NULL)
    invisible(NULL)
  }
  fail <- function(result) {
    if (isTRUE(result$timeout)) return(reply(list(ok = FALSE, status = "timeout")))
    reply(list(ok = FALSE, status = "error", detail = result$error %||% "git failed"))
  }
  cancel <- function() {
    cancelled <<- TRUE
    for (kill in kills) tryCatch(kill(), error = function(e) NULL)
    invisible(NULL)
  }
  root <- .turn_files_git_root(project)
  if (is.null(root)) {
    later::later(function() reply(list(ok = FALSE, status = "not_git")), 0)
    return(cancel)
  }
  if (!requireNamespace("processx", quietly = TRUE) ||
      !"later_fd" %in% getNamespaceExports("later")) {
    later::later(function() reply(list(ok = FALSE, status = "error", detail = "processx or later_fd unavailable")), 0)
    return(cancel)
  }
  since <- suppressWarnings(as.numeric(since))
  if (length(since) != 1L || !is.finite(since)) since <- as.numeric(started)
  exclude <- .turn_files_relative(exclude, root)
  git_args <- function(...) c("-c", "safe.directory=*", "-c", "core.quotePath=false", ...)

  on_status <- function(result) {
    if (cancelled) return(invisible(NULL))
    if (!isTRUE(result$ok) || !identical(as.integer(result$status), 0L)) return(fail(result))
    status <- .turn_files_parse_status(result$out)
    status <- status[!status$path %in% exclude, , drop = FALSE]
    truncated <- nrow(status) > max_files
    if (truncated) status <- status[seq_len(max_files), , drop = FALSE]
    if (!nrow(status)) return(reply(list(ok = TRUE, status = "ok", files = list(), truncated = FALSE)))
    kills[[length(kills) + 1L]] <<- .turn_files_exec(
      "stat", c("--printf", "%Y\t%F\t%n\\0", "--", status$path), root, deadline,
      function(stat_result) on_stat(stat_result, status, truncated))
  }

  on_stat <- function(result, status, truncated) {
    if (cancelled) return(invisible(NULL))
    # stat exits 1 when a file vanished in between; what it printed still counts.
    if (!isTRUE(result$ok)) return(fail(result))
    stats <- .turn_files_parse_stat(result$out)
    stats <- stats[stats$mtime >= floor(since) - 1, , drop = FALSE]
    recent <- merge(status, stats, by = "path", sort = FALSE)
    if (!nrow(recent)) return(reply(list(ok = TRUE, status = "ok", files = list(), truncated = truncated)))
    tracked <- recent$path[!recent$untracked]
    fresh <- recent$path[recent$untracked & recent$regular]
    counts <- list(numstat = NULL, wc = NULL)
    pending <- 0L
    finish_one <- function(key, value) {
      if (cancelled) return(invisible(NULL))
      if (!isTRUE(value$ok)) return(fail(value))
      counts[[key]] <<- value
      pending <<- pending - 1L
      if (pending == 0L) reply(build(recent, counts, truncated))
    }
    if (length(tracked)) pending <- pending + 1L
    if (length(fresh)) pending <- pending + 1L
    if (pending == 0L) return(reply(build(recent, counts, truncated)))
    if (length(tracked)) {
      kills[[length(kills) + 1L]] <<- .turn_files_exec(
        git, git_args("diff", "--numstat", "-z", "--no-renames", "HEAD", "--", tracked), root, deadline,
        function(value) finish_one("numstat", value))
    }
    if (length(fresh)) {
      kills[[length(kills) + 1L]] <<- .turn_files_exec(
        "wc", c("-l", "--", fresh), root, deadline,
        function(value) finish_one("wc", value))
    }
  }

  build <- function(recent, counts, truncated) {
    numstat <- if (is.null(counts$numstat)) list() else .turn_files_parse_numstat(counts$numstat$out)
    wc <- if (is.null(counts$wc)) list() else {
      text <- rawToChar(counts$wc$out)
      Encoding(text) <- "UTF-8"
      .turn_files_parse_wc(text, recent$path)
    }
    files <- lapply(seq_len(nrow(recent)), function(i) {
      path <- recent$path[[i]]
      if (isTRUE(recent$untracked[[i]])) {
        n <- wc[[path]]
        return(list(path = path, added = if (is.null(n)) NULL else n, removed = 0,
                    created = TRUE, binary = is.null(n)))
      }
      n <- numstat[[path]]
      # Touched (mtime) but identical to HEAD: not a change.
      if (is.null(n)) return(NULL)
      if (anyNA(n)) return(list(path = path, added = NULL, removed = NULL, created = FALSE, binary = TRUE))
      if (n[[1L]] == 0 && n[[2L]] == 0) return(NULL)
      list(path = path, added = n[[1L]], removed = n[[2L]], created = FALSE, binary = FALSE)
    })
    list(ok = TRUE, status = "ok", files = Filter(Negate(is.null), files), truncated = truncated)
  }

  kills[[length(kills) + 1L]] <- .turn_files_exec(
    git, git_args("status", "--porcelain=v1", "-z"), root, deadline, on_status)
  cancel
}

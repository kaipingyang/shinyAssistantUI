# 0.5.8.9020: files a turn changed through commands (Bash), for the end-of-turn card.
#
# Edit/Write/MultiEdit changes come from the tool calls the page already has. A
# file that only a command changed (styler, a build, `sed -i`) is found with git:
# once per turn that used Bash, and only when the project folder is the root of a
# git work tree (`<project>/.git` exists).
#
# Every step runs as a child process (processx), never in the Shiny loop. The loop
# is woken by the child's stdout pipe (`later::later_fd()`), not by a timer. Past a
# step's deadline its child is killed.
#
# 1. `git status --porcelain=v1 -z` (`--no-optional-locks`, so a read never takes
#    the index lock; `core.untrackedCache=true` uses the cache when the index has
#    one). Deleted files and paths that are absolute or contain `..` are dropped; at
#    most `max_files` candidates are kept. Untracked folders (`?? dir/`) are kept
#    aside for step 4. 0.5.8.9041: git gets `shinyAssistantUI.turn_files_git_timeout`
#    (10 s) and, when that passes, one more try 2 s later (a single `later` call); a
#    cold cache on a busy shared file system took 1-3 s.
# 2. `stat` (lstat: symbolic links are not followed) gives each candidate's mtime
#    and type; files older than the turn start (1 s tolerance for second-resolution
#    mtimes) and paths the page already lists from Edit/Write are dropped.
# 3. In parallel: `git diff --numstat -z HEAD -- <tracked>` for +/- counts against
#    the last commit, `wc -l -- <untracked text files>` for new files, and the probe
#    (below) for which untracked files are binary.
# 4. 0.5.8.9041: the page also sends the paths the turn named (tool arguments, file
#    names in Bash commands, inline references in the reply). From the start, in
#    parallel with git, a Perl (or `Rscript`) child, the probe, stats those (at most 200, for
#    at most 50 ms) and reads at most 8 KB of each recent one to tell binary files
#    (a NUL byte) from text; `git ls-files` says which are tracked. A named file
#    that changed during the turn and that git does not list (ignored, or inside an
#    untracked folder) is added from its mtime. When git times out, the named files
#    are still reported, with the timeout status. No folder is ever scanned.

.TURN_FILES_TIMEOUT_SECS <- 10
.TURN_FILES_RETRY_SECS <- 2
.TURN_FILES_MAX_FILES <- 200L
.TURN_FILES_MAX_CANDIDATES <- 200L
.TURN_FILES_STAT_BUDGET_MS <- 50
.TURN_FILES_SNIFF_BYTES <- 8192L
.TURN_FILES_COUNT_BYTES <- 1024L * 1024L

# Seconds each git step may take (the page waits for up to two tries).
.turn_files_git_timeout <- function() {
  value <- getOption("shinyAssistantUI.turn_files_git_timeout",
                     getOption("shinyAssistantUI.turn_files_timeout", .TURN_FILES_TIMEOUT_SECS))
  value <- suppressWarnings(as.numeric(value))
  if (length(value) != 1L || !is.finite(value) || value <= 0) .TURN_FILES_TIMEOUT_SECS else value
}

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
# copies keep the new path (the old one follows as its own field). Untracked
# folders (`?? dir/`, git does not list their files) are in attribute "dirs".
.turn_files_parse_status <- function(raw) {
  fields <- .turn_files_split_nul(raw)
  paths <- character(); untracked <- logical(); dirs <- character()
  i <- 1L
  while (i <= length(fields)) {
    field <- fields[[i]]
    i <- i + 1L
    if (nchar(field) < 4L) next
    xy <- substr(field, 1L, 2L)
    path <- substring(field, 4L)
    if (grepl("[RC]", xy)) i <- i + 1L
    if (grepl("D", xy) || identical(xy, "!!")) next
    if (identical(xy, "??") && endsWith(path, "/") && .turn_files_safe_rel(sub("/+$", "", path))) {
      dirs <- c(dirs, path)
      next
    }
    if (!.turn_files_safe_rel(path)) next
    paths <- c(paths, path)
    untracked <- c(untracked, identical(xy, "??"))
  }
  keep <- !duplicated(paths)
  out <- data.frame(path = paths[keep], untracked = untracked[keep], stringsAsFactors = FALSE)
  attr(out, "dirs") <- unique(dirs)
  out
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
# `normalize = FALSE` (0.5.8.9041, the turn's named paths) never touches the file
# system: an absolute path counts only when it starts with `root` or `also` (the
# project as the page wrote it, which may differ from the resolved root).
.turn_files_relative <- function(paths, root, normalize = TRUE, also = NULL) {
  paths <- unlist(paths, use.names = FALSE)
  paths <- paths[is.character(paths) & !is.na(paths) & nzchar(paths)]
  if (!length(paths)) return(character())
  prefix <- paste0(sub("/+$", "", root), "/")
  prefixes <- unique(c(prefix, if (is.character(also) && length(also) == 1L && !is.na(also) &&
                                   startsWith(also, "/")) paste0(sub("/+$", "", also), "/")))
  out <- vapply(paths, function(path) {
    path <- gsub("\\\\", "/", path)
    if (startsWith(path, "~")) path <- path.expand(path)
    if (startsWith(path, "/")) {
      for (p in prefixes) if (startsWith(path, p)) return(substring(path, nchar(p) + 1L))
      if (!normalize) return(NA_character_)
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

# The paths a turn named, as project-relative paths that are safe to stat: at most
# `max` (attribute "truncated" when more were given). No file system access.
.turn_files_candidates <- function(candidates, root, also = NULL, exclude = character(),
                                   max = .TURN_FILES_MAX_CANDIDATES) {
  rel <- .turn_files_relative(candidates, root, normalize = FALSE, also = also)
  rel <- rel[vapply(rel, .turn_files_safe_rel, logical(1))]
  rel <- setdiff(rel, exclude)
  truncated <- length(rel) > max
  if (truncated) rel <- rel[seq_len(max)]
  structure(rel, truncated = truncated)
}

# The probe: runs in a child `Rscript --vanilla` (deparsed, so base R only).
# `args`: since (POSIX seconds), stat budget (ms), then paths. Prints one line per
# path it reached: "<mtime>\t<type>\t<binary>\t<lines>\t<path>" with type f
# (file), d, l (symbolic link, never followed) or - (missing); the Perl version
# also reports o (FIFO, socket, device).
# Only regular files changed since `since` - 1 are read: binary is 1 when their
# first `sniff_bytes` hold a NUL byte, lines is the newline count of a text file
# up to `count_bytes` ("-" when bigger, or when `count_total` is used up). A last
# line "!" means the stat budget ran out before every path was reached.
.turn_files_probe_main <- function(args, sniff_bytes = 8192L, count_bytes = 1048576L,
                                   count_total = 16777216) {
  since <- as.numeric(args[[1L]])
  budget <- as.numeric(args[[2L]]) / 1000
  paths <- args[-(1:2)]
  started <- proc.time()[[3L]]
  rows <- list()
  stopped <- FALSE
  for (path in paths) {
    if (proc.time()[[3L]] - started > budget) {
      stopped <- TRUE
      break
    }
    link <- tryCatch(Sys.readlink(path), error = function(e) "")
    info <- tryCatch(file.info(path, extra_cols = FALSE), error = function(e) NULL)
    if (is.null(info) || is.na(info$isdir)) {
      type <- "-"
    } else if (!is.na(link) && nzchar(link)) {
      type <- "l"
    } else if (isTRUE(info$isdir)) {
      type <- "d"
    } else {
      # file.info() has no file type beyond folders; a FIFO or socket reports size
      # 0 and is never opened below.
      type <- "f"
    }
    mtime <- if (type == "-") NA_real_ else as.numeric(info$mtime)
    rows[[length(rows) + 1L]] <- list(path = path, type = type, mtime = mtime,
                                      size = if (type == "f") info$size else NA_real_)
  }
  left <- count_total
  out <- character()
  for (row in rows) {
    binary <- "-"
    lines <- "-"
    if (row$type == "f" && is.finite(row$mtime) && row$mtime >= floor(since) - 1 &&
        is.finite(row$size) && row$size == 0) {
      binary <- "0"
      lines <- "0"
    } else if (row$type == "f" && is.finite(row$mtime) && row$mtime >= floor(since) - 1) {
      con <- tryCatch(file(row$path, "rb"), error = function(e) NULL)
      if (!is.null(con)) {
        head <- tryCatch(readBin(con, "raw", sniff_bytes), error = function(e) NULL)
        if (!is.null(head)) {
          binary <- if (any(head == as.raw(0L))) "1" else "0"
          if (binary == "0" && is.finite(row$size) && row$size <= count_bytes && row$size <= left) {
            rest <- if (row$size > length(head)) {
              tryCatch(readBin(con, "raw", row$size - length(head)), error = function(e) NULL)
            } else raw()
            if (!is.null(rest)) {
              left <- left - row$size
              lines <- as.character(sum(head == as.raw(10L)) + sum(rest == as.raw(10L)))
            }
          }
        }
        close(con)
      }
    }
    mtime <- if (is.finite(row$mtime)) format(floor(row$mtime), scientific = FALSE) else "-"
    out <- c(out, paste(mtime, row$type, binary, lines, row$path, sep = "\t"))
  }
  if (stopped) out <- c(out, "!")
  writeLines(out)
  invisible(NULL)
}

# Probe output -> data.frame(path, mtime, type, binary, lines); attribute
# "truncated" when the stat budget ran out.
.turn_files_parse_probe <- function(text) {
  lines <- strsplit(text, "\n", fixed = TRUE)[[1L]]
  stopped <- any(lines == "!")
  parts <- regmatches(lines, regexec("^(-|[0-9]+)\t([-fdlo])\t(-|[01])\t(-|[0-9]+)\t(.+)$", lines))
  parts <- parts[lengths(parts) == 6L]
  num <- function(x) suppressWarnings(as.numeric(ifelse(x == "-", NA, x)))
  out <- data.frame(
    path = vapply(parts, `[[`, "", 6L),
    mtime = num(vapply(parts, `[[`, "", 2L)),
    type = vapply(parts, `[[`, "", 3L),
    binary = vapply(parts, function(p) if (p[[4L]] == "-") NA else p[[4L]] == "1", logical(1)),
    lines = num(vapply(parts, `[[`, "", 5L)),
    stringsAsFactors = FALSE
  )
  attr(out, "truncated") <- stopped
  out
}

# The same probe in Perl (perl-base, an essential package on Debian/Ubuntu): it starts
# in a few ms where `Rscript` takes 0.2-0.5 s on a busy session, and the card waits
# for it. Type o = neither file, folder nor link (FIFO, socket, device; never opened).
# Without Time::HiRes the budget is measured in whole seconds.
.TURN_FILES_PERL_PROBE <- paste(
  "use strict; use warnings;",
  "my ($since, $budget, @paths) = @ARGV; $budget /= 1000;",
  "my $now = eval { require Time::HiRes; \\&Time::HiRes::time } || sub { time };",
  "my $t0 = $now->(); my @rows; my $stopped = 0;",
  "for my $p (@paths) {",
  "  if ($now->() - $t0 > $budget) { $stopped = 1; last; }",
  "  my @s = lstat($p); my $type;",
  "  if (!@s) { $type = '-' } elsif (-l _) { $type = 'l' } elsif (-d _) { $type = 'd' }",
  "  elsif (-f _) { $type = 'f' } else { $type = 'o' }",
  "  push @rows, [$p, $type, @s ? $s[9] : undef, @s ? $s[7] : undef];",
  "}",
  "my $left = 16777216;",
  "for my $r (@rows) {",
  "  my ($p, $type, $mt, $size) = @$r; my ($bin, $lines) = ('-', '-');",
  "  if ($type eq 'f' && $mt >= int($since) - 1) {",
  "    if (open(my $fh, '<:raw', $p)) {",
  "      my $head = ''; read($fh, $head, 8192);",
  "      $bin = index($head, \"\\0\") >= 0 ? '1' : '0';",
  "      if ($bin eq '0' && $size <= 1048576 && $size <= $left) {",
  "        my $rest = ''; read($fh, $rest, $size) if $size > length($head);",
  "        $left -= $size; $lines = ($head =~ tr/\\n//) + ($rest =~ tr/\\n//);",
  "      }",
  "      close($fh);",
  "    }",
  "  }",
  "  print join(\"\\t\", defined $mt ? $mt : '-', $type, $bin, $lines, $p), \"\\n\";",
  "}",
  "print \"!\\n\" if $stopped;",
  sep = "\n")

.turn_files_rscript <- function() {
  exe <- file.path(R.home("bin"), if (.Platform$OS.type == "windows") "Rscript.exe" else "Rscript")
  if (file.exists(exe)) exe else "Rscript"
}

# Which interpreter runs the probe: option `shinyAssistantUI.turn_files_probe`
# ("perl" or "r"); by default perl when it is on the PATH (looked up once).
.turn_files_probe_env <- new.env(parent = emptyenv())
.turn_files_probe_kind <- function() {
  kind <- getOption("shinyAssistantUI.turn_files_probe")
  if (identical(kind, "r") || identical(kind, "perl")) return(kind)
  if (is.null(.turn_files_probe_env$perl)) .turn_files_probe_env$perl <- unname(Sys.which("perl"))
  if (nzchar(.turn_files_probe_env$perl)) "perl" else "r"
}

# The probe as a child command: list(command, args). The R version sends the
# function's own source, so the child needs nothing but base R.
.turn_files_probe_command <- function(since, budget_ms, paths, kind = .turn_files_probe_kind()) {
  values <- c(format(since, scientific = FALSE, digits = 15), format(budget_ms, scientific = FALSE), paths)
  if (identical(kind, "perl")) {
    return(list(command = .turn_files_probe_env$perl %||% "perl",
                args = c("-e", .TURN_FILES_PERL_PROBE, "--", values)))
  }
  code <- paste(c("probe <- ", deparse(.turn_files_probe_main, control = "useSource"),
                  "probe(commandArgs(TRUE))"), collapse = "\n")
  list(command = .turn_files_rscript(), args = c("--vanilla", "-e", code, values))
}

# Check which files commands changed in `project` since `since` (POSIX seconds).
# `on_done(result)` is called exactly once from the later loop:
#   list(ok = TRUE, status = "ok", files = list(list(path, added, removed,
#        created, binary, [via = "mtime"])), elapsedMs, truncated)
#   list(ok = FALSE, status = "timeout" | "not_git" | "error", elapsedMs, detail,
#        files) - on a timeout `files` still holds the named files found by mtime.
# `candidates` are the paths the turn named (see the top of this file).
# `on_partial(result)`, when given, is called while git gets its second try:
#   list(ok = FALSE, partial = TRUE, status = "retrying", files, elapsedMs).
# Returns a function that cancels the check (no callback after that).
.turn_files_check <- function(project, since, exclude = character(), on_done,
                              candidates = character(), on_partial = NULL,
                              timeout = .turn_files_git_timeout(),
                              retry_delay = getOption("shinyAssistantUI.turn_files_retry_secs",
                                                      .TURN_FILES_RETRY_SECS),
                              git = getOption("shinyAssistantUI.git_command", "git"),
                              max_files = .TURN_FILES_MAX_FILES,
                              max_candidates = .TURN_FILES_MAX_CANDIDATES,
                              stat_budget_ms = .TURN_FILES_STAT_BUDGET_MS,
                              probe = .turn_files_probe_kind()) {
  started <- Sys.time()
  elapsed <- function() round(as.numeric(difftime(Sys.time(), started, units = "secs")) * 1000)
  cancelled <- FALSE
  kills <- list()
  add_kill <- function(kill) kills[[length(kills) + 1L]] <<- kill
  reply <- function(value) {
    if (cancelled) return(invisible(NULL))
    cancelled <<- TRUE
    tryCatch(on_done(c(value, list(elapsedMs = elapsed()))), error = function(e) NULL)
    invisible(NULL)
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
  named <- .turn_files_candidates(candidates, root, also = project, exclude = exclude, max = max_candidates)
  git_args <- function(...) c("--no-optional-locks", "-c", "safe.directory=*", "-c", "core.quotePath=false",
                              "-c", "core.untrackedCache=true", ...)
  git_env <- c("current", GIT_OPTIONAL_LOCKS = "0", GIT_LITERAL_PATHSPECS = "1", LC_ALL = "C")
  step_deadline <- function() Sys.time() + timeout
  recent <- function(mtime) is.finite(mtime) & mtime >= floor(since) - 1

  # Results of the three independent branches; `settle()` replies once git has an
  # outcome and the named-path branches have finished (they share git's deadline).
  state <- new.env(parent = emptyenv())
  state$git <- NULL           # list(ok, files, dirs, status, truncated, detail)
  state$probe <- if (length(named)) NULL else list(ok = TRUE, rows = .turn_files_parse_probe(""))
  state$tracked <- if (length(named)) NULL else list(ok = TRUE, paths = character())
  state$partial_sent <- FALSE

  named_files <- function(git_result) {
    probe <- state$probe
    if (!isTRUE(probe$ok) || !nrow(probe$rows)) return(list())
    rows <- probe$rows[probe$rows$type == "f" & recent(probe$rows$mtime), , drop = FALSE]
    listed <- vapply(git_result$files %||% list(), `[[`, "", "path")
    listed <- c(listed, git_result$seen %||% character())
    tracked <- if (isTRUE(state$tracked$ok)) state$tracked$paths else character()
    git_ok <- isTRUE(git_result$ok)
    dirs <- git_result$dirs %||% character()
    out <- list()
    for (i in seq_len(nrow(rows))) {
      path <- rows$path[[i]]
      # git is the authority on what it lists, and a tracked file git does not list
      # is unchanged (only touched).
      if (path %in% listed || path %in% exclude) next
      if (git_ok && path %in% tracked) next
      # Inside an untracked folder: a new file. Otherwise (ignored, or git did not
      # answer) it may have existed before, so no line counts.
      created <- any(startsWith(path, dirs))
      binary <- isTRUE(rows$binary[[i]])
      lines <- rows$lines[[i]]
      out[[length(out) + 1L]] <- list(
        path = path,
        added = if (!binary && created && is.finite(lines)) lines else NULL,
        removed = if (created) 0 else NULL,
        created = created, binary = binary, via = "mtime")
    }
    out
  }

  settle <- function() {
    if (cancelled || is.null(state$git) || is.null(state$probe) || is.null(state$tracked)) return(invisible(NULL))
    git_result <- state$git
    extra <- named_files(git_result)
    truncated <- isTRUE(git_result$truncated) || isTRUE(attr(named, "truncated")) ||
      isTRUE(attr(state$probe$rows, "truncated"))
    files <- c(git_result$files %||% list(), extra)
    if (isTRUE(git_result$ok)) {
      return(reply(list(ok = TRUE, status = "ok", files = files, truncated = truncated)))
    }
    reply(list(ok = FALSE, status = git_result$status, detail = git_result$detail,
               files = extra, truncated = truncated))
  }

  # A first git timeout: show what the named paths found, then try git once more.
  send_partial <- function() {
    if (cancelled || state$partial_sent || !is.function(on_partial)) return(invisible(NULL))
    if (is.null(state$probe) || is.null(state$tracked)) return(invisible(NULL))
    state$partial_sent <- TRUE
    files <- named_files(list(ok = FALSE))
    tryCatch(on_partial(list(ok = FALSE, partial = TRUE, status = "retrying", files = files,
                             elapsedMs = elapsed())), error = function(e) NULL)
    invisible(NULL)
  }

  git_done <- function(value) {
    if (cancelled) return(invisible(NULL))
    state$git <- value
    settle()
  }
  git_fail <- function(result) {
    if (isTRUE(result$timeout)) return(git_done(list(ok = FALSE, status = "timeout")))
    git_done(list(ok = FALSE, status = "error", detail = result$error %||% "git failed"))
  }

  run_status <- function(attempt) {
    if (cancelled) return(invisible(NULL))
    add_kill(.turn_files_exec(
      git, git_args("status", "--porcelain=v1", "-z"), root, step_deadline(),
      function(result) on_status(result, attempt), env = git_env))
  }

  on_status <- function(result, attempt) {
    if (cancelled) return(invisible(NULL))
    if (isTRUE(result$timeout) && attempt == 1L) {
      state$retry_pending <- TRUE
      send_partial()
      later::later(function() run_status(2L), max(0, as.numeric(retry_delay)))
      return(invisible(NULL))
    }
    if (!isTRUE(result$ok) || !identical(as.integer(result$status), 0L)) return(git_fail(result))
    status <- .turn_files_parse_status(result$out)
    dirs <- attr(status, "dirs")
    status <- status[!status$path %in% exclude, , drop = FALSE]
    truncated <- nrow(status) > max_files
    if (truncated) status <- status[seq_len(max_files), , drop = FALSE]
    if (!nrow(status)) {
      return(git_done(list(ok = TRUE, files = list(), dirs = dirs, truncated = FALSE)))
    }
    deadline <- step_deadline()
    add_kill(.turn_files_exec(
      "stat", c("--printf", "%Y\t%F\t%n\\0", "--", status$path), root, deadline,
      function(stat_result) on_stat(stat_result, status, dirs, truncated, deadline)))
  }

  on_stat <- function(result, status, dirs, truncated, deadline) {
    if (cancelled) return(invisible(NULL))
    # stat exits 1 when a file vanished in between; what it printed still counts.
    if (!isTRUE(result$ok)) return(git_fail(result))
    stats <- .turn_files_parse_stat(result$out)
    stats <- stats[stats$mtime >= floor(since) - 1, , drop = FALSE]
    recent_rows <- merge(status, stats, by = "path", sort = FALSE)
    if (!nrow(recent_rows)) {
      return(git_done(list(ok = TRUE, files = list(), dirs = dirs, truncated = truncated,
                           seen = status$path)))
    }
    tracked <- recent_rows$path[!recent_rows$untracked]
    fresh <- recent_rows$path[recent_rows$untracked & recent_rows$regular]
    counts <- list(numstat = NULL, wc = NULL, sniff = NULL)
    pending <- 0L
    finish_one <- function(key, value) {
      if (cancelled) return(invisible(NULL))
      if (!isTRUE(value$ok)) return(git_fail(value))
      counts[[key]] <<- value
      pending <<- pending - 1L
      if (pending == 0L) git_done(build(recent_rows, counts, dirs, truncated, status$path))
    }
    if (length(tracked)) pending <- pending + 1L
    if (length(fresh)) pending <- pending + 2L
    if (pending == 0L) return(git_done(build(recent_rows, counts, dirs, truncated, status$path)))
    if (length(tracked)) {
      add_kill(.turn_files_exec(
        git, git_args("diff", "--numstat", "-z", "--no-renames", "HEAD", "--", tracked), root, deadline,
        function(value) finish_one("numstat", value), env = git_env))
    }
    if (length(fresh)) {
      add_kill(.turn_files_exec(
        "wc", c("-l", "--", fresh), root, deadline,
        function(value) finish_one("wc", value)))
      # Which new files are binary (a NUL in the first 8 KB): no budget, git
      # already bounded the list.
      sniff_cmd <- .turn_files_probe_command(since, 1e9, fresh, probe)
      add_kill(.turn_files_exec(
        sniff_cmd$command, sniff_cmd$args, root, deadline,
        function(value) finish_one("sniff", value)))
    }
  }

  build <- function(recent_rows, counts, dirs, truncated, seen) {
    numstat <- if (is.null(counts$numstat)) list() else .turn_files_parse_numstat(counts$numstat$out)
    wc <- if (is.null(counts$wc)) list() else {
      text <- rawToChar(counts$wc$out)
      Encoding(text) <- "UTF-8"
      .turn_files_parse_wc(text, recent_rows$path)
    }
    sniff <- if (is.null(counts$sniff)) .turn_files_parse_probe("") else {
      text <- rawToChar(counts$sniff$out)
      Encoding(text) <- "UTF-8"
      .turn_files_parse_probe(text)
    }
    binary_new <- sniff$path[sniff$binary %in% TRUE]
    files <- lapply(seq_len(nrow(recent_rows)), function(i) {
      path <- recent_rows$path[[i]]
      if (isTRUE(recent_rows$untracked[[i]])) {
        n <- wc[[path]]
        binary <- path %in% binary_new || (isTRUE(recent_rows$regular[[i]]) && is.null(n))
        if (!isTRUE(recent_rows$regular[[i]])) binary <- FALSE
        return(list(path = path, added = if (is.null(n) || binary) NULL else n, removed = 0,
                    created = TRUE, binary = binary))
      }
      n <- numstat[[path]]
      # Touched (mtime) but identical to HEAD: not a change.
      if (is.null(n)) return(NULL)
      if (anyNA(n)) return(list(path = path, added = NULL, removed = NULL, created = FALSE, binary = TRUE))
      if (n[[1L]] == 0 && n[[2L]] == 0) return(NULL)
      list(path = path, added = n[[1L]], removed = n[[2L]], created = FALSE, binary = FALSE)
    })
    list(ok = TRUE, files = Filter(Negate(is.null), files), dirs = dirs, truncated = truncated, seen = seen)
  }

  # The named paths: stat (50 ms budget) and sniff in one child, and which are
  # tracked, both in parallel with git status.
  if (length(named)) {
    # One git step's time: a stalled read never holds the card longer than git would.
    probe_deadline <- step_deadline()
    probe_cmd <- .turn_files_probe_command(since, stat_budget_ms, named, probe)
    add_kill(.turn_files_exec(
      probe_cmd$command, probe_cmd$args, root, probe_deadline,
      function(value) {
        if (cancelled) return(invisible(NULL))
        rows <- if (isTRUE(value$ok)) {
          text <- rawToChar(value$out)
          Encoding(text) <- "UTF-8"
          .turn_files_parse_probe(text)
        } else .turn_files_parse_probe("")
        state$probe <- list(ok = isTRUE(value$ok), rows = rows)
        if (isTRUE(state$retry_pending)) send_partial()
        settle()
      }))
    add_kill(.turn_files_exec(
      git, git_args("ls-files", "-z", "--", named), root, probe_deadline,
      function(value) {
        if (cancelled) return(invisible(NULL))
        ok <- isTRUE(value$ok) && identical(as.integer(value$status), 0L)
        state$tracked <- list(ok = ok, paths = if (ok) .turn_files_split_nul(value$out) else character())
        if (isTRUE(state$retry_pending)) send_partial()
        settle()
      }, env = git_env))
  }

  run_status(1L)
  cancel
}

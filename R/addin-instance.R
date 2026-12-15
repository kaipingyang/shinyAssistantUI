# Plan 204 (0.5.7.9045): what is running, and how did it end?
#
# A Background Job writes `<lifecycle log>.instance.json` while it runs (pid,
# port, mode, version, its Claude CLI clients) and an exit event to its
# lifecycle log when it stops. `addin_status()` reads these from the main R
# session (no Viewer needed) and checks each live instance's own port once.
# A Job killed by a signal leaves its instance file behind; the next start or
# status call records it as `vanished`.

.aui_instance_state <- new.env(parent = emptyenv())
.aui_instance_state$quit <- FALSE
.aui_instance_state$providers <- list()
.aui_instance_state$serial <- 0L

.aui_instance_exit_events <- c("quit", "completed", "failed", "interrupted", "stopped", "vanished")

.aui_instance_path <- function(log_path) {
  if (!is.character(log_path) || length(log_path) != 1L || is.na(log_path) || !nzchar(log_path))
    return(NULL)
  paste0(log_path, ".instance.json")
}

# Quit addin: the Job's exit event says `quit` rather than `completed`.
.aui_mark_quit <- function() {
  .aui_instance_state$quit <- TRUE
  invisible(TRUE)
}

# Plan 204: reason, exit code and signal for an exit event.
.aui_exit_details <- function(outcome) {
  switch(outcome,
    completed = list(reason = "normal", exit_code = 0L, signal = NULL),
    quit = list(reason = "quit", exit_code = 0L, signal = NULL),
    failed = list(reason = "error", exit_code = 1L, signal = NULL),
    interrupted = list(reason = "killed", exit_code = NULL, signal = "SIGINT"),
    vanished = list(reason = "vanished", exit_code = NULL, signal = NULL),
    list(reason = "unknown", exit_code = NULL, signal = NULL)
  )
}

.aui_exit_outcome <- function(outcome) {
  if (identical(outcome, "completed") && isTRUE(.aui_instance_state$quit)) "quit" else outcome
}

# Handlers register a function returning their CLI clients; returns an unregister function.
.aui_register_clients_snapshot <- function(fn) {
  if (!is.function(fn)) return(function() invisible(FALSE))
  .aui_instance_state$serial <- .aui_instance_state$serial + 1L
  key <- paste0("p", .aui_instance_state$serial)
  .aui_instance_state$providers[[key]] <- fn
  function() {
    .aui_instance_state$providers[[key]] <- NULL
    invisible(TRUE)
  }
}

.aui_clients_snapshot <- function() {
  out <- list()
  for (fn in .aui_instance_state$providers) {
    rows <- tryCatch(fn(), error = function(error) list())
    if (is.list(rows)) out <- c(out, rows)
  }
  out
}

# Short, log-safe summary of an error: first line, long token-like strings and
# credential-looking words removed, at most 120 characters.
.aui_condition_summary <- function(condition) {
  text <- tryCatch(conditionMessage(condition), error = function(error) "")
  if (!is.character(text) || !length(text) || is.na(text[[1L]])) return(NULL)
  lines <- strsplit(text[[1L]], "\n", fixed = TRUE)[[1L]]
  text <- if (length(lines)) lines[[1L]] else ""
  text <- gsub("(?i)(api[_-]?key|token|secret|password|bearer)[^[:space:]]*", "<redacted>", text, perl = TRUE)
  text <- gsub("[A-Za-z0-9_+/=-]{24,}", "<redacted>", text, perl = TRUE)
  text <- trimws(text)
  if (!nzchar(text)) return(NULL)
  substr(text, 1L, 120L)
}

.aui_process_token <- function(pid) {
  pid <- suppressWarnings(as.integer(pid))
  if (is.na(pid) || pid < 1L) return(NA_character_)
  token <- tryCatch(.native_process_start_token(pid), error = function(error) NULL)
  if (is.character(token) && length(token) == 1L && !is.na(token) && nzchar(token)) token else NA_character_
}

# Alive and still the same process (a recycled pid has another start token).
.aui_pid_alive <- function(pid, token = NA_character_) {
  pid <- suppressWarnings(as.integer(pid))
  if (is.na(pid) || pid < 1L) return(FALSE)
  current <- .aui_process_token(pid)
  if (!is.na(current)) {
    return(is.na(token) || !nzchar(token %||% "") || identical(as.character(token), current))
  }
  isTRUE(tryCatch(tools::pskill(pid, 0L), error = function(error) FALSE))
}


# Plan 211 (0.5.7.9053): instance files live under HOME, which several hosts share
# (another Workbench session, a Pod). A process id means something only on the
# host (container: host name + process namespace) that wrote the file, so other
# hosts never judge, record or remove it.
.aui_host_id <- function() {
  node <- tryCatch(Sys.info()[["nodename"]], error = function(error) "")
  if (!is.character(node) || length(node) != 1L || is.na(node)) node <- ""
  ns <- tryCatch(Sys.readlink("/proc/self/ns/pid"), error = function(error) "")
  if (!is.character(ns) || length(ns) != 1L || is.na(ns)) ns <- ""
  id <- paste0(node, if (nzchar(ns)) paste0("/", ns) else "")
  if (nzchar(id)) id else "unknown-host"
}

# "local" (written on this host), "remote" (another host) or "unknown" (a file
# from before 0.5.7.9053, without a host).
.aui_instance_locality <- function(record) {
  host <- if (is.list(record)) record$host_id else NULL
  if (!is.character(host) || length(host) != 1L || is.na(host) || !nzchar(host)) return("unknown")
  if (identical(host, .aui_host_id())) "local" else "remote"
}

# A running Job rewrites its file every refresh period; older than this, it has
# most likely ended.
.aui_instance_stale_secs <- function() {
  max(300, 5 * .aui_instance_refresh_secs())
}

.aui_instance_stale <- function(record, now = Sys.time()) {
  updated <- if (is.list(record) && is.character(record$updated_at))
    suppressWarnings(as.POSIXct(record$updated_at, format = "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")) else NA
  if (length(updated) != 1L || is.na(updated)) return(TRUE)
  as.numeric(difftime(now, updated, units = "secs")) > .aui_instance_stale_secs()
}

# Whether this host may decide that the instance's process is gone.
.aui_instance_gone_here <- function(record, locality = .aui_instance_locality(record)) {
  if (identical(locality, "remote")) return(FALSE)
  alive <- is.list(record) && .aui_pid_alive(record$pid, record$start_token %||% NA_character_)
  if (alive) return(FALSE)
  # An older file may come from another host: only once it stopped refreshing.
  identical(locality, "local") || .aui_instance_stale(record)
}

.aui_instance_write_json <- function(path, value) {
  tmp <- paste0(path, ".tmp")
  ok <- tryCatch({
    suppressWarnings(dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE))
    writeLines(jsonlite::toJSON(value, auto_unbox = TRUE, null = "null", pretty = TRUE), tmp)
    file.rename(tmp, path)
  }, error = function(error) FALSE)
  if (!isTRUE(ok)) unlink(tmp, force = TRUE)
  isTRUE(ok)
}

.aui_instance_record <- function(info, clients = .aui_clients_snapshot()) {
  c(info[setdiff(names(info), "host_id")], list(
    host_id = .aui_host_id(),
    updated_at = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
    clients = unname(clients)
  ))
}

# Plan 210: also how often the Job checks for a reinstall of the package. Gates set
# option shinyAssistantUI.instance_refresh_secs to a few seconds.
.aui_instance_refresh_secs <- function() {
  value <- suppressWarnings(as.numeric(getOption("shinyAssistantUI.instance_refresh_secs", 60))[1L])
  if (is.na(value) || !is.finite(value) || value < 1) 60 else value
}

# Writes the record now and every `interval` seconds until stopped.
.aui_instance_start_writer <- function(path, info, interval = 60,
                                       schedule = function(callback, delay) later::later(callback, delay = delay),
                                       on_tick = NULL) {
  if (is.null(path)) return(function() invisible(FALSE))
  state <- new.env(parent = emptyenv())
  state$active <- TRUE
  tick <- function() {
    if (!isTRUE(state$active)) return(invisible(NULL))
    .aui_timed("instance_refresh", .aui_instance_write_json(path, .aui_instance_record(info)))
    # Plan 210: the package watch rides on this timer.
    if (is.function(on_tick)) tryCatch(.aui_timed("package_watch", on_tick()), error = function(e) NULL)
    schedule(tick, interval)
    invisible(NULL)
  }
  schedule(tick, 0)
  function() {
    state$active <- FALSE
    unlink(path, force = TRUE)
    invisible(TRUE)
  }
}

.aui_instance_read_json <- function(path) {
  tryCatch(jsonlite::fromJSON(path, simplifyVector = FALSE), error = function(error) NULL)
}

.aui_lifecycle_rows <- function(path) {
  lines <- tryCatch(readLines(path, warn = FALSE), error = function(error) character(0))
  lapply(lines, function(line) {
    parts <- strsplit(trimws(line), " ", fixed = TRUE)[[1L]]
    keys <- sub("=.*$", "", parts)
    values <- sub("^[^=]*=", "", parts)
    stats::setNames(as.list(values), keys)
  })
}

.aui_log_has_exit <- function(path) {
  rows <- .aui_lifecycle_rows(path)
  if (!length(rows)) return(FALSE)
  events <- vapply(rows, function(row) row$event %||% "", character(1))
  last_start <- max(c(0L, which(events %in% c("submitting", "starting"))))
  any(events[seq_along(events) > last_start] %in% .aui_instance_exit_events)
}

# Instance files whose process is gone: record `vanished` (once) and remove them.
# Plan 211: only files this host can judge (see .aui_instance_gone_here()).
.aui_sweep_stale_instances <- function(directory = .aui_storage_path("logs")) {
  files <- list.files(directory, pattern = "\\.instance\\.json$", full.names = TRUE)
  swept <- character(0)
  for (file in files) {
    record <- .aui_instance_read_json(file)
    if (!.aui_instance_gone_here(record)) next
    log <- sub("\\.instance\\.json$", "", file)
    if (file.exists(log) && !.aui_log_has_exit(log)) {
      started <- if (is.list(record) && is.character(record$started_at))
        suppressWarnings(as.POSIXct(record$started_at, format = "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")) else NA
      ran_ms <- if (length(started) == 1L && !is.na(started))
        round(max(0, as.numeric(difftime(Sys.time(), started, units = "secs"))) * 1000) else NULL
      .claude_bg_log_event(log, "vanished", mode = record$mode, port = record$port,
                           reason = "vanished", duration_ms = ran_ms,
                           # 0.5.8.9039: when the Job last refreshed its instance file.
                           last_refresh = if (is.list(record)) record$updated_at else NULL)
    }
    unlink(file, force = TRUE)
    swept <- c(swept, file)
  }
  invisible(swept)
}

.aui_probe_instance_port <- function(host, port, timeout = 2) {
  port <- suppressWarnings(as.integer(port))
  host <- as.character(host %||% "")[1L]
  if (is.na(port) || port < 1L || !host %in% c("127.0.0.1", "localhost")) {
    return(list(ok = NA, ms = NA_real_))
  }
  old <- options(timeout = timeout)
  on.exit(options(old), add = TRUE)
  started <- Sys.time()
  ok <- tryCatch({
    con <- url(sprintf("http://%s:%d/", host, port), open = "rb")
    on.exit(try(close(con), silent = TRUE), add = TRUE)
    length(readBin(con, "raw", 1L)) >= 0L
  }, warning = function(warning) FALSE, error = function(error) FALSE)
  list(ok = isTRUE(ok), ms = round(as.numeric(difftime(Sys.time(), started, units = "secs")) * 1000))
}

# Direct children of `pid` whose command line mentions claude (Linux /proc).
.aui_claude_children <- function(pid) {
  pid <- suppressWarnings(as.integer(pid))
  if (is.na(pid) || !dir.exists("/proc")) return(list())
  children <- tryCatch(
    suppressWarnings(as.integer(strsplit(trimws(readLines(
      file.path("/proc", pid, "task", pid, "children"), n = 1L, warn = FALSE
    )), "[[:space:]]+")[[1L]])),
    error = function(error) integer()
  )
  children <- children[!is.na(children)]
  boot <- tryCatch({
    stat <- readLines("/proc/stat", warn = FALSE)
    as.numeric(sub("^btime ", "", grep("^btime ", stat, value = TRUE)[1L]))
  }, error = function(error) NA_real_)
  out <- list()
  for (child in children) {
    cmd <- tryCatch({
      raw <- readBin(file.path("/proc", child, "cmdline"), "raw", 65536L)
      raw[raw == as.raw(0L)] <- as.raw(32L)
      rawToChar(raw)
    }, error = function(error) "")
    if (!grepl("claude", cmd, fixed = TRUE)) next
    started <- tryCatch({
      fields <- strsplit(sub("^.*\\) ", "", readLines(file.path("/proc", child, "stat"), warn = FALSE)), " ")[[1L]]
      boot + as.numeric(fields[[20L]]) / 100
    }, error = function(error) NA_real_)
    session <- regmatches(cmd, regexpr("--resume[ =][0-9a-fA-F-]+", cmd))
    out[[length(out) + 1L]] <- list(
      pid = child,
      started_at = if (is.na(started)) NA_character_ else
        format(as.POSIXct(started, origin = "1970-01-01", tz = "UTC"), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
      session = if (length(session)) substr(sub("^--resume[ =]", "", session), 1L, 8L) else NA_character_
    )
  }
  out
}

# 0.5.8.9039: page start/end rows are in the log but not in this summary (one per
# page; they would push the Job start/exit records out).
.aui_recent_lifecycle <- function(directory, n = 12L, files = 6L,
                                  exclude = c("page_start", "page_end")) {
  logs <- list.files(directory, pattern = "\\.log$", full.names = TRUE)
  if (!length(logs)) return(data.frame())
  logs <- logs[order(file.info(logs, extra_cols = FALSE)$mtime, decreasing = TRUE)]
  rows <- list()
  for (log in utils::head(logs, files)) {
    for (row in .aui_lifecycle_rows(log)) {
      if ((row$event %||% "") %in% exclude) next
      rows[[length(rows) + 1L]] <- data.frame(
        time = row$timestamp %||% NA_character_, event = row$event %||% NA_character_,
        mode = row$mode %||% NA_character_, port = row$port %||% NA_character_,
        version = row$package_version %||% NA_character_,
        condition = row$condition %||% NA_character_, log = basename(log),
        stringsAsFactors = FALSE
      )
    }
  }
  if (!length(rows)) return(data.frame())
  all <- do.call(rbind, rows)
  all <- all[order(all$time, decreasing = TRUE), , drop = FALSE]
  utils::head(all, n)
}

.aui_recent_viewer_calls <- function(n = 8L, path = .viewer_call_log_path()) {
  if (is.null(path) || !file.exists(path)) return(character(0))
  lines <- tryCatch(readLines(path, warn = FALSE), error = function(e) character(0))
  rev(utils::tail(lines, n))
}

#' Show the running addin Background Jobs and how recent ones ended
#'
#' Prints, for each RStudio addin Background Job started by this package, whether
#' it is alive and answering on its own local port, the Claude Code processes it
#' runs (with how long each has been idle) and the most recent start and exit
#' records, and the latest Viewer calls this R session made (target host and
#' port only; recorded once the addin has been opened in the session). Useful
#' when the Viewer pane is blank: run it from the Console.
#'
#' Only the port each Job recorded for itself is contacted, once, with a short
#' timeout. Jobs that ended without a record (for example killed by a signal)
#' are recorded as `vanished`.
#'
#' @param n Number of recent start/exit records to show.
#' @param probe Whether to check each live Job's own port.
#' @return Invisibly, a list with `instances`, `recent` and `viewer_calls`.
#' @export
addin_status <- function(n = 12L, probe = TRUE) {
  directory <- .aui_storage_path("logs")
  .aui_sweep_stale_instances(directory)
  files <- list.files(directory, pattern = "\\.instance\\.json$", full.names = TRUE)
  now <- Sys.time()
  instances <- lapply(files, function(file) {
    record <- .aui_instance_read_json(file) %||% list()
    where <- .aui_instance_locality(record)
    # Plan 211: another host's process (and its 127.0.0.1) cannot be seen from here.
    alive <- if (identical(where, "remote")) NA else
      .aui_pid_alive(record$pid, record$start_token %||% NA_character_)
    stale <- .aui_instance_stale(record, now)
    port_check <- if (isTRUE(probe) && isTRUE(alive)) .aui_probe_instance_port(record$host, record$port)
      else list(ok = NA, ms = NA_real_)
    tracked <- record$clients %||% list()
    processes <- if (isTRUE(alive)) .aui_claude_children(record$pid) else list()
    clients <- lapply(processes, function(process) {
      match <- Filter(function(client) identical(as.integer(client$pid %||% NA), process$pid), tracked)
      client <- if (length(match)) match[[1L]] else list()
      idle <- if (is.character(client$last_activity) && nzchar(client$last_activity)) {
        round(as.numeric(difftime(now, as.POSIXct(client$last_activity, format = "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
                                  units = "mins")))
      } else NA_real_
      list(pid = process$pid, started_at = process$started_at,
           session = client$session %||% process$session, thread = client$thread %||% NA_character_,
           busy = client$busy %||% NA, idle_minutes = idle, tracked = length(match) > 0L)
    })
    list(pid = record$pid, mode = record$mode, port = record$port, version = record$package_version,
         started_at = record$started_at, updated_at = record$updated_at, alive = alive,
         where = where, stale = stale,
         answers = port_check$ok, answer_ms = port_check$ms, clients = clients, log = basename(record$log %||% ""))
  })
  recent <- .aui_recent_lifecycle(directory, n = n)
  viewer_calls <- .aui_recent_viewer_calls()
  .aui_print_status(instances, recent, viewer_calls)
  invisible(list(instances = instances, recent = recent, viewer_calls = viewer_calls))
}

.aui_print_status <- function(instances, recent, viewer_calls = character(0)) {
  cat("shinyAssistantUI addin status\n")
  if (!length(instances)) {
    cat("  No running addin Background Job.\n")
  }
  for (instance in instances) {
    state <- if (identical(instance$where, "remote")) {
      minutes <- .aui_minutes_since(instance$updated_at)
      paste0("on another host (Workbench session or Pod), ",
             if (isTRUE(instance$stale)) "no update for " else "last update ",
             if (is.na(minutes)) "?" else minutes, " min ago",
             if (isTRUE(instance$stale)) " (may have ended)" else "")
    } else if (!isTRUE(instance$alive)) "not running" else if (isTRUE(instance$answers)) "running, answers"
      else if (isFALSE(instance$answers)) "running, NOT answering" else "running"
    cat(sprintf("  %s job (pid %s, port %s, %s): %s%s\n",
                instance$mode %||% "?", instance$pid %||% "?", instance$port %||% "?",
                instance$version %||% "?", state,
                if (is.numeric(instance$answer_ms) && !is.na(instance$answer_ms))
                  sprintf(" in %d ms", as.integer(instance$answer_ms)) else ""))
    if (!length(instance$clients)) cat("    no Claude Code process\n")
    for (client in instance$clients) {
      cat(sprintf("    claude pid %s since %s, session %s%s%s\n",
                  client$pid, client$started_at %||% "?", client$session %||% "?",
                  if (isTRUE(client$busy)) ", busy" else if (!is.na(client$idle_minutes))
                    sprintf(", idle %d min", as.integer(client$idle_minutes)) else "",
                  if (isTRUE(client$tracked)) "" else ", not tracked by the addin"))
    }
  }
  if (nrow(recent)) {
    cat("  Recent start/exit records (UTC):\n")
    for (i in seq_len(nrow(recent))) {
      cat(sprintf("    %s  %-11s %-9s port %s  %s%s\n", recent$time[[i]], recent$event[[i]],
                  if (is.na(recent$mode[[i]])) "" else recent$mode[[i]], recent$port[[i]], recent$version[[i]],
                  if (!is.na(recent$condition[[i]])) paste0("  ", recent$condition[[i]]) else ""))
    }
  }
  if (length(viewer_calls)) {
    cat("  Recent Viewer calls in this R session (newest first):\n")
    for (line in viewer_calls) cat("    ", line, "\n", sep = "")
  }
  cat("  Reopen the addin from the Addins menu if its Viewer page is blank.\n")
  invisible(NULL)
}

.aui_raw_hash <- function(value) {
  path <- tempfile("aui-hash-")
  on.exit(unlink(path, force = TRUE), add = TRUE)
  tryCatch({
    writeBin(if (is.raw(value)) value else serialize(value, NULL, version = 2L), path)
    unname(tools::md5sum(path))
  }, error = function(error) NA_character_)
}

# Plan 204: a running Job for this request, found through its instance file
# (main-session registry empty, e.g. after Restart R). Reused only when the
# process is alive and its own port answers with its identity (`probe`).
# Matching files whose Job is gone are removed, so an old address is never used.
.aui_find_live_instance <- function(key, hash, probe, directory = .aui_storage_path("logs")) {
  if (!is.character(key) || is.na(hash)) return(NULL)
  files <- list.files(directory, pattern = "\\.instance\\.json$", full.names = TRUE)
  for (file in files) {
    record <- .aui_instance_read_json(file)
    if (!is.list(record) || !identical(record$request_key, key) ||
        !identical(record$request_hash, hash)) next
    # Plan 211: a Job on another host cannot be reached at its 127.0.0.1 address.
    if (identical(.aui_instance_locality(record), "remote")) next
    usable <- .aui_pid_alive(record$pid, record$start_token %||% NA_character_) &&
      is.character(record$nonce) && nzchar(record$nonce) &&
      isTRUE(tryCatch(probe(list(host = record$host, port = record$port,
                                 nonce = record$nonce, mode = record$mode)),
                      error = function(error) FALSE))
    if (usable) return(record)
    if (.aui_instance_gone_here(record)) {
      .aui_sweep_stale_instances(directory)
    }
  }
  NULL
}

.aui_minutes_since <- function(stamp, now = Sys.time()) {
  time <- if (is.character(stamp) && length(stamp) == 1L)
    suppressWarnings(as.POSIXct(stamp, format = "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")) else NA
  if (length(time) != 1L || is.na(time)) return(NA_integer_)
  as.integer(max(0, round(as.numeric(difftime(now, time, units = "mins")))))
}


# RStudio addin — main session: notice a Background Job that stopped answering.
#
# 0.5.8.9039. A Job whose R event loop is busy or stuck (seen 2026-12-15: 85 s of
# silence before a blank Viewer) keeps its WebSocket and port open but answers
# nothing, and Quit addin cannot reach it. The main session already runs one
# Viewer-restore watcher per Job (1 s ticks); its watchdog adds, every 15 s:
#   * the Job's instance file was not refreshed for max(180 s, 3 x refresh period);
#   * or the live Job's own 127.0.0.1 port gives no HTTP answer within 3 s. The
#     probe is a non-blocking socket read on later ticks, so the main session never
#     waits for it. The request goes to a path only R answers (a 404), never the UI.
# Either makes the Job "not responding": one Console message per Job (with how to
# restart it) and a lifecycle event per change. The Job is never stopped: it may be
# running a long task.

.job_watchdog_every_secs <- 15
.job_watchdog_probe_secs <- 3

.job_watchdog_stale_secs <- function(refresh_secs = .aui_instance_refresh_secs()) {
  max(180, 3 * refresh_secs)
}

# Non-blocking HTTP probe. poll(): "ok" (an HTTP status line came back), "wait"
# (nothing yet) or "error" (connection refused or reset).
.job_watchdog_probe_open <- function(host, port) {
  con <- tryCatch(
    suppressWarnings(socketConnection(host = host, port = as.integer(port), server = FALSE,
                                      blocking = FALSE, open = "r+", timeout = 1)),
    error = function(e) NULL
  )
  if (is.null(con)) return(list(poll = function() "error", close = function() invisible(NULL)))
  sent <- tryCatch({
    writeLines(c("GET /__shinyassistantui_watchdog HTTP/1.0",
                 sprintf("Host: %s:%d", host, as.integer(port)), "Connection: close", ""),
               con = con, sep = "\r\n", useBytes = TRUE)
    TRUE
  }, error = function(e) FALSE, warning = function(w) FALSE)
  open <- TRUE
  close_con <- function() {
    if (open) { open <<- FALSE; try(close(con), silent = TRUE) }
    invisible(NULL)
  }
  poll <- function() {
    if (!open || !sent) return("error")
    line <- tryCatch(suppressWarnings(readLines(con, n = 1L, warn = FALSE)),
                     error = function(e) NULL)
    if (is.null(line)) return("error")
    if (length(line) && grepl("^HTTP/1\\.[01] [0-9]{3}", line[[1L]])) return("ok")
    "wait"
  }
  list(poll = poll, close = close_con)
}

.job_watchdog_message <- function(record, reason, at) {
  why <- if (identical(reason, "stale_heartbeat")) "it has not updated its status file for minutes"
    else "it did not answer on its port within 3 s"
  sprintf(paste(
    "[ADDIN] %s The addin Background Job (pid %s, port %s) is not responding: %s.",
    "It may be busy with a long task; the page comes back by itself when it answers.",
    "Run shinyAssistantUI::addin_status() to see its state. To restart it, stop the job",
    "in the Background Jobs pane, then open the addin again from the Addins menu."
  ), .viewer_restore_clock(at), record$pid %||% "?", record$port %||% "?", why)
}

.new_job_watchdog <- function(read_record, log_event = function(event, ...) NULL,
                              notify = message, now = function() as.numeric(Sys.time()),
                              pid_alive = function(record) .aui_pid_alive(record$pid, record$start_token %||% NA_character_),
                              probe_open = .job_watchdog_probe_open,
                              refresh_secs = .aui_instance_refresh_secs(),
                              every = .job_watchdog_every_secs, probe_secs = .job_watchdog_probe_secs) {
  state <- new.env(parent = emptyenv())
  state$next_at <- -Inf
  state$probe <- NULL
  state$unresponsive <- FALSE
  state$said <- FALSE
  state$record <- NULL
  state$running <- TRUE
  log_ev <- function(event, ...) tryCatch(log_event(event, ...), error = function(e) NULL)
  finish_probe <- function() {
    probe <- state$probe
    state$probe <- NULL
    if (is.list(probe)) tryCatch(probe$handle$close(), error = function(e) NULL)
    invisible(NULL)
  }
  set_unresponsive <- function(reason) {
    if (state$unresponsive) return(invisible(NULL))
    state$unresponsive <- TRUE
    log_ev("job_not_responding", reason = reason)
    if (!state$said) {
      state$said <- TRUE
      tryCatch(notify(.job_watchdog_message(state$record, reason, now())), error = function(e) NULL)
    }
    invisible(NULL)
  }
  set_responsive <- function() {
    if (!state$unresponsive) return(invisible(NULL))
    state$unresponsive <- FALSE
    log_ev("job_responding")
    invisible(NULL)
  }
  poll_probe <- function() {
    probe <- state$probe
    if (!is.list(probe)) return(invisible(NULL))
    result <- tryCatch(probe$handle$poll(), error = function(e) "error")
    if (identical(result, "ok")) {
      finish_probe(); set_responsive()
    } else if (identical(result, "error")) {
      finish_probe()              # refused: the Job is going away; the watcher sees it
    } else if (now() - probe$started >= probe_secs) {
      finish_probe(); set_unresponsive("no_http_answer")
    }
    invisible(NULL)
  }
  heavy <- function() {
    record <- tryCatch(read_record(), error = function(e) NULL)
    state$record <- record
    if (!is.list(record) || identical(.aui_instance_locality(record), "remote")) {
      state$running <- FALSE
      return(invisible(NULL))
    }
    state$running <- isTRUE(tryCatch(pid_alive(record), error = function(e) FALSE))
    if (!state$running) return(invisible(NULL))
    updated <- if (is.character(record$updated_at))
      suppressWarnings(as.POSIXct(record$updated_at, format = "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")) else NA
    if (length(updated) == 1L && !is.na(updated) &&
        now() - as.numeric(updated) > .job_watchdog_stale_secs(refresh_secs)) {
      return(set_unresponsive("stale_heartbeat"))
    }
    if (is.null(state$probe) && identical(as.character(record$host %||% ""), "127.0.0.1")) {
      handle <- tryCatch(probe_open(record$host, record$port), error = function(e) NULL)
      if (is.list(handle)) state$probe <- list(handle = handle, started = now())
    }
    invisible(NULL)
  }
  tick <- function() {
    if (now() >= state$next_at) {
      state$next_at <- now() + every
      heavy()
    }
    poll_probe()
    invisible(NULL)
  }
  list(
    tick = tick,
    unresponsive = function() isTRUE(state$unresponsive),
    # FALSE once the instance file says the process is gone (or there is none).
    running = function() isTRUE(state$running),
    stop = finish_probe
  )
}

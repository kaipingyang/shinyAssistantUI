# 0.5.8.9042: heavy reads off the Job's main event loop.
#
# A function of this package runs in a child R process (callr). The parent is
# woken once, by the child's exit (the callr poll connection watched with
# `later::later_fd()`), not by a timer, and gets `on_done(result)` from the
# later loop:
#   list(ok = TRUE, value = <the function's value>)
#   list(ok = FALSE, error = "<message>", timeout = TRUE/FALSE)
# Past `timeout` seconds the child is killed. `.aui_worker_run()` returns a
# function that cancels the work (the child is killed, `on_done` is not called).
#
# The child loads the same installed package (or the dev tree, as the history
# index worker does), so only the function name and plain arguments cross the
# process boundary.

.aui_worker_available <- function() {
  requireNamespace("callr", quietly = TRUE) && requireNamespace("processx", quietly = TRUE)
}

# Test seam: the process starter. Returns a callr r_process.
.aui_worker_start <- function(fn, args) {
  callr::r_bg(
    function(fn, args, dev_path) {
      if (!is.null(dev_path)) {
        pkgload::load_all(dev_path, quiet = TRUE, helpers = FALSE, attach_testthat = FALSE)
      }
      do.call(get(fn, envir = asNamespace("shinyAssistantUI"), inherits = FALSE), args)
    },
    args = list(fn = fn, args = args, dev_path = .history_worker_dev_path()),
    stdout = NULL, stderr = NULL, supervise = TRUE, package = FALSE
  )
}

# Wake `callback` when `process` exits or `secs` pass, whichever is first. The
# callback gets no arguments. Uses the process's poll connection when it has one
# and `later_fd()` exists; otherwise checks once a second.
.aui_worker_wait <- function(process, secs, callback) {
  fd <- tryCatch(processx::conn_get_fileno(process$get_poll_connection()),
                 error = function(error) NULL)
  secs <- max(0, as.numeric(secs))
  if (!is.null(fd) && "later_fd" %in% getNamespaceExports("later")) {
    later::later_fd(function(ready) callback(), readfds = fd, timeout = secs)
  } else {
    later::later(callback, delay = min(1, secs))
  }
  invisible(NULL)
}

.aui_worker_run <- function(fn, args = list(), on_done, timeout = 300,
                            start = .aui_worker_start, tree = FALSE) {
  # 0.5.9.9014: `tree = TRUE` also ends the child's own children (LibreOffice).
  kill <- function(process) if (isTRUE(tree)) process$kill_tree() else process$kill()
  finished <- FALSE
  process <- NULL
  finish <- function(value) {
    if (finished) return(invisible(NULL))
    finished <<- TRUE
    tryCatch(on_done(value), error = function(error) NULL)
    invisible(NULL)
  }
  cancel <- function() {
    finished <<- TRUE
    if (!is.null(process)) tryCatch(kill(process), error = function(error) NULL)
    invisible(NULL)
  }
  timeout <- suppressWarnings(as.numeric(timeout)[[1L]])
  if (!is.finite(timeout) || timeout <= 0) timeout <- 300
  deadline <- as.numeric(Sys.time()) + timeout
  process <- tryCatch(start(fn, args), error = function(error) error)
  if (inherits(process, "error")) {
    message <- conditionMessage(process)
    process <- NULL
    later::later(function() finish(list(ok = FALSE, error = message, timeout = FALSE)), 0)
    return(cancel)
  }
  collect <- function() {
    if (finished) return(invisible(NULL))
    alive <- tryCatch(process$is_alive(), error = function(error) FALSE)
    if (alive) {
      # The poll connection is ready just before the child is reaped.
      tryCatch(process$wait(200L), error = function(error) NULL)
      alive <- tryCatch(process$is_alive(), error = function(error) FALSE)
    }
    if (!alive) {
      value <- tryCatch(list(ok = TRUE, value = process$get_result()),
                        error = function(error) list(
                          ok = FALSE, error = conditionMessage(error), timeout = FALSE
                        ))
      return(finish(value))
    }
    left <- deadline - as.numeric(Sys.time())
    if (left <= 0) {
      tryCatch(kill(process), error = function(error) NULL)
      return(finish(list(ok = FALSE, error = "timed out", timeout = TRUE)))
    }
    .aui_worker_wait(process, left, collect)
    invisible(NULL)
  }
  .aui_worker_wait(process, timeout, collect)
  cancel
}

# Size above which a full SDK parse of a transcript runs in a worker
# (`shinyAssistantUI.history_sdk_background_bytes`, default 4 MiB; the SDK
# parses about 4 MB/s, so smaller files stay under a second on the loop).
.history_sdk_background_bytes <- function() {
  value <- suppressWarnings(as.numeric(getOption(
    "shinyAssistantUI.history_sdk_background_bytes", 4 * 1024^2
  ))[[1L]])
  if (!is.finite(value) || value < 0) value <- 4 * 1024^2
  value
}

# TRUE when the transcript of `session_id` is large enough that parsing it must
# not run on the main loop and a worker can run. Unknown paths stay FALSE.
.history_sdk_parse_in_worker <- function(session_id, directory = NULL, path = NULL) {
  if (!isTRUE(.aui_worker_available())) return(FALSE)
  path <- path %||% tryCatch(.find_claude_session_file(session_id, directory),
                             error = function(error) NULL)
  if (!is.character(path) || length(path) != 1L || is.na(path) || !file.exists(path)) {
    return(FALSE)
  }
  isTRUE(file.size(path) > .history_sdk_background_bytes())
}

# Worker body: SDK parse + thread conversion, newest `limit` messages.
.history_sdk_tail_messages <- function(session_id, directory = NULL, decisions = list(),
                                       metadata = list(), limit = 200L) {
  messages <- .get_claude_session_messages(session_id, directory = directory)
  converted <- .claude_msgs_to_thread(messages, decisions = decisions, metadata = metadata)
  utils::tail(converted, limit)
}

.history_fallback_limit <- function() {
  limit <- suppressWarnings(as.integer(
    getOption("shinyAssistantUI.history_fallback_messages", 200L)
  )[[1L]])
  if (is.na(limit) || limit < 1L) limit <- 200L
  min(limit, 1000L)
}

.history_sdk_max_wait <- function() {
  value <- suppressWarnings(as.numeric(getOption(
    "shinyAssistantUI.history_sdk_max_wait", 180
  ))[[1L]])
  if (!is.finite(value) || value <= 0) value <- 180
  value
}

# Background SDK parses, keyed by caller key. "pending" while the worker runs;
# then the result once ("ready"), or "failed" (kept for `retry_secs`, so a
# failing parse is not restarted on every retry). `on_ready()` (optional) is
# called once when the worker ends, so a caller can ask again then instead of
# polling; callers without it ask again on their own retry schedule.
.history_sdk_jobs <- new.env(parent = emptyenv())

.history_sdk_request <- function(key, session_id, directory = NULL, decisions = list(),
                                 metadata = list(), limit = .history_fallback_limit(),
                                 retry_secs = 30, on_ready = NULL) {
  job <- get0(key, envir = .history_sdk_jobs, inherits = FALSE)
  now <- as.numeric(Sys.time())
  if (is.environment(job)) {
    if (identical(job$state, "running")) {
      if (is.function(on_ready)) job$waiters <- c(job$waiters, list(on_ready))
      return(list(state = "pending"))
    }
    if (identical(job$state, "ready")) {
      rm(list = key, envir = .history_sdk_jobs)
      return(list(state = "ready", messages = job$value))
    }
    if (identical(job$state, "failed") && now - job$at < retry_secs) {
      return(list(state = "failed", error = job$error))
    }
    rm(list = key, envir = .history_sdk_jobs)
  }
  job <- new.env(parent = emptyenv())
  job$state <- "running"
  job$at <- now
  job$waiters <- if (is.function(on_ready)) list(on_ready) else list()
  assign(key, job, envir = .history_sdk_jobs)
  job$cancel <- .aui_worker_run(
    ".history_sdk_tail_messages",
    list(session_id = session_id, directory = directory, decisions = decisions,
         metadata = metadata, limit = limit),
    on_done = function(result) {
      if (isTRUE(result$ok)) {
        job$state <- "ready"
        job$value <- result$value
      } else {
        job$state <- "failed"
        job$error <- if (isTRUE(result$timeout)) "timed out" else result$error %||% "failed"
      }
      job$at <- as.numeric(Sys.time())
      # A result nobody collects (the request was superseded) is not kept.
      later::later(function() {
        if (identical(get0(key, envir = .history_sdk_jobs, inherits = FALSE), job) &&
            !identical(job$state, "running")) rm(list = key, envir = .history_sdk_jobs)
      }, max(60, retry_secs))
      waiters <- job$waiters
      job$waiters <- list()
      for (waiter in waiters) tryCatch(waiter(), error = function(error) NULL)
      invisible(NULL)
    },
    timeout = .history_sdk_max_wait()
  )
  list(state = "pending")
}

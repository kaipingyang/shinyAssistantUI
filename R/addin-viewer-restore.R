# RStudio addin — show the Background Job's page again after the IDE reloads.
#
# Plan 201 (OPT-040). Reloading the IDE browser page (or Workbench refreshing its
# credentials) can leave the Viewer pane at about:blank while the Job keeps running;
# reopening from the Addins menu (one more rstudioapi::viewer() call) brings it back.
# The page reports when it goes away because the IDE page itself is unloading
# (`<input_id>_page_unload` = list(reason = "ide_unload")). If no page connects again
# within `grace` seconds, the Job calls viewer() once. A page closed for any other
# reason (the user cleared the Viewer or showed something else) is never taken back;
# only a hint is printed to the Job output.

.addin_viewer_restore_hint <- paste(
  "[ADDIN] The addin page was closed; the Background Job keeps running.",
  "Reopen it from the Addins menu to show it again."
)

# Same URL form the main session uses when it first shows the page.
.addin_open_in_viewer <- function(url) {
  rstudioapi::viewer(tryCatch(
    rstudioapi::translateLocalUrl(url, absolute = TRUE), error = function(e) url
  ))
  invisible(NULL)
}

# A Background Job cannot drive the IDE Viewer: inside a job rstudioapi::isAvailable()
# is FALSE and viewer() falls back to the system browser (checked in a real RStudio,
# 2026-12-06). So the Job only asks, through a file next to its lifecycle log, and
# the main session (which opened the page in the first place) shows it again.
.viewer_restore_request_path <- function(log_path) {
  if (!is.character(log_path) || length(log_path) != 1L || is.na(log_path) || !nzchar(log_path))
    return(NULL)
  paste0(log_path, ".viewer-request")
}

# Job side. Atomic: the watcher never reads a half-written file.
.viewer_restore_request <- function(path) {
  if (is.null(path)) stop("no request path", call. = FALSE)
  tmp <- paste0(path, ".tmp")
  writeLines(format(Sys.time(), "%Y-%m-%dT%H:%M:%OS3%z"), tmp)
  if (!file.rename(tmp, path)) {
    unlink(tmp, force = TRUE)
    stop("could not write the viewer request", call. = FALSE)
  }
  invisible(TRUE)
}

# Main session: one watcher per Job (keyed by its request file). It checks every
# `interval` seconds (a file test; later callbacks only run while the console is
# idle, so it never interrupts code the user is running) and stops when the Job no
# longer answers. `alive` is checked every `alive_every` ticks.
.viewer_restore_watchers <- new.env(parent = emptyenv())

.watch_viewer_restore <- function(request_path, url, show, alive,
                                  interval = 2, alive_every = 10,
                                  schedule = function(callback, delay) later::later(callback, delay = delay)) {
  if (is.null(request_path) || !is.function(show) || !is.function(alive)) return(invisible(FALSE))
  key <- request_path
  existing <- .viewer_restore_watchers[[key]]
  if (is.environment(existing)) {          # reopened from the Addins menu: same Job
    existing$url <- url
    existing$show <- show
    return(invisible(FALSE))
  }
  state <- new.env(parent = emptyenv())
  state$url <- url; state$show <- show; state$tick <- 0L; state$failures <- 0L
  assign(key, state, envir = .viewer_restore_watchers)
  stop_watch <- function() {
    if (identical(.viewer_restore_watchers[[key]], state)) rm(list = key, envir = .viewer_restore_watchers)
    unlink(request_path, force = TRUE)
    invisible(NULL)
  }
  tick <- function() {
    if (!identical(.viewer_restore_watchers[[key]], state)) return(invisible(NULL))
    state$tick <- state$tick + 1L
    if (file.exists(request_path)) {
      unlink(request_path, force = TRUE)
      tryCatch(state$show(state$url), error = function(e) NULL)
    }
    if (state$tick %% alive_every == 0L) {
      ok <- isTRUE(tryCatch(alive(), error = function(e) FALSE))
      state$failures <- if (ok) 0L else state$failures + 1L
      if (state$failures >= 2L) return(stop_watch())  # the Job has ended (Quit, crash)
    }
    schedule(tick, interval)
    invisible(NULL)
  }
  schedule(tick, interval)
  invisible(TRUE)
}

.new_viewer_restore <- function(reopen, notify = message, emit = NULL,
                                schedule = function(callback, delay) {
                                  timer <- later::later(callback, delay = delay)
                                  function() .cancel_later_timer(timer)
                                },
                                grace = 20, now = function() as.numeric(Sys.time())) {
  state <- new.env(parent = emptyenv())
  state$open <- 0L
  state$started_at <- list()
  state$cancel <- NULL
  state$disabled <- FALSE

  record <- function(phase, duration_ms = 0, unload = "none") {
    if (!is.function(emit)) return(invisible(NULL))
    tryCatch(emit("page_session", list(
      phase = phase, openSessions = state$open,
      durationMs = max(0, round(duration_ms)), unload = unload
    )), error = function(e) NULL)
    invisible(NULL)
  }
  say <- function(text) tryCatch(notify(text), error = function(e) NULL)
  cancel_pending <- function() {
    cancel <- state$cancel
    state$cancel <- NULL
    if (is.function(cancel)) tryCatch(cancel(), error = function(e) NULL)
    invisible(NULL)
  }

  session_started <- function() {
    cancel_pending()
    state$open <- state$open + 1L
    state$started_at[[length(state$started_at) + 1L]] <- now()
    record("start")
  }

  session_ended <- function(reason = NULL) {
    if (state$open < 1L) return(invisible(NULL))  # unmatched end: nothing was open
    started <- if (length(state$started_at)) state$started_at[[1L]] else now()
    if (length(state$started_at)) state$started_at[[1L]] <- NULL
    state$open <- max(0L, state$open - 1L)
    ide_unload <- identical(reason, "ide_unload")
    record("end", (now() - started) * 1000, if (ide_unload) "ide_unload" else "none")
    if (state$open > 0L || state$disabled) return(invisible(NULL))
    if (!ide_unload) {
      say(.addin_viewer_restore_hint)
      return(invisible(NULL))
    }
    cancel_pending()
    state$cancel <- schedule(function() {
      state$cancel <- NULL
      if (state$disabled || state$open > 0L) return(invisible(NULL))
      ok <- tryCatch({ reopen(); TRUE }, error = function(e) FALSE)
      if (ok) {
        record("restore")
        say("[ADDIN] The IDE reloaded without the addin page; showing it in the Viewer again.")
      } else {
        say(.addin_viewer_restore_hint)
      }
      invisible(NULL)
    }, grace)
    invisible(NULL)
  }

  disable <- function() {
    state$disabled <- TRUE
    cancel_pending()
  }

  list(
    session_started = session_started,
    session_ended = session_ended,
    disable = disable,
    snapshot = function() list(open_sessions = state$open, pending = is.function(state$cancel),
                               disabled = state$disabled)
  )
}

# Per Shiny session: count the page and read why it went away.
.bind_viewer_restore <- function(restore, session, input_id) {
  input_name <- paste0(as.character(input_id)[[1L]], "_page_unload")
  restore$session_started()
  session$onSessionEnded(function() {
    msg <- tryCatch(shiny::isolate(session$input[[input_name]]), error = function(e) NULL)
    reason <- if (is.list(msg) && is.character(msg$reason) && length(msg$reason) == 1L)
      msg$reason else NULL
    restore$session_ended(reason)
  })
  list(version = 1L)
}

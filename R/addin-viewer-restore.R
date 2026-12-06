# RStudio addin — show the Background Job's page again when the Viewer loses it.
#
# Plan 201 (OPT-040). Reloading the IDE page, or Workbench re-initialising the
# Viewer without reloading the IDE (seen 2026-12-06: Viewer frame at about:blank,
# page left with no IDE unload), leaves the Viewer blank while the Job keeps
# running; reopening from the Addins menu (one more viewer() call) brings it back.
# When the last page goes away for any reason other than Quit and no page connects
# again within `grace` seconds, the Job asks the main session (see below) to show
# it again, once per departure. The main session does not take the Viewer back
# when, after the page left, it gave the Viewer to something else (a widget, an
# app). The page still reports an IDE unload (`<input_id>_page_unload`) for
# diagnostics. Closing the addin page by hand also brings it back: use Quit.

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

# Job side. Atomic: the watcher never reads a half-written file. `left_at` (epoch
# seconds) is when the last page went away.
.viewer_restore_request <- function(path, left_at = as.numeric(Sys.time())) {
  if (is.null(path)) stop("no request path", call. = FALSE)
  tmp <- paste0(path, ".tmp")
  writeLines(sprintf("left_at=%.3f", as.numeric(left_at)[[1L]]), tmp)
  if (!file.rename(tmp, path)) {
    unlink(tmp, force = TRUE)
    stop("could not write the viewer request", call. = FALSE)
  }
  invisible(TRUE)
}

# Read `left_at` back; an unreadable request counts from the file's time.
.viewer_restore_request_left_at <- function(path) {
  line <- tryCatch(readLines(path, n = 1L, warn = FALSE), error = function(e) character())
  value <- if (length(line)) suppressWarnings(as.numeric(sub("^left_at=", "", line[[1L]]))) else NA_real_
  if (length(value) != 1L || !is.finite(value))
    value <- tryCatch(as.numeric(file.info(path)$mtime), error = function(e) NA_real_)
  if (!is.finite(value)) value <- -Inf
  value
}

# ── Main session: who had the Viewer last ──────────────────────────────────────
# getOption("viewer") is what rstudioapi::viewer(), htmlwidgets and Shiny's pane
# viewer call. A wrapper (installed once, original kept) notes when the Viewer was
# given to something other than the addin. The addin's own calls run inside
# .viewer_restore_own(). Noting never affects the user's call.
.viewer_restore_seen <- new.env(parent = emptyenv())
.viewer_restore_seen$foreign_at <- -Inf
.viewer_restore_seen$own <- 0L

.viewer_restore_note <- function(own = .viewer_restore_seen$own > 0L, at = as.numeric(Sys.time())) {
  if (!isTRUE(own)) .viewer_restore_seen$foreign_at <- at
  invisible(NULL)
}

.viewer_restore_own <- function(fn) {
  .viewer_restore_seen$own <- .viewer_restore_seen$own + 1L
  on.exit(.viewer_restore_seen$own <- max(0L, .viewer_restore_seen$own - 1L), add = TRUE)
  fn()
}

.install_viewer_tracker <- function(get_option = getOption, set_option = options) {
  original <- get_option("viewer")
  if (!is.function(original)) return(invisible(FALSE))   # not RStudio: nothing to track
  if (isTRUE(attr(original, "shinyAssistantUI_viewer_tracker"))) return(invisible(FALSE))
  wrapper <- function(url, height = NULL) {
    tryCatch(.viewer_restore_note(), error = function(e) NULL)
    original(url, height = height)
  }
  attr(wrapper, "shinyAssistantUI_viewer_tracker") <- TRUE
  attr(wrapper, "shinyAssistantUI_viewer_original") <- original
  set_option(viewer = wrapper)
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
      left_at <- .viewer_restore_request_left_at(request_path)
      unlink(request_path, force = TRUE)
      # The Viewer went to something else after the page left: leave it there.
      if (!(.viewer_restore_seen$foreign_at >= left_at))
        tryCatch(.viewer_restore_own(function() state$show(state$url)), error = function(e) NULL)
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
    left_at <- now()
    cancel_pending()
    state$cancel <- schedule(function() {
      state$cancel <- NULL
      if (state$disabled || state$open > 0L) return(invisible(NULL))
      ok <- tryCatch({ .call_reopen(reopen, left_at); TRUE }, error = function(e) FALSE)
      if (ok) {
        record("restore")
        say(paste("[ADDIN] The addin page went away; asking RStudio to show it in the Viewer again.",
                  "Use Quit addin to close it for good."))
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

# `reopen` may take the departure time (Job side) or nothing (older callers, tests).
.call_reopen <- function(reopen, left_at) {
  if ("left_at" %in% names(formals(reopen)) || "..." %in% names(formals(reopen))) reopen(left_at = left_at)
  else reopen()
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

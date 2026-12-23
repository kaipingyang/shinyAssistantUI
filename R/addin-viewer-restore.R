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

# 0.5.8.9002: the main session's answer when it did not show the page because the
# Viewer had something else (`reason`: other_content / other_addin). The Job reads
# it before its next retry and stops asking. Atomic like the request.
.viewer_restore_skip_path <- function(request_path) paste0(request_path, ".skipped")

.viewer_restore_write_skip <- function(request_path, reason) {
  if (is.null(request_path)) return(invisible(FALSE))
  path <- .viewer_restore_skip_path(request_path)
  tmp <- paste0(path, ".tmp")
  ok <- tryCatch({
    writeLines(sprintf("reason=%s", reason), tmp)
    file.rename(tmp, path)
  }, error = function(e) FALSE, warning = function(w) FALSE)
  if (!isTRUE(ok)) unlink(tmp, force = TRUE)
  invisible(isTRUE(ok))
}

# Job side: the skip reason (read once, then removed), or NULL.
.viewer_restore_read_skip <- function(request_path) {
  if (is.null(request_path)) return(NULL)
  path <- .viewer_restore_skip_path(request_path)
  if (!file.exists(path)) return(NULL)
  line <- tryCatch(readLines(path, n = 1L, warn = FALSE), error = function(e) character())
  unlink(path, force = TRUE)
  reason <- if (length(line)) sub("^reason=", "", line[[1L]]) else ""
  if (reason %in% c("other_content", "other_addin")) reason else "other_content"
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
# When the addin last showed its own page (set by .viewer_restore_own()).
.viewer_restore_seen$own_at <- -Inf

.viewer_restore_note <- function(own = .viewer_restore_seen$own > 0L, at = as.numeric(Sys.time())) {
  if (!isTRUE(own)) .viewer_restore_seen$foreign_at <- at
  invisible(NULL)
}

# Plan 204: every Viewer call made in a session where the tracker is installed,
# one line each in logs/viewer.log (latest ~500): UTC time, target host:port only
# (no path or query; "file" or "proxied" when there is no host:port), and whether
# it was the addin. This is how a Viewer pointing at an unknown port is traced.
.viewer_call_log_path <- function() {
  tryCatch(file.path(dirname(.aui_storage_path("logs")), "viewer.log"), error = function(e) NULL)
}

.viewer_call_target <- function(url) {
  url <- as.character(url %||% "")[1L]
  if (is.na(url) || !nzchar(url)) return("unknown")
  hit <- regmatches(url, regexec("^[A-Za-z][A-Za-z0-9+.-]*://([^/:?#]+)(:([0-9]+))?", url))[[1L]]
  if (length(hit)) {
    host <- gsub("[^A-Za-z0-9.-]", "", hit[[2L]])
    return(if (nzchar(hit[[4L]])) paste0(host, ":", hit[[4L]]) else host)
  }
  if (grepl("(^|/)p/[0-9a-f]+/", url)) return("proxied")
  "file"
}

# 0.5.8.9002: `kind` (open / restore / skipped) and `reason` describe the addin's
# own displays, which reach the IDE without the tracker (rstudioapi::viewer()).
.viewer_call_log <- function(url, own, path = .viewer_call_log_path(), keep = 500L,
                             kind = NULL, reason = NULL) {
  if (is.null(path)) return(invisible(FALSE))
  line <- sprintf("timestamp=%s target=%s caller=%s",
                  format(Sys.time(), "%Y-%m-%dT%H:%M:%OS3Z", tz = "UTC"),
                  .viewer_call_target(url), if (isTRUE(own)) "addin" else "other")
  clean <- function(x) gsub("[^A-Za-z0-9_.-]", "", as.character(x)[1L])
  if (is.character(kind) && length(kind) == 1L && nzchar(kind)) line <- paste0(line, " kind=", clean(kind))
  if (is.character(reason) && length(reason) == 1L && nzchar(reason)) line <- paste0(line, " reason=", clean(reason))
  tryCatch({
    suppressWarnings(dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE))
    cat(line, "\n", file = path, append = TRUE, sep = "")
    size <- file.info(path, extra_cols = FALSE)$size
    if (is.finite(size) && size > keep * 160) {
      lines <- readLines(path, warn = FALSE)
      if (length(lines) > keep) writeLines(utils::tail(lines, keep), path)
    }
  }, error = function(e) NULL, warning = function(w) NULL)
  invisible(TRUE)
}

# When each addin (keyed by its Job's request file) last showed its page. Two
# addins (e.g. Claude Code Chat and Kiro Chat) replace each other in the Viewer;
# one shown after another counts as "someone else" for the other (2026-12-08).
.viewer_restore_seen$shown <- list()

# `url` / `kind`: write the display to viewer.log when it did not go through the
# tracker wrapper (which logs it itself).
.viewer_restore_own <- function(fn, at = as.numeric(Sys.time()), owner = NULL, url = NULL, kind = NULL) {
  .viewer_restore_seen$own_at <- at
  if (is.character(owner) && length(owner) == 1L && !is.na(owner))
    .viewer_restore_seen$shown[[owner]] <- at
  .viewer_restore_seen$own <- .viewer_restore_seen$own + 1L
  logged_before <- isTRUE(.viewer_restore_seen$own_logged)
  .viewer_restore_seen$own_logged <- FALSE
  on.exit({
    .viewer_restore_seen$own <- max(0L, .viewer_restore_seen$own - 1L)
    if (!is.null(url) && !isTRUE(.viewer_restore_seen$own_logged))
      tryCatch(.viewer_call_log(url, TRUE, kind = kind), error = function(e) NULL)
    .viewer_restore_seen$own_logged <- logged_before
  }, add = TRUE)
  fn()
}

.install_viewer_tracker <- function(get_option = getOption, set_option = options) {
  original <- get_option("viewer")
  if (!is.function(original)) return(invisible(FALSE))   # not RStudio: nothing to track
  if (isTRUE(attr(original, "shinyAssistantUI_viewer_tracker"))) return(invisible(FALSE))
  wrapper <- function(url, height = NULL) {
    own <- .viewer_restore_seen$own > 0L
    tryCatch(.viewer_restore_note(own = own), error = function(e) NULL)
    tryCatch(.viewer_call_log(url, own), error = function(e) NULL)
    if (own) .viewer_restore_seen$own_logged <- TRUE
    original(url, height = height)
  }
  attr(wrapper, "shinyAssistantUI_viewer_tracker") <- TRUE
  attr(wrapper, "shinyAssistantUI_viewer_original") <- original
  set_option(viewer = wrapper)
  invisible(TRUE)
}

# TRUE when the Viewer went to something else after `owner`'s page left or after
# `owner` last showed it: non-addin content (widgets, apps) or another addin.
.viewer_restore_taken <- function(owner, left_at, seen = .viewer_restore_seen) {
  !is.null(.viewer_restore_taken_reason(owner, left_at, seen))
}

# Which one: "other_content", "other_addin", or NULL (the Viewer is free).
.viewer_restore_taken_reason <- function(owner, left_at, seen = .viewer_restore_seen) {
  shown <- seen$shown
  if (!is.list(shown)) shown <- list()
  mine <- shown[[owner]]
  if (!is.numeric(mine) || length(mine) != 1L) mine <- seen$own_at
  # Only addins whose Job is still watched (an ended Job no longer competes).
  live <- intersect(setdiff(names(shown), owner), ls(.viewer_restore_watchers, all.names = TRUE))
  others <- unlist(shown[live], use.names = FALSE)
  other_at <- if (length(others)) max(others) else -Inf
  later_than <- function(at) isTRUE(at >= left_at) || isTRUE(at > mine)
  if (later_than(seen$foreign_at)) return("other_content")
  if (later_than(other_at)) return("other_addin")
  NULL
}

# Main session: one watcher per Job (keyed by its request file). It checks every
# `interval` seconds (Plan 211: 1 s, was 2 s; a file test; later callbacks only run while the console is
# idle, so it never interrupts code the user is running) and stops when the Job no
# longer answers. `alive` is checked every `alive_every` ticks.
.viewer_restore_watchers <- new.env(parent = emptyenv())

.watch_viewer_restore <- function(request_path, url, show, alive,
                                  interval = 1, alive_every = 20,
                                  schedule = function(callback, delay) later::later(callback, delay = delay),
                                  watchdog = NULL) {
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
    if (is.list(watchdog) && is.function(watchdog$stop)) tryCatch(watchdog$stop(), error = function(e) NULL)
    if (identical(.viewer_restore_watchers[[key]], state)) rm(list = key, envir = .viewer_restore_watchers)
    .viewer_restore_seen$shown[[key]] <- NULL
    unlink(c(request_path, .viewer_restore_skip_path(request_path)), force = TRUE)
    invisible(NULL)
  }
  tick <- function() {
    if (!identical(.viewer_restore_watchers[[key]], state)) return(invisible(NULL))
    state$tick <- state$tick + 1L
    if (file.exists(request_path)) {
      left_at <- .viewer_restore_request_left_at(request_path)
      unlink(request_path, force = TRUE)
      # The Viewer went to something else after the page left, or since the addin
      # last showed it (a widget or app that pushed the page out): leave it there.
      reason <- .viewer_restore_taken_reason(key, left_at)
      if (is.null(reason)) {
        tryCatch(.viewer_restore_own(function() state$show(state$url), owner = key,
                                     url = state$url, kind = "restore"),
                 error = function(e) NULL)
      } else {
        # 0.5.8.9002: tell the Job, so it stops asking.
        .viewer_restore_write_skip(request_path, reason)
        tryCatch(.viewer_call_log(state$url, TRUE, kind = "skipped", reason = reason),
                 error = function(e) NULL)
      }
    }
    # 0.5.8.9039: the watchdog (R/addin-job-watchdog.R) notices a Job that stopped
    # answering; its own heavy checks run every 15 s.
    if (is.list(watchdog)) tryCatch(watchdog$tick(), error = function(e) NULL)
    if (state$tick %% alive_every == 0L) {
      # A Job whose process still runs but does not answer is busy, not ended: keep
      # watching (and skip the blocking identity probe) so its page can come back.
      stuck <- is.list(watchdog) && isTRUE(tryCatch(watchdog$unresponsive() && watchdog$running(),
                                                     error = function(e) FALSE))
      if (!stuck) {
        ok <- isTRUE(tryCatch(alive(), error = function(e) FALSE))
        state$failures <- if (ok) 0L else state$failures + 1L
        if (state$failures >= 2L) return(stop_watch())  # the Job has ended (Quit, crash)
      }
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
                                grace = 4, now = function() as.numeric(Sys.time()),
                                allow = function() TRUE, target_ttl = 30 * 60,
                                retry_delays = c(15, 30, 60),
                                retry_max = .viewer_restore_retry_max_secs(),
                                skipped = function() NULL,
                                log_event = function(event, ...) NULL,
                                heartbeat_secs = 0,
                                hidden_silent_secs = .viewer_restore_hidden_silent_secs(),
                                beacon_token = .diagnostics_hex_token(n = 16L)) {
  state <- new.env(parent = emptyenv())
  state$open <- 0L
  # 0.5.8.9039: open sessions by id: list(started, seen) (seen = start or last
  # page_ping). With the heartbeat on (`heartbeat_secs` > 0) only sessions seen
  # within 2 heartbeat periods count as open: a session whose page is gone but
  # whose end never arrived (a "ghost") no longer blocks the restore.
  state$sessions <- list()
  state$serial <- 0L
  state$silent_cancel <- NULL
  silent_secs <- if (is.numeric(heartbeat_secs) && length(heartbeat_secs) == 1L &&
                     is.finite(heartbeat_secs) && heartbeat_secs > 0) 2 * heartbeat_secs else 0
  # 0.5.8.9045: a page whose last page_state said hidden (another browser tab, a
  # hidden Viewer) has its timers throttled by the browser, down to one heartbeat a
  # minute, so it counts as open for longer since it was last heard from. A ghost
  # that sends nothing is still found, only later. 0.5.9.9010: max(3 heartbeats,
  # `hidden_silent_secs`, default 180 s; was max(2 heartbeats, 10 min)): a Viewer
  # torn down right after it went hidden stayed blank for 10 min (2026-12-23).
  hidden_secs <- if (silent_secs > 0) max(silent_secs, 3 * heartbeat_secs, hidden_silent_secs) else 0
  # 0.5.9.9010: sessions taken as gone (silent, or ended by the page's unload
  # beacon) whose Shiny session has not ended. They no longer count as open; one
  # that is heard from again comes back. Kept for the newest `gone_max` only.
  state$gone <- list()
  gone_max <- 32L
  state$cancel <- NULL
  state$disabled <- FALSE
  # Plan 211: the conversation the pages last showed, and when the restore asked
  # the main session for a new page (the first page after that reopens it).
  state$view <- NULL
  state$restore_at <- NULL
  # 0.5.8.9002: the current run of asks after the last page left:
  # list(left_at, first_at, attempt); NULL when nothing is being asked.
  state$run <- NULL

  # Plan 204: `visibility` and `idleMs` describe the page when it left (the last
  # page-state report: visible/hidden, ms since the user last did something);
  # "unknown" with idleMs 0 when the page never reported.
  # Plan 212: `network` is the page's last heartbeat report (.bind_network_watch);
  # zeros when there is none (start/restore rows, heartbeat off).
  record <- function(phase, duration_ms = 0, unload = "none", visibility = "unknown", idle_ms = 0,
                     network = NULL) {
    if (!is.function(emit)) return(invisible(NULL))
    if (!visibility %in% c("visible", "hidden")) visibility <- "unknown"
    idle_ms <- suppressWarnings(as.numeric(idle_ms))
    if (length(idle_ms) != 1L || is.na(idle_ms) || !is.finite(idle_ms) || idle_ms < 0) idle_ms <- 0
    net <- .network_empty_stats()
    if (is.list(network)) for (name in names(net)) net[[name]] <- .network_ms(network[[name]])
    tryCatch(emit("page_session", c(list(
      phase = phase, openSessions = state$open,
      durationMs = max(0, round(duration_ms)), unload = unload,
      visibility = visibility, idleMs = min(2^53 - 1, round(idle_ms))
    ), net)), error = function(e) NULL)
    invisible(NULL)
  }
  say <- function(text) tryCatch(notify(text), error = function(e) NULL)
  # Job-pane lines with the UTC time, e.g. "[ADDIN] 14:48:32 Asked RStudio ...".
  say_at <- function(text) say(sprintf("[ADDIN] %s %s", .viewer_restore_clock(now()), text))
  log_ev <- function(event, ...) tryCatch(log_event(event, ...), error = function(e) NULL)
  next_delay <- function(attempt) retry_delays[[min(attempt, length(retry_delays))]]
  cancel_pending <- function() {
    cancel <- state$cancel
    state$cancel <- NULL
    if (is.function(cancel)) tryCatch(cancel(), error = function(e) NULL)
    invisible(NULL)
  }
  limit_of <- function(x) if (isTRUE(x$hidden)) hidden_secs else silent_secs
  live_count <- function() {
    if (silent_secs <= 0) return(length(state$sessions))
    t <- now()
    sum(vapply(state$sessions, function(x) t - x$seen <= limit_of(x), logical(1)))
  }
  remember_gone <- function(id, entry) {
    state$gone[[id]] <- entry
    if (length(state$gone) > gone_max) state$gone <- utils::tail(state$gone, gone_max)
    invisible(NULL)
  }
  # 0.5.9.9010: sessions past their silent limit leave the open count (the Job log
  # showed open_sessions climbing 1 -> 6 with ghosts); logged as page_end silent.
  prune_silent <- function() {
    if (silent_secs <= 0 || !length(state$sessions)) return(invisible(NULL))
    t <- now()
    for (id in names(state$sessions)) {
      x <- state$sessions[[id]]
      if (t - x$seen <= limit_of(x)) next
      state$sessions[[id]] <- NULL
      state$open <- length(state$sessions)
      remember_gone(id, x)
      record("end", (t - x$started) * 1000, "none", visibility = if (isTRUE(x$hidden)) "hidden" else "visible")
      log_ev("page_end", open_sessions = state$open, reason = "silent",
             duration_ms = max(0, round((t - x$started) * 1000)))
    }
    invisible(NULL)
  }
  # A gone session heard from again (it was only throttled) counts as open again.
  known <- function(id) {
    if (!is.character(id) || length(id) != 1L || is.na(id)) return(FALSE)
    if (!is.null(state$sessions[[id]])) return(TRUE)
    entry <- state$gone[[id]]
    if (is.null(entry)) return(FALSE)
    state$gone[[id]] <- NULL
    state$sessions[[id]] <- entry
    state$open <- length(state$sessions)
    log_ev("page_start", open_sessions = state$open, reason = "heard_again")
    TRUE
  }
  # One pending check at a time, re-armed by each start, ping or page_state (not a
  # repeating timer): it fires when the first page still counted would fall silent
  # (2 heartbeat periods, or the longer limit of a hidden page), drops the pages
  # that did, and restores when none is left.
  arm_silent_check <- function() {
    if (silent_secs <= 0) return(invisible(NULL))
    cancel <- state$silent_cancel
    state$silent_cancel <- NULL
    if (is.function(cancel)) tryCatch(cancel(), error = function(e) NULL)
    if (!length(state$sessions)) return(invisible(NULL))
    t <- now()
    # 0.5.9.9010: when the first session would fall silent (was the last), so a
    # ghost leaves the open count while another page keeps pinging.
    due <- max(min(vapply(state$sessions, function(x) x$seen + limit_of(x) - t, numeric(1))), 0)
    state$silent_cancel <- schedule(function() {
      state$silent_cancel <- NULL
      if (state$disabled || is.list(state$run) || !length(state$sessions)) return(invisible(NULL))
      prune_silent()
      if (live_count() == 0L) depart("silent") else arm_silent_check()
      invisible(NULL)
    }, due + 1)
    invisible(NULL)
  }

  # Returns the conversation to reopen when this page is the one the restore
  # brought back (within `target_ttl` seconds), else NULL.
  session_started <- function(id = NULL) {
    cancel_pending()
    run <- state$run
    state$run <- NULL
    if (is.list(run) && run$attempt > 0) {
      away <- now() - run$left_at
      say_at(sprintf("The addin page is back after %s (try %d).", .viewer_restore_duration(away), run$attempt))
      log_ev("viewer_restore_back", attempt = run$attempt, duration_ms = max(0, round(away * 1000)))
    }
    target <- NULL
    if (is.numeric(state$restore_at) && !state$disabled &&
        now() - state$restore_at <= target_ttl && is.list(state$view)) target <- state$view
    state$restore_at <- NULL
    state$serial <- state$serial + 1L
    if (!is.character(id) || length(id) != 1L || is.na(id) || !nzchar(id)) id <- paste0("s", state$serial)
    state$sessions[[id]] <- list(started = now(), seen = now(), hidden = FALSE)
    state$open <- length(state$sessions)
    record("start")
    log_ev("page_start", open_sessions = state$open)
    arm_silent_check()
    target
  }

  # 0.5.8.9045: a page taken for silent that is heard from again is still there:
  # stop asking (logged), so the run does not hang. Before, ask() returned quietly
  # when it found the page live, the run stayed set, no later ask was planned and
  # no new departure could start (Job log 2026-12-15 10:59, 11:26, 11:44: try 1 and
  # 2, then nothing). A request already written stays: the next page still gets
  # the restore target.
  heard_from <- function(id) {
    state$sessions[[id]]$seen <- now()
    if (is.list(state$run) && live_count() > 0L) {
      stop_run("page_alive", "The addin page answered again. Stopped asking.")
    }
    arm_silent_check()
    invisible(NULL)
  }

  note_ping <- function(id) {
    if (!known(id)) return(invisible(NULL))
    heard_from(id)
  }

  # 0.5.8.9045: the page's visibility (from `<id>_page_state`). A report also
  # shows the page is there.
  note_state <- function(id, visibility) {
    if (!is.character(visibility) || length(visibility) != 1L || is.na(visibility) ||
        !visibility %in% c("visible", "hidden")) return(invisible(NULL))
    if (!known(id)) return(invisible(NULL))
    state$sessions[[id]]$hidden <- identical(visibility, "hidden")
    heard_from(id)
  }

  # `at` (epoch seconds) lets the page pick the newer of this target and the one it
  # saved itself before a reload (0.5.8.9045).
  note_view <- function(view) {
    view <- .viewer_restore_clean_view(view)
    if (is.list(view)) view$at <- now()
    state$view <- view
    invisible(NULL)
  }

  # `via` "beacon": the page's unload beacon (0.5.9.9010) ended the session before
  # Shiny did; the later Shiny end of the same id is then ignored.
  session_ended <- function(reason = NULL, page_state = NULL, network = NULL, id = NULL, via = NULL) {
    if (is.character(id) && length(id) == 1L && !is.na(id) && is.null(state$sessions[[id]])) {
      state$gone[[id]] <- NULL     # already counted as gone (silent or beacon)
      return(invisible(NULL))
    }
    if (!length(state$sessions)) return(invisible(NULL))  # unmatched end: nothing was open
    if (!is.character(id) || length(id) != 1L || is.na(id)) id <- names(state$sessions)[[1L]]
    entry <- state$sessions[[id]]
    started <- entry$started
    state$sessions[[id]] <- NULL
    state$open <- length(state$sessions)
    beacon <- identical(via, "beacon")
    if (beacon) remember_gone(id, entry)
    ide_unload <- identical(reason, "ide_unload")
    visibility <- if (is.list(page_state)) page_state$visibility %||% "unknown" else "unknown"
    idle_ms <- if (is.list(page_state) && is.numeric(page_state$last_activity_at))
      (now() - page_state$last_activity_at) * 1000 else 0
    record("end", (now() - started) * 1000, if (ide_unload) "ide_unload" else "none",
           visibility = visibility, idle_ms = idle_ms, network = network)
    end_reason <- if (ide_unload) "ide_unload" else "none"
    if (beacon) end_reason <- paste0("beacon_", if (ide_unload) "ide_unload" else "page_hide")
    log_ev("page_end", open_sessions = state$open, reason = end_reason,
           duration_ms = max(0, round((now() - started) * 1000)))
    prune_silent()
    if (live_count() > 0L || state$disabled) return(invisible(NULL))
    depart("last_page")
  }

  # The last page with a heartbeat went away (`reason` last_page), or every page
  # still counted fell silent (`silent`): show the page again after `grace`.
  depart <- function(reason) {
    if (is.list(state$run)) return(invisible(NULL))
    cancel_pending()
    tryCatch(skipped(), error = function(e) NULL)   # drop a receipt left from an earlier run
    state$run <- list(left_at = now(), first_at = NA_real_, attempt = 0)
    say_at(sprintf("The addin page went away. Showing it again in %s. Use Quit addin to close it for good.",
                   .viewer_restore_duration(grace)))
    log_ev("page_left", next_secs = grace, reason = reason, open_sessions = state$open)
    state$cancel <- schedule(ask, grace)
    invisible(NULL)
  }

  stop_run <- function(reason, text = NULL) {
    run <- state$run
    state$run <- NULL
    cancel_pending()
    if (!is.null(text)) say_at(text)
    log_ev("viewer_restore_stop", attempt = if (is.list(run)) run$attempt else 0, reason = reason)
    invisible(NULL)
  }

  # One ask: write the request (the main session shows the page) and plan the next
  # ask in case the page does not come back.
  ask <- function() {
    state$cancel <- NULL
    run <- state$run
    if (!is.list(run) || state$disabled) return(invisible(NULL))
    if (live_count() > 0L) return(stop_run("page_alive", "The addin page answered again. Stopped asking."))
    if (run$attempt == 0) {
      # Plan 210: the package was reinstalled and this Job cannot render its page.
      if (!isTRUE(tryCatch(allow(), error = function(e) TRUE))) {
        say(paste("[ADDIN] shinyAssistantUI was reinstalled while the addin ran, so its page",
                  "is not shown again. Stop this job and reopen the addin from the Addins menu."))
        return(stop_run("reinstalled"))
      }
    } else {
      reason <- tryCatch(skipped(), error = function(e) NULL)
      if (is.character(reason)) {
        what <- if (identical(reason, "other_addin")) "another addin" else "other content"
        return(stop_run(reason, sprintf("Stopped asking: the Viewer is showing %s.", what)))
      }
      if (is.numeric(retry_max) && retry_max > 0 && now() - run$first_at >= retry_max) {
        return(stop_run("time_limit", sprintf("Stopped asking after %s. Reopen it from the Addins menu.",
                                              .viewer_restore_duration(retry_max))))
      }
    }
    ok <- tryCatch({ .call_reopen(reopen, run$left_at); TRUE }, error = function(e) FALSE)
    if (!ok) {
      say(.addin_viewer_restore_hint)
      return(stop_run("failed"))
    }
    run$attempt <- run$attempt + 1
    if (run$attempt == 1) run$first_at <- now()
    state$run <- run
    state$restore_at <- now()
    record("restore")
    delay <- next_delay(run$attempt)
    if (run$attempt == 1) {
      say_at(sprintf("Asked RStudio to show the addin (try 1). Next try in %d s if it does not come back.",
                     as.integer(round(delay))))
    } else {
      say_at(sprintf("Not back yet. Asked again (try %d). Next try in %d s.", as.integer(run$attempt),
                     as.integer(round(delay))))
    }
    log_ev("viewer_restore_request", attempt = run$attempt, next_secs = delay)
    state$cancel <- schedule(ask, delay)
    invisible(NULL)
  }

  disable <- function() {
    state$disabled <- TRUE
    cancel <- state$silent_cancel
    state$silent_cancel <- NULL
    if (is.function(cancel)) tryCatch(cancel(), error = function(e) NULL)
    if (is.list(state$run)) stop_run("quit", "Stopped asking: the addin was closed with Quit.")
    cancel_pending()
  }

  # LOCAL-010: the next page is the one the restore brought back (its boot screen
  # says "Restoring your conversation…"). Same conditions as session_started().
  restore_pending <- function() {
    is.numeric(state$restore_at) && !state$disabled && now() - state$restore_at <= target_ttl
  }

  list(
    session_started = session_started,
    session_ended = session_ended,
    note_ping = note_ping,
    note_state = note_state,
    note_view = note_view,
    restore_pending = restore_pending,
    # 0.5.9.9010: the per-process secret the page's unload beacon carries (NULL:
    # no beacon). Never logged.
    beacon_token = function() beacon_token,
    disable = disable,
    snapshot = function() list(open_sessions = state$open, live_sessions = live_count(),
                               pending = is.function(state$cancel),
                               disabled = state$disabled,
                               attempt = if (is.list(state$run)) state$run$attempt else 0)
  )
}

# `reopen` may take the departure time (Job side) or nothing (older callers, tests).
.call_reopen <- function(reopen, left_at) {
  if ("left_at" %in% names(formals(reopen)) || "..." %in% names(formals(reopen))) reopen(left_at = left_at)
  else reopen()
}

# 0.5.9.9010: the page's unload beacon. When the Viewer frame is torn down after
# the WebSocket already dropped, `<id>_page_unload` cannot arrive and the Workbench
# proxy may keep the server side of the socket open, so the Job never sees the
# session end (2026-12-23). On pagehide the page posts {token, reason} with
# navigator.sendBeacon to a URL of its own Shiny session (session$registerDataObj:
# session-scoped, served by the Job's app only, gone with the session, any HTTP
# method). Only a POST of at most `max_bytes` carrying this process's token counts;
# it ends that session once, exactly like the page's own unload report.
.viewer_restore_beacon_max_bytes <- 1024L

.viewer_restore_beacon_filter <- function(token, on_beacon, max_bytes = .viewer_restore_beacon_max_bytes) {
  answer <- function(status) shiny::httpResponse(status, "text/plain", "",
                                                 headers = list(`Cache-Control` = "no-store"))
  function(data, req) {
    if (!identical(req$REQUEST_METHOD, "POST")) return(answer(405L))
    size <- suppressWarnings(as.numeric(req$CONTENT_LENGTH %||% NA))
    if (length(size) == 1L && is.finite(size) && size > max_bytes) return(answer(413L))
    input <- req$rook.input
    body <- if (!is.null(input)) tryCatch(input$read(max_bytes + 1L), error = function(e) raw()) else raw()
    if (!is.raw(body) || length(body) > max_bytes) return(answer(413L))
    msg <- tryCatch(jsonlite::parse_json(rawToChar(body)), error = function(e) NULL)
    sent <- if (is.list(msg)) msg$token else NULL
    if (!is.character(token) || length(token) != 1L || !nzchar(token) ||
        !is.character(sent) || length(sent) != 1L || !.viewer_restore_same_secret(sent, token))
      return(answer(403L))
    reason <- if (identical(msg$reason, "ide_unload")) "ide_unload" else "page_hide"
    tryCatch(on_beacon(reason), error = function(e) NULL)
    answer(204L)
  }
}

# Compares every character, so the time taken does not tell how much matched.
.viewer_restore_same_secret <- function(a, b) {
  if (is.na(a) || is.na(b) || nchar(a, "bytes") != nchar(b, "bytes")) return(FALSE)
  x <- as.integer(charToRaw(a)); y <- as.integer(charToRaw(b))
  sum(bitwXor(x, y)) == 0L
}

# Per Shiny session: count the page and read why it went away.
# `register(name, filter)` returns the URL of a session-scoped HTTP endpoint (the
# beacon); NULL or an error leaves the page without one.
.bind_viewer_restore <- function(restore, session, input_id, now = function() as.numeric(Sys.time()),
                                 network = NULL,
                                 register = function(name, filter) session$registerDataObj(name, NULL, filter)) {
  input_name <- paste0(as.character(input_id)[[1L]], "_page_unload")
  # Plan 204: `<id>_page_state` = list(visibility, lastActivityAgoMs), sent by the
  # page when its visibility changes and (throttled) after user activity.
  state_name <- paste0(as.character(input_id)[[1L]], "_page_state")
  page_state <- new.env(parent = emptyenv())
  page_state$value <- NULL
  sid <- paste0("p", as.character(session$token %||% "")[[1L]], "-", format(now(), nsmall = 3))
  shiny::observeEvent(session$input[[state_name]], {
    msg <- session$input[[state_name]]
    if (!is.list(msg)) return(invisible(NULL))
    visibility <- if (is.character(msg$visibility) && length(msg$visibility) == 1L &&
                      msg$visibility %in% c("visible", "hidden")) msg$visibility else "unknown"
    ago <- suppressWarnings(as.numeric(msg$lastActivityAgoMs))
    if (length(ago) != 1L || is.na(ago) || !is.finite(ago) || ago < 0) ago <- 0
    page_state$value <- list(visibility = visibility, last_activity_at = now() - ago / 1000)
    if (is.function(restore$note_state)) restore$note_state(sid, visibility)
    invisible(NULL)
  }, ignoreNULL = TRUE, ignoreInit = FALSE)
  # Plan 211: `<id>_page_view` = list(threadId, project, draft), sent when the page
  # switches conversation and (debounced) while a draft is typed.
  view_name <- paste0(as.character(input_id)[[1L]], "_page_view")
  shiny::observeEvent(session$input[[view_name]], {
    if (is.function(restore$note_view)) restore$note_view(session$input[[view_name]])
    invisible(NULL)
  }, ignoreNULL = TRUE, ignoreInit = FALSE)
  # 0.5.8.9039: the page's heartbeat keeps this session counted as open.
  ping_name <- paste0(as.character(input_id)[[1L]], "_page_ping")
  shiny::observeEvent(session$input[[ping_name]], {
    if (is.function(restore$note_ping)) restore$note_ping(sid)
    invisible(NULL)
  }, ignoreNULL = TRUE, ignoreInit = FALSE)
  target <- .call_compatible_callback(restore$session_started, list(id = sid))
  # One beacon per session; the Shiny end that may follow is ignored by the
  # restorer unless the page was heard from again in between.
  beacon_seen <- FALSE
  end_session <- function(reason, via = NULL) {
    if (!is.null(via)) {
      if (beacon_seen) return(invisible(NULL))
      beacon_seen <<- TRUE
    }
    # Plan 212: the page's last network report, read when the page goes away.
    net <- if (is.function(network)) tryCatch(network(), error = function(e) NULL) else NULL
    args <- names(formals(restore$session_ended))
    if (!is.null(via) && "via" %in% args) {
      restore$session_ended(reason, page_state$value, net, id = sid, via = via)
    } else if ("id" %in% args) {
      restore$session_ended(reason, page_state$value, net, id = sid)
    } else restore$session_ended(reason, page_state$value, net)
    invisible(NULL)
  }
  session$onSessionEnded(function() {
    msg <- tryCatch(shiny::isolate(session$input[[input_name]]), error = function(e) NULL)
    reason <- if (is.list(msg) && is.character(msg$reason) && length(msg$reason) == 1L)
      msg$reason else NULL
    end_session(reason)
  })
  out <- list(version = 1L)
  # `now` (epoch seconds) lets the page compare the target's `at` with its own clock.
  if (is.list(target) && is.character(target$threadId)) out <- c(out, list(restore = target, now = now()))
  token <- if (is.function(restore$beacon_token)) tryCatch(restore$beacon_token(), error = function(e) NULL)
  if (is.character(token) && length(token) == 1L && !is.na(token) && nzchar(token) && is.function(register)) {
    filter <- .viewer_restore_beacon_filter(token, function(reason) {
      end_session(if (identical(reason, "ide_unload")) "ide_unload" else NULL, via = "beacon")
    })
    url <- tryCatch(register("aui_page_beacon", filter), error = function(e) NULL)
    if (is.character(url) && length(url) == 1L && !is.na(url) && nzchar(url))
      out$beacon <- list(url = url, token = token)
  }
  out
}

# Plan 211: what a page may report about the conversation it shows. Unknown fields
# are dropped; a draft is kept up to 50,000 characters.
.viewer_restore_clean_view <- function(view) {
  one <- function(value, max) {
    if (!is.character(value) || length(value) != 1L || is.na(value) || !nzchar(value)) return(NULL)
    if (nchar(value) > max) return(NA_character_)
    value
  }
  if (!is.list(view)) return(NULL)
  thread <- one(view$threadId, 200L)
  if (is.null(thread) || is.na(thread)) return(NULL)
  project <- one(view$project, 4096L)
  if (!is.null(project) && is.na(project)) project <- NULL
  draft <- if (is.character(view$draft) && length(view$draft) == 1L && !is.na(view$draft) &&
               nzchar(view$draft)) substr(view$draft, 1L, 50000L) else NULL
  out <- list(threadId = thread)
  if (!is.null(project)) out$project <- project
  if (!is.null(draft)) out$draft <- draft
  out
}

# Grace period before the Job asks for its page again (0.5.8.9002: 4 s; 6 s in
# 9054, 10 s in 9053, 20 s before).
.viewer_restore_grace_secs <- function() {
  grace <- suppressWarnings(as.numeric(getOption("shinyAssistantUI.viewer_restore_grace_secs", 4))[1L])
  if (length(grace) != 1L || is.na(grace) || !is.finite(grace) || grace < 0) 4 else grace
}

# 0.5.9.9010: how long a hidden page may stay silent before it counts as gone (the
# restorer uses at least 3 heartbeats). Default 180 s; was 10 min.
.viewer_restore_hidden_silent_secs <- function() {
  value <- suppressWarnings(as.numeric(getOption("shinyAssistantUI.hidden_silent_secs", 180))[1L])
  if (length(value) != 1L || is.na(value) || !is.finite(value) || value <= 0) 180 else value
}

# 0.5.8.9002: how long the Job keeps asking (from the first ask); 0 = no limit.
.viewer_restore_retry_max_secs <- function() {
  value <- suppressWarnings(as.numeric(getOption("shinyAssistantUI.viewer_restore_retry_max_secs", 7200))[1L])
  if (length(value) != 1L || is.na(value) || !is.finite(value) || value < 0) 7200 else value
}

# "23 s", "41 min", "1 h 5 min", "2 h".
.viewer_restore_duration <- function(secs) {
  secs <- suppressWarnings(as.numeric(secs)[1L])
  if (length(secs) != 1L || is.na(secs) || !is.finite(secs) || secs < 0) secs <- 0
  secs <- round(secs)
  if (secs < 60) return(sprintf("%d s", as.integer(secs)))
  mins <- round(secs / 60)
  if (mins < 60) return(sprintf("%d min", as.integer(mins)))
  hours <- mins %/% 60
  rest <- mins %% 60
  if (rest == 0) sprintf("%d h", as.integer(hours)) else sprintf("%d h %d min", as.integer(hours), as.integer(rest))
}

.viewer_restore_clock <- function(at) {
  tryCatch(format(as.POSIXct(as.numeric(at), origin = "1970-01-01", tz = "UTC"), "%H:%M:%S", tz = "UTC"),
           error = function(e) "--:--:--")
}

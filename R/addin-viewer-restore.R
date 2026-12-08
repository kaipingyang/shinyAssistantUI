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

.viewer_call_log <- function(url, own, path = .viewer_call_log_path(), keep = 500L) {
  if (is.null(path)) return(invisible(FALSE))
  line <- sprintf("timestamp=%s target=%s caller=%s",
                  format(Sys.time(), "%Y-%m-%dT%H:%M:%OS3Z", tz = "UTC"),
                  .viewer_call_target(url), if (isTRUE(own)) "addin" else "other")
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

.viewer_restore_own <- function(fn, at = as.numeric(Sys.time()), owner = NULL) {
  .viewer_restore_seen$own_at <- at
  if (is.character(owner) && length(owner) == 1L && !is.na(owner))
    .viewer_restore_seen$shown[[owner]] <- at
  .viewer_restore_seen$own <- .viewer_restore_seen$own + 1L
  on.exit(.viewer_restore_seen$own <- max(0L, .viewer_restore_seen$own - 1L), add = TRUE)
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
  shown <- seen$shown
  if (!is.list(shown)) shown <- list()
  mine <- shown[[owner]]
  if (!is.numeric(mine) || length(mine) != 1L) mine <- seen$own_at
  # Only addins whose Job is still watched (an ended Job no longer competes).
  live <- intersect(setdiff(names(shown), owner), ls(.viewer_restore_watchers, all.names = TRUE))
  others <- unlist(shown[live], use.names = FALSE)
  other_at <- if (length(others)) max(others) else -Inf
  later_than <- function(at) isTRUE(at >= left_at) || isTRUE(at > mine)
  later_than(seen$foreign_at) || later_than(other_at)
}

# Main session: one watcher per Job (keyed by its request file). It checks every
# `interval` seconds (Plan 211: 1 s, was 2 s; a file test; later callbacks only run while the console is
# idle, so it never interrupts code the user is running) and stops when the Job no
# longer answers. `alive` is checked every `alive_every` ticks.
.viewer_restore_watchers <- new.env(parent = emptyenv())

.watch_viewer_restore <- function(request_path, url, show, alive,
                                  interval = 1, alive_every = 20,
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
    .viewer_restore_seen$shown[[key]] <- NULL
    unlink(request_path, force = TRUE)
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
      if (!.viewer_restore_taken(key, left_at))
        tryCatch(.viewer_restore_own(function() state$show(state$url), owner = key),
                 error = function(e) NULL)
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
                                grace = 6, now = function() as.numeric(Sys.time()),
                                allow = function() TRUE, target_ttl = 30 * 60) {
  state <- new.env(parent = emptyenv())
  state$open <- 0L
  state$started_at <- list()
  state$cancel <- NULL
  state$disabled <- FALSE
  # Plan 211: the conversation the pages last showed, and when the restore asked
  # the main session for a new page (the first page after that reopens it).
  state$view <- NULL
  state$restore_at <- NULL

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
  cancel_pending <- function() {
    cancel <- state$cancel
    state$cancel <- NULL
    if (is.function(cancel)) tryCatch(cancel(), error = function(e) NULL)
    invisible(NULL)
  }

  # Returns the conversation to reopen when this page is the one the restore
  # brought back (within `target_ttl` seconds), else NULL.
  session_started <- function() {
    cancel_pending()
    target <- NULL
    if (is.numeric(state$restore_at) && !state$disabled &&
        now() - state$restore_at <= target_ttl && is.list(state$view)) target <- state$view
    state$restore_at <- NULL
    state$open <- state$open + 1L
    state$started_at[[length(state$started_at) + 1L]] <- now()
    record("start")
    target
  }

  note_view <- function(view) {
    state$view <- .viewer_restore_clean_view(view)
    invisible(NULL)
  }

  session_ended <- function(reason = NULL, page_state = NULL, network = NULL) {
    if (state$open < 1L) return(invisible(NULL))  # unmatched end: nothing was open
    started <- if (length(state$started_at)) state$started_at[[1L]] else now()
    if (length(state$started_at)) state$started_at[[1L]] <- NULL
    state$open <- max(0L, state$open - 1L)
    ide_unload <- identical(reason, "ide_unload")
    visibility <- if (is.list(page_state)) page_state$visibility %||% "unknown" else "unknown"
    idle_ms <- if (is.list(page_state) && is.numeric(page_state$last_activity_at))
      (now() - page_state$last_activity_at) * 1000 else 0
    record("end", (now() - started) * 1000, if (ide_unload) "ide_unload" else "none",
           visibility = visibility, idle_ms = idle_ms, network = network)
    if (state$open > 0L || state$disabled) return(invisible(NULL))
    left_at <- now()
    cancel_pending()
    state$cancel <- schedule(function() {
      state$cancel <- NULL
      if (state$disabled || state$open > 0L) return(invisible(NULL))
      # Plan 210: the package was reinstalled and this Job cannot render its page.
      if (!isTRUE(tryCatch(allow(), error = function(e) TRUE))) {
        say(paste("[ADDIN] shinyAssistantUI was reinstalled while the addin ran, so its page",
                  "is not shown again. Stop this job and reopen the addin from the Addins menu."))
        return(invisible(NULL))
      }
      ok <- tryCatch({ .call_reopen(reopen, left_at); TRUE }, error = function(e) FALSE)
      if (ok) {
        state$restore_at <- now()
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

  # LOCAL-010: the next page is the one the restore brought back (its boot screen
  # says "Restoring your conversation…"). Same conditions as session_started().
  restore_pending <- function() {
    is.numeric(state$restore_at) && !state$disabled && now() - state$restore_at <= target_ttl
  }

  list(
    session_started = session_started,
    session_ended = session_ended,
    note_view = note_view,
    restore_pending = restore_pending,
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
.bind_viewer_restore <- function(restore, session, input_id, now = function() as.numeric(Sys.time()),
                                 network = NULL) {
  input_name <- paste0(as.character(input_id)[[1L]], "_page_unload")
  # Plan 204: `<id>_page_state` = list(visibility, lastActivityAgoMs), sent by the
  # page when its visibility changes and (throttled) after user activity.
  state_name <- paste0(as.character(input_id)[[1L]], "_page_state")
  page_state <- new.env(parent = emptyenv())
  page_state$value <- NULL
  shiny::observeEvent(session$input[[state_name]], {
    msg <- session$input[[state_name]]
    if (!is.list(msg)) return(invisible(NULL))
    visibility <- if (is.character(msg$visibility) && length(msg$visibility) == 1L &&
                      msg$visibility %in% c("visible", "hidden")) msg$visibility else "unknown"
    ago <- suppressWarnings(as.numeric(msg$lastActivityAgoMs))
    if (length(ago) != 1L || is.na(ago) || !is.finite(ago) || ago < 0) ago <- 0
    page_state$value <- list(visibility = visibility, last_activity_at = now() - ago / 1000)
    invisible(NULL)
  }, ignoreNULL = TRUE, ignoreInit = FALSE)
  # Plan 211: `<id>_page_view` = list(threadId, project, draft), sent when the page
  # switches conversation and (debounced) while a draft is typed.
  view_name <- paste0(as.character(input_id)[[1L]], "_page_view")
  shiny::observeEvent(session$input[[view_name]], {
    if (is.function(restore$note_view)) restore$note_view(session$input[[view_name]])
    invisible(NULL)
  }, ignoreNULL = TRUE, ignoreInit = FALSE)
  target <- restore$session_started()
  session$onSessionEnded(function() {
    msg <- tryCatch(shiny::isolate(session$input[[input_name]]), error = function(e) NULL)
    reason <- if (is.list(msg) && is.character(msg$reason) && length(msg$reason) == 1L)
      msg$reason else NULL
    # Plan 212: the page's last network report, read when the page goes away.
    net <- if (is.function(network)) tryCatch(network(), error = function(e) NULL) else NULL
    restore$session_ended(reason, page_state$value, net)
  })
  if (is.list(target) && is.character(target$threadId)) list(version = 1L, restore = target)
  else list(version = 1L)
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

# Grace period before the Job asks for its page again (Plan 212: 6 s; 10 s in
# 9053, 20 s before).
.viewer_restore_grace_secs <- function() {
  grace <- suppressWarnings(as.numeric(getOption("shinyAssistantUI.viewer_restore_grace_secs", 6))[1L])
  if (length(grace) != 1L || is.na(grace) || !is.finite(grace) || grace < 0) 6 else grace
}

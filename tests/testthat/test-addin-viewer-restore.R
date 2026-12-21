# Plan 201 (OPT-040): when the Viewer loses the addin page (IDE reload, or the
# Viewer emptied without one) the addin is shown in the Viewer again.

new_restore_harness <- function(grace = 20) {
  make <- getFromNamespace(".new_viewer_restore", "shinyAssistantUI")
  h <- new.env(parent = emptyenv())
  h$reopened <- 0L
  h$notes <- character()
  h$events <- list()
  h$timers <- list()
  h$clock <- 0
  h$restore <- make(
    reopen = function() h$reopened <- h$reopened + 1L,
    notify = function(text) h$notes <- c(h$notes, text),
    emit = function(event, metrics) h$events[[length(h$events) + 1L]] <- c(list(event = event), metrics),
    schedule = function(callback, delay) {
      id <- length(h$timers) + 1L
      h$timers[[id]] <- list(callback = callback, delay = delay, cancelled = FALSE)
      function() h$timers[[id]]$cancelled <- TRUE
    },
    grace = grace,
    now = function() h$clock
  )
  h$fire <- function() {
    for (id in seq_along(h$timers)) {
      timer <- h$timers[[id]]
      if (!timer$cancelled && is.function(timer$callback)) {
        h$timers[[id]]$callback <- NULL
        timer$callback()
      }
    }
  }
  h$live <- function() sum(vapply(h$timers, function(t) !t$cancelled && is.function(t$callback), logical(1)))
  h
}

test_that("an IDE reload with no page coming back reopens the Viewer once", {
  h <- new_restore_harness()
  h$restore$session_started()
  h$clock <- 5
  h$restore$session_ended("ide_unload")
  expect_identical(h$live(), 1L)
  expect_identical(h$timers[[1]]$delay, 20)
  expect_identical(h$reopened, 0L)
  h$fire()
  expect_identical(h$reopened, 1L)
  # 0.5.8.9002: nobody connects after the reopen, so the next ask is planned
  # (the IDE may not have reconnected yet; see test-addin-viewer-restore-retry.R).
  expect_identical(h$live(), 1L)
  expect_identical(h$restore$snapshot()$open_sessions, 0L)
})

test_that("a page that comes back within the grace period cancels the reopen", {
  h <- new_restore_harness()
  h$restore$session_started()
  h$restore$session_ended("ide_unload")
  h$restore$session_started()   # RStudio restored the Viewer by itself
  expect_identical(h$live(), 0L)
  h$fire()
  expect_identical(h$reopened, 0L)
})

test_that("a page that left for any other reason is also brought back (2026-12-06)", {
  # Workbench emptied the Viewer frame without reloading the IDE: the page left with
  # no IDE unload. That must be restored too (closing it by hand: use Quit).
  h <- new_restore_harness()
  h$restore$session_started()
  h$clock <- 7
  h$restore$session_ended(NULL)
  expect_identical(h$live(), 1L)
  h$fire()
  expect_identical(h$reopened, 1L)
  expect_identical(h$events[[2]]$unload, "none")
  expect_identical(h$events[[3]]$phase, "restore")
  h$restore$session_started()                # the page came back: no more asks
  expect_identical(h$live(), 0L)
  h$restore$session_ended("something-else")
  h$fire()
  expect_identical(h$reopened, 2L)            # a new departure starts a new run
  expect_identical(h$live(), 1L)
})

test_that("the reopen receives the departure time when it takes one", {
  make <- getFromNamespace(".new_viewer_restore", "shinyAssistantUI")
  seen <- NULL; queue <- list(); clock <- 0
  r <- make(reopen = function(left_at) seen <<- left_at, notify = function(...) NULL,
            schedule = function(cb, delay) { queue[[length(queue) + 1L]] <<- cb; function() NULL },
            grace = 20, now = function() clock)
  r$session_started(); clock <- 42; r$session_ended(NULL); clock <- 62
  queue[[1]]()
  expect_identical(seen, 42)
})

test_that("only the last page closing matters", {
  h <- new_restore_harness()
  h$restore$session_started()
  h$restore$session_started()
  h$restore$session_ended("ide_unload")
  expect_identical(h$live(), 0L)
  expect_length(h$notes, 0L)
  h$restore$session_ended("ide_unload")
  expect_identical(h$live(), 1L)
})

test_that("disable (Quit addin) stops any pending and future reopen", {
  h <- new_restore_harness()
  h$restore$session_started()
  h$restore$session_ended("ide_unload")
  h$restore$disable()
  expect_identical(h$live(), 0L)
  h$fire()
  expect_identical(h$reopened, 0L)
  expect_match(h$notes[[2]], "Stopped asking: the addin was closed with Quit\\.$")
  notes <- length(h$notes)
  h$restore$session_started()
  h$restore$session_ended("ide_unload")
  expect_identical(h$live(), 0L)
  expect_length(h$notes, notes)               # nothing more after Quit
})

test_that("extra session ends never make the count negative", {
  h <- new_restore_harness()
  h$restore$session_ended("ide_unload")
  expect_identical(h$restore$snapshot()$open_sessions, 0L)
  expect_identical(h$live(), 0L)
})

test_that("a failing reopen is reported as a hint, not an error", {
  h <- new_restore_harness()
  make <- getFromNamespace(".new_viewer_restore", "shinyAssistantUI")
  notes <- character()
  timers <- list()
  restore <- make(
    reopen = function() stop("no IDE"),
    notify = function(text) notes <<- c(notes, text),
    schedule = function(callback, delay) { timers[[length(timers) + 1L]] <<- callback; function() NULL },
    grace = 1
  )
  restore$session_started()
  restore$session_ended("ide_unload")
  expect_no_error(timers[[1]]())
  expect_length(notes, 2L)                    # "went away" and the hint
  expect_match(notes[[2]], "Addins menu")
  expect_length(timers, 1L)                   # a failed ask is not retried
})

test_that("session lifecycle is written to diagnostics without identifiers", {
  h <- new_restore_harness()
  h$restore$session_started()
  h$clock <- 12.5
  h$restore$session_ended("ide_unload")
  h$fire()
  phases <- vapply(h$events, `[[`, "", "phase")
  expect_identical(phases, c("start", "end", "restore"))
  expect_true(all(vapply(h$events, `[[`, "", "event") == "page_session"))
  expect_identical(h$events[[1]]$openSessions, 1L)
  expect_identical(h$events[[2]]$openSessions, 0L)
  expect_identical(h$events[[2]]$durationMs, 12500)
  expect_identical(h$events[[2]]$unload, "ide_unload")
  expect_identical(h$events[[3]]$durationMs, 0)
  for (event in h$events) {
    # Plan 204 added the page's visibility and idle time when it left.
    expect_setequal(names(event), c("event", "phase", "openSessions", "durationMs", "unload",
                                    "visibility", "idleMs", "pings", "pingAgoMs", "rttP50Ms",
                                    "rttMaxMs", "offlineCount", "offlineAgoMs"))
  }
})

test_that("page_session rows pass the canonical diagnostics schema", {
  row <- getFromNamespace(".diagnostics_safe_event", "shinyAssistantUI")
  net <- list(pings = 3, pingAgoMs = 9000, rttP50Ms = 40, rttMaxMs = 120, offlineCount = 1, offlineAgoMs = 4000)
  ok <- row("backend", "page_session", c(list(phase = "end", openSessions = 0, durationMs = 1500, unload = "ide_unload",
                                             visibility = "hidden", idleMs = 2500), net))
  expect_false(is.null(ok))
  bad <- row("backend", "page_session", c(list(phase = "teleport", openSessions = 0, durationMs = 1, unload = "none",
                                              visibility = "visible", idleMs = 0), net))
  expect_null(bad)
})

test_that("the restorer is wired into the Job page server", {
  make <- getFromNamespace(".new_viewer_restore", "shinyAssistantUI")
  seen <- character()
  restore <- make(reopen = function() NULL, notify = function(text) NULL,
                  schedule = function(callback, delay) function() NULL)
  bind <- getFromNamespace(".bind_viewer_restore", "shinyAssistantUI")
  restore$session_started <- function() seen <<- c(seen, "start")
  restore$session_ended <- function(reason, page_state = NULL, network = NULL) {
    seen <<- c(seen, paste0("end:", reason %||% "none", ":", page_state$visibility %||% "none"))
  }
  config <- NULL
  shiny::testServer(function(input, output, session) {
    config <<- bind(restore, session, "chat_input")
  }, {
    session$setInputs(chat_input_page_state = list(visibility = "hidden", lastActivityAgoMs = 1500))
    session$setInputs(chat_input_page_unload = list(reason = "ide_unload"))
  })
  expect_identical(config, list(version = 1L))
  expect_identical(seen, c("start", "end:ide_unload:hidden"))
})

test_that("0.5.8.9045: the page's visibility reaches the restorer under its session id", {
  make <- getFromNamespace(".new_viewer_restore", "shinyAssistantUI")
  restore <- make(reopen = function() NULL, notify = function(text) NULL,
                  schedule = function(callback, delay) function() NULL, heartbeat_secs = 15)
  bind <- getFromNamespace(".bind_viewer_restore", "shinyAssistantUI")
  started <- NULL
  states <- list()
  start <- restore$session_started
  restore$session_started <- function(id = NULL) { started <<- id; start(id = id) }
  restore$note_state <- function(id, visibility) states[[length(states) + 1L]] <<- list(id = id, visibility = visibility)
  shiny::testServer(function(input, output, session) {
    bind(restore, session, "chat_input")
  }, {
    session$setInputs(chat_input_page_state = list(visibility = "hidden", lastActivityAgoMs = 10))
    session$setInputs(chat_input_page_state = list(visibility = "visible", lastActivityAgoMs = 0))
  })
  expect_length(states, 2L)
  expect_identical(states[[1]]$id, started)
  expect_identical(vapply(states, `[[`, "", "visibility"), c("hidden", "visible"))
})

# ── Plan 201 revision: the Job asks, the main session shows ─────────────────────
# Inside an RStudio Background Job rstudioapi::isAvailable() is FALSE and viewer()
# opens the system browser, so the Job writes a request file and the main session
# (which opened the page) shows it again.

test_that("the Job writes its viewer request atomically next to its log", {
  dir <- withr::local_tempdir()
  log <- file.path(dir, "claude-chat-1.log")
  path <- shinyAssistantUI:::.viewer_restore_request_path(log)
  expect_identical(path, paste0(log, ".viewer-request"))
  expect_null(shinyAssistantUI:::.viewer_restore_request_path(NULL))
  expect_null(shinyAssistantUI:::.viewer_restore_request_path(""))
  expect_true(shinyAssistantUI:::.viewer_restore_request(path))
  expect_true(file.exists(path))
  expect_false(file.exists(paste0(path, ".tmp")))
  expect_error(shinyAssistantUI:::.viewer_restore_request(NULL))
})

new_manual_schedule <- function() {
  env <- new.env(); env$queue <- list()
  env$schedule <- function(callback, delay) { env$queue[[length(env$queue) + 1L]] <- callback; invisible(NULL) }
  env$run <- function(n = 1L) for (i in seq_len(n)) {
    if (!length(env$queue)) return(invisible(NULL))
    cb <- env$queue[[1L]]; env$queue[[1L]] <- NULL; cb()
  }
  env
}

test_that("the main-session watcher shows the page once per request and ends with the Job", {
  dir <- withr::local_tempdir()
  path <- file.path(dir, "job.log.viewer-request")
  key <- path
  withr::defer(if (exists(key, envir = shinyAssistantUI:::.viewer_restore_watchers, inherits = FALSE))
    rm(list = key, envir = shinyAssistantUI:::.viewer_restore_watchers))
  shown <- character(); alive <- TRUE
  sched <- new_manual_schedule()
  expect_true(shinyAssistantUI:::.watch_viewer_restore(path, "http://127.0.0.1:1/",
    show = function(u) shown <<- c(shown, u), alive = function() alive,
    alive_every = 3L, schedule = sched$schedule))
  sched$run(2)
  expect_length(shown, 0L)                       # no request: nothing shown
  shinyAssistantUI:::.viewer_restore_request(path)
  sched$run(1)
  expect_identical(shown, "http://127.0.0.1:1/")
  expect_false(file.exists(path))                # consumed
  sched$run(2)
  expect_length(shown, 1L)                       # one request, one show
  # Reopening from the Addins menu for the same Job keeps a single watcher.
  expect_false(shinyAssistantUI:::.watch_viewer_restore(path, "http://127.0.0.1:1/",
    show = function(u) shown <<- c(shown, u), alive = function() alive, schedule = sched$schedule))
  # The Job ends: two failed liveness checks stop the watcher and clean up.
  alive <- FALSE
  sched$run(12)
  expect_false(exists(key, envir = shinyAssistantUI:::.viewer_restore_watchers, inherits = FALSE))
  expect_length(sched$queue, 0L)
  shinyAssistantUI:::.viewer_restore_request(path)
  sched$run(3)
  expect_length(shown, 1L)                       # ended: a late request is not shown
})

test_that("the restorer's reopen asks through the request file", {
  dir <- withr::local_tempdir()
  path <- file.path(dir, "job.log.viewer-request")
  sched <- new_manual_schedule()
  r <- shinyAssistantUI:::.new_viewer_restore(
    reopen = function() shinyAssistantUI:::.viewer_restore_request(path),
    notify = function(...) NULL, schedule = function(cb, delay) { sched$schedule(cb, delay); function() NULL },
    grace = 0
  )
  r$session_started(); r$session_ended("ide_unload"); sched$run(1)
  expect_true(file.exists(path))
})


# ── 2026-12-06 revision: the main session does not take the Viewer back ─────────

test_that("the request records when the page left", {
  dir <- withr::local_tempdir()
  path <- file.path(dir, "job.log.viewer-request")
  shinyAssistantUI:::.viewer_restore_request(path, left_at = 1234.5)
  expect_identical(readLines(path), "left_at=1234.500")
  expect_identical(shinyAssistantUI:::.viewer_restore_request_left_at(path), 1234.5)
  writeLines("2026-12-06T07:00:00", path)          # older format: falls back to the file time
  expect_true(is.finite(shinyAssistantUI:::.viewer_restore_request_left_at(path)))
})

test_that("the viewer tracker installs once, keeps the original and never breaks a call", {
  ns <- asNamespace("shinyAssistantUI")
  opts <- new.env(); calls <- list()
  opts$viewer <- function(url, height = NULL) calls[[length(calls) + 1L]] <<- list(url = url, height = height)
  get_opt <- function(name) opts[[name]]
  set_opt <- function(...) { v <- list(...); for (n in names(v)) assign(n, v[[n]], envir = opts) }
  old <- ns$.viewer_restore_seen$foreign_at
  withr::defer(assign("foreign_at", old, envir = ns$.viewer_restore_seen))
  expect_true(ns$.install_viewer_tracker(get_opt, set_opt))
  first <- opts$viewer
  expect_false(ns$.install_viewer_tracker(get_opt, set_opt))     # idempotent
  expect_identical(opts$viewer, first)
  assign("foreign_at", -Inf, envir = ns$.viewer_restore_seen)
  ns$.viewer_restore_own(function() opts$viewer("http://addin/", height = 1))
  expect_identical(ns$.viewer_restore_seen$foreign_at, -Inf)   # the addin's own call
  opts$viewer("http://widget/")
  expect_true(is.finite(ns$.viewer_restore_seen$foreign_at))   # someone else's
  expect_length(calls, 2L)
  expect_identical(calls[[1]]$height, 1)
  # A broken note never stops the user's call.
  local_mocked_bindings(.viewer_restore_note = function(...) stop("boom"), .package = "shinyAssistantUI")
  opts$viewer("http://other/")
  expect_length(calls, 3L)
  # Outside RStudio (no viewer option) nothing is installed.
  expect_false(ns$.install_viewer_tracker(function(name) NULL, set_opt))
})

test_that("the watcher leaves the Viewer to content shown after the page left", {
  ns <- asNamespace("shinyAssistantUI")
  dir <- withr::local_tempdir()
  path <- file.path(dir, "job.log.viewer-request")
  withr::defer(if (exists(path, envir = ns$.viewer_restore_watchers, inherits = FALSE))
    rm(list = path, envir = ns$.viewer_restore_watchers))
  old <- ns$.viewer_restore_seen$foreign_at
  withr::defer(assign("foreign_at", old, envir = ns$.viewer_restore_seen))
  shown <- 0L
  sched <- new_manual_schedule()
  ns$.watch_viewer_restore(path, "http://127.0.0.1:1/", show = function(u) shown <<- shown + 1L,
                           alive = function() TRUE, schedule = sched$schedule)
  # Something else took the Viewer after the page left: skip.
  assign("foreign_at", 200, envir = ns$.viewer_restore_seen)
  ns$.viewer_restore_request(path, left_at = 100)
  sched$run(1)
  expect_identical(shown, 0L)
  expect_false(file.exists(path))
  # Nothing else since the page left (the Viewer was emptied): show the addin.
  ns$.viewer_restore_request(path, left_at = 300)
  sched$run(1)
  expect_identical(shown, 1L)
})

test_that("content that pushed the page out of the Viewer is not replaced by the addin", {
  # 0.5.8 release check: running a widget or app in the Viewer replaces the addin
  # page; the page leaves a moment AFTER that call, so "foreign content after the
  # page left" missed it and the addin took the Viewer back 6 s later.
  ns <- asNamespace("shinyAssistantUI")
  dir <- withr::local_tempdir()
  path <- file.path(dir, "job.log.viewer-request")
  withr::defer(if (exists(path, envir = ns$.viewer_restore_watchers, inherits = FALSE))
    rm(list = path, envir = ns$.viewer_restore_watchers))
  old_foreign <- ns$.viewer_restore_seen$foreign_at
  old_own <- ns$.viewer_restore_seen$own_at
  withr::defer({
    assign("foreign_at", old_foreign, envir = ns$.viewer_restore_seen)
    assign("own_at", old_own, envir = ns$.viewer_restore_seen)
  })
  shown <- 0L
  sched <- new_manual_schedule()
  ns$.watch_viewer_restore(path, "http://127.0.0.1:1/", show = function(u) shown <<- shown + 1L,
                           alive = function() TRUE, schedule = sched$schedule)
  ns$.viewer_restore_own(function() NULL, at = 100)               # the addin is shown
  assign("foreign_at", 150, envir = ns$.viewer_restore_seen)      # a widget replaces it
  ns$.viewer_restore_request(path, left_at = 150.4)               # ... so the page leaves
  sched$run(1)
  expect_identical(shown, 0L)
  # The user reopens the addin; later the Viewer is emptied: show the addin again.
  ns$.viewer_restore_own(function() NULL, at = 400)
  ns$.viewer_restore_request(path, left_at = 500)
  sched$run(1)
  expect_identical(shown, 1L)
})

test_that("two addins never take the Viewer back from each other (2026-12-08)", {
  # Claude Code Chat open, then Kiro Chat opened: Kiro's page replaces Claude's, so
  # Claude's page leaves and its Job asks to be shown again. Both displays used to
  # count as "the addin", so Claude came back, pushed Kiro out, Kiro came back, ...
  ns <- asNamespace("shinyAssistantUI")
  dir <- withr::local_tempdir()
  claude <- file.path(dir, "claude.log.viewer-request")
  kiro <- file.path(dir, "kiro.log.viewer-request")
  withr::defer(for (p in c(claude, kiro))
    if (exists(p, envir = ns$.viewer_restore_watchers, inherits = FALSE))
      rm(list = p, envir = ns$.viewer_restore_watchers))
  old <- as.list(ns$.viewer_restore_seen, all.names = TRUE)
  withr::defer({
    rm(list = ls(ns$.viewer_restore_seen, all.names = TRUE), envir = ns$.viewer_restore_seen)
    for (n in names(old)) assign(n, old[[n]], envir = ns$.viewer_restore_seen)
  })
  assign("foreign_at", -Inf, envir = ns$.viewer_restore_seen)
  shown <- c(claude = 0L, kiro = 0L)
  sched <- new_manual_schedule()
  ns$.viewer_restore_own(function() NULL, at = 100, owner = claude)   # Claude Code Chat opened
  ns$.watch_viewer_restore(claude, "http://127.0.0.1:1/", show = function(u) shown[["claude"]] <<- shown[["claude"]] + 1L,
                           alive = function() TRUE, schedule = sched$schedule)
  ns$.viewer_restore_own(function() NULL, at = 200, owner = kiro)     # then Kiro Chat
  ns$.watch_viewer_restore(kiro, "http://127.0.0.1:2/", show = function(u) shown[["kiro"]] <<- shown[["kiro"]] + 1L,
                           alive = function() TRUE, schedule = sched$schedule)
  ns$.viewer_restore_request(claude, left_at = 200.5)                 # Claude's page was pushed out
  sched$run(2)
  expect_identical(shown, c(claude = 0L, kiro = 0L))                 # Kiro keeps the Viewer
  # The Viewer is emptied later (white screen): Kiro, the one last shown, comes back.
  ns$.viewer_restore_request(kiro, left_at = 900)
  sched$run(2)
  expect_identical(shown, c(claude = 0L, kiro = 1L))
  # The user reopens Claude from the Addins menu: Kiro's page leaves and stays away.
  # (Kiro's restore above was stamped with the real clock, so count from now.)
  now <- as.numeric(Sys.time()) + 10
  ns$.viewer_restore_own(function() NULL, at = now, owner = claude)
  ns$.viewer_restore_request(kiro, left_at = now + 0.5)
  sched$run(2)
  expect_identical(shown, c(claude = 0L, kiro = 1L))
})

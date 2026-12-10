# 0.5.8.9002 (LOCAL-017): when the IDE has not reconnected yet (the user is still on
# the Workbench sign-in page) the first "show the page again" is lost. The Job asks
# again at 15 s, 30 s, 60 s and then every 60 s until the page is back, the Viewer
# shows something else, Quit, or the time limit; each step is one line in the Job
# pane and one lifecycle event.

retry_manual_schedule <- function() {
  env <- new.env(); env$queue <- list()
  env$schedule <- function(callback, delay) { env$queue[[length(env$queue) + 1L]] <- callback; invisible(NULL) }
  env$run <- function(n = 1L) for (i in seq_len(n)) {
    if (!length(env$queue)) return(invisible(NULL))
    cb <- env$queue[[1L]]; env$queue[[1L]] <- NULL; cb()
  }
  env
}

new_retry_harness <- function(grace = 4, retry_max = 7200, skipped = function() NULL) {
  make <- getFromNamespace(".new_viewer_restore", "shinyAssistantUI")
  h <- new.env(parent = emptyenv())
  h$reopened <- 0L
  h$notes <- character()
  h$events <- list()
  h$log <- list()
  h$timers <- list()
  h$clock <- as.numeric(as.POSIXct("2026-12-10 14:48:20", tz = "UTC"))
  h$skip <- NULL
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
    now = function() h$clock,
    retry_max = retry_max,
    skipped = function() { reason <- h$skip; h$skip <- NULL; reason },
    log_event = function(event, ...) h$log[[length(h$log) + 1L]] <- c(list(event = event), list(...))
  )
  # Fire the one live timer: advance the clock by its delay first.
  h$step <- function() {
    live <- which(vapply(h$timers, function(t) !t$cancelled && is.function(t$callback), logical(1)))
    if (!length(live)) return(invisible(NULL))
    id <- live[[1L]]
    timer <- h$timers[[id]]
    h$timers[[id]]$callback <- NULL
    h$clock <- h$clock + timer$delay
    timer$callback()
    invisible(timer$delay)
  }
  h$live <- function() sum(vapply(h$timers, function(t) !t$cancelled && is.function(t$callback), logical(1)))
  h
}

test_that("the first wait is 4 s by default", {
  expect_identical(formals(shinyAssistantUI:::.new_viewer_restore)$grace, 4)
  withr::local_options(shinyAssistantUI.viewer_restore_grace_secs = NULL)
  expect_identical(shinyAssistantUI:::.viewer_restore_grace_secs(), 4)
})

test_that("the Job asks again at 15, 30, 60 s and then every 60 s while the page is away", {
  h <- new_retry_harness()
  h$restore$session_started()
  h$clock <- h$clock + 8
  h$restore$session_ended(NULL)
  expect_match(h$notes[[1]], "^\\[ADDIN\\] 14:48:28 The addin page went away\\. Showing it again in 4 s\\. Use Quit addin to close it for good\\.$")
  delays <- vapply(1:6, function(i) as.numeric(h$step()), numeric(1))
  expect_identical(delays, c(4, 15, 30, 60, 60, 60))
  expect_identical(h$reopened, 6L)
  expect_match(h$notes[[2]], "^\\[ADDIN\\] 14:48:32 Asked RStudio to show the addin \\(try 1\\)\\. Next try in 15 s if it does not come back\\.$")
  expect_match(h$notes[[3]], "^\\[ADDIN\\] 14:48:47 Not back yet\\. Asked again \\(try 2\\)\\. Next try in 30 s\\.$")
  expect_match(h$notes[[4]], "Asked again \\(try 3\\)\\. Next try in 60 s\\.$")
  expect_identical(h$live(), 1L)
  requests <- Filter(function(e) identical(e$event, "viewer_restore_request"), h$log)
  expect_identical(vapply(requests, `[[`, numeric(1), "attempt"), as.numeric(1:6))
  expect_identical(vapply(requests, `[[`, numeric(1), "next_secs"), c(15, 30, 60, 60, 60, 60))
  restores <- Filter(function(e) identical(e$event, "page_session") && identical(e$phase, "restore"), h$events)
  expect_length(restores, 6L)
})

test_that("a page coming back stops the retries and says how long it took", {
  h <- new_retry_harness()
  h$restore$session_started()
  h$restore$session_ended(NULL)
  for (i in 1:3) h$step()            # try 1 at 4 s, try 2 at 19 s, try 3 at 49 s
  h$clock <- h$clock + 20
  h$restore$session_started()
  expect_identical(h$live(), 0L)
  expect_match(utils::tail(h$notes, 1), "The addin page is back after 1 min \\(try 3\\)\\.$")
  back <- Filter(function(e) identical(e$event, "viewer_restore_back"), h$log)
  expect_length(back, 1L)
  expect_identical(back[[1]]$attempt, 3)
  expect_identical(h$reopened, 3L)
})

test_that("a page back within the first wait prints no back line", {
  h <- new_retry_harness()
  h$restore$session_started()
  h$restore$session_ended(NULL)
  h$restore$session_started()
  expect_identical(h$live(), 0L)
  expect_false(any(grepl("is back", h$notes)))
  expect_identical(h$reopened, 0L)
})

test_that("a skip receipt from the main session stops the retries", {
  h <- new_retry_harness()
  h$restore$session_started()
  h$restore$session_ended(NULL)
  h$step()                           # try 1
  h$skip <- "other_content"          # the main session found other content in the Viewer
  h$step()
  expect_identical(h$reopened, 1L)
  expect_identical(h$live(), 0L)
  expect_match(utils::tail(h$notes, 1), "Stopped asking: the Viewer is showing other content\\.$")
  stop_ev <- Filter(function(e) identical(e$event, "viewer_restore_stop"), h$log)
  expect_identical(stop_ev[[1]]$reason, "other_content")
})

test_that("another addin in the Viewer has its own stop line", {
  h <- new_retry_harness()
  h$restore$session_started()
  h$restore$session_ended(NULL)
  h$step()
  h$skip <- "other_addin"
  h$step()
  expect_match(utils::tail(h$notes, 1), "Stopped asking: the Viewer is showing another addin\\.$")
})

test_that("Quit stops the retries", {
  h <- new_retry_harness()
  h$restore$session_started()
  h$restore$session_ended(NULL)
  h$step()
  h$restore$disable()
  expect_identical(h$live(), 0L)
  expect_match(utils::tail(h$notes, 1), "Stopped asking: the addin was closed with Quit\\.$")
  expect_identical(utils::tail(h$log, 1)[[1]]$reason, "quit")
})

test_that("the retries end at the time limit with a hint to reopen", {
  h <- new_retry_harness(retry_max = 120)
  h$restore$session_started()
  h$restore$session_ended(NULL)
  for (i in 1:10) h$step()
  expect_identical(h$live(), 0L)
  # try 1 at 4 s; 15 + 30 + 60 = 105 s later try 4; the next check (165 s > 120 s) stops.
  expect_identical(h$reopened, 4L)
  expect_match(utils::tail(h$notes, 1), "Stopped asking after 2 min\\. Reopen it from the Addins menu\\.$")
  expect_identical(utils::tail(h$log, 1)[[1]]$reason, "time_limit")
})

test_that("a time limit of 0 keeps asking", {
  h <- new_retry_harness(retry_max = 0)
  h$restore$session_started()
  h$restore$session_ended(NULL)
  for (i in 1:200) h$step()
  expect_identical(h$reopened, 200L)
  expect_identical(h$live(), 1L)
})

test_that("the time limit option is read with a 2 h default", {
  withr::local_options(shinyAssistantUI.viewer_restore_retry_max_secs = NULL)
  expect_identical(shinyAssistantUI:::.viewer_restore_retry_max_secs(), 7200)
  withr::local_options(shinyAssistantUI.viewer_restore_retry_max_secs = 0)
  expect_identical(shinyAssistantUI:::.viewer_restore_retry_max_secs(), 0)
  withr::local_options(shinyAssistantUI.viewer_restore_retry_max_secs = -5)
  expect_identical(shinyAssistantUI:::.viewer_restore_retry_max_secs(), 7200)
})

test_that("durations read as s, min and h", {
  f <- shinyAssistantUI:::.viewer_restore_duration
  expect_identical(f(23), "23 s")
  expect_identical(f(61), "1 min")
  expect_identical(f(41 * 60 + 10), "41 min")
  expect_identical(f(7200), "2 h")
  expect_identical(f(3600 + 5 * 60), "1 h 5 min")
})

test_that("the main session writes a skip receipt when the Viewer is taken", {
  ns <- asNamespace("shinyAssistantUI")
  dir <- withr::local_tempdir()
  path <- file.path(dir, "job.log.viewer-request")
  withr::defer(if (exists(path, envir = ns$.viewer_restore_watchers, inherits = FALSE))
    rm(list = path, envir = ns$.viewer_restore_watchers))
  old <- as.list(ns$.viewer_restore_seen, all.names = TRUE)
  withr::defer({
    rm(list = ls(ns$.viewer_restore_seen, all.names = TRUE), envir = ns$.viewer_restore_seen)
    for (n in names(old)) assign(n, old[[n]], envir = ns$.viewer_restore_seen)
  })
  log <- file.path(dir, "viewer.log")
  local_mocked_bindings(.viewer_call_log_path = function() log, .package = "shinyAssistantUI")
  shown <- 0L
  sched <- retry_manual_schedule()
  ns$.watch_viewer_restore(path, "http://127.0.0.1:1/", show = function(u) shown <<- shown + 1L,
                           alive = function() TRUE, schedule = sched$schedule)
  assign("foreign_at", 200, envir = ns$.viewer_restore_seen)
  ns$.viewer_restore_request(path, left_at = 100)
  sched$run(1)
  expect_identical(shown, 0L)
  receipt <- paste0(path, ".skipped")
  expect_true(file.exists(receipt))
  expect_identical(ns$.viewer_restore_read_skip(path), "other_content")
  expect_false(file.exists(receipt))           # read once
  expect_null(ns$.viewer_restore_read_skip(path))
  expect_match(readLines(log), "caller=addin kind=skipped reason=other_content$")
})

test_that("the addin's own Viewer display is written to viewer.log once", {
  ns <- asNamespace("shinyAssistantUI")
  dir <- withr::local_tempdir()
  log <- file.path(dir, "viewer.log")
  local_mocked_bindings(.viewer_call_log_path = function() log, .package = "shinyAssistantUI")
  ns$.viewer_restore_own(function() NULL, url = "http://127.0.0.1:42431/", kind = "restore")
  lines <- readLines(log)
  expect_length(lines, 1L)
  expect_match(lines[[1]], "target=127.0.0.1:42431 caller=addin kind=restore$")
  # Through the tracker wrapper (an htmlwidgets-style call) it is not logged twice.
  calls <- 0L
  wrapper_env <- new.env()
  getter <- function(name) if (identical(name, "viewer")) function(url, height = NULL) calls <<- calls + 1L
  setter <- function(...) { args <- list(...); assign("viewer", args$viewer, envir = wrapper_env) }
  ns$.install_viewer_tracker(get_option = getter, set_option = setter)
  ns$.viewer_restore_own(function() wrapper_env$viewer("http://127.0.0.1:42431/"),
                         url = "http://127.0.0.1:42431/", kind = "open")
  expect_identical(calls, 1L)
  expect_length(readLines(log), 2L)
})

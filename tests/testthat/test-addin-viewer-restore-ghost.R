# 0.5.8.9039: a page whose Shiny session never ended (a "ghost": the Viewer frame
# was cleared but the server did not see the socket close) used to keep the open
# count above zero, so the restore never started. With the heartbeat on, only
# sessions with a recent page_ping (within 2 heartbeat periods) count as open.

ghost_harness <- function(heartbeat = 15) {
  make <- getFromNamespace(".new_viewer_restore", "shinyAssistantUI")
  h <- new.env(parent = emptyenv())
  h$clock <- 1000
  h$reopened <- 0L
  h$log <- list()
  h$timers <- list()
  h$restore <- make(
    reopen = function() h$reopened <- h$reopened + 1L,
    notify = function(text) NULL,
    schedule = function(callback, delay) {
      id <- length(h$timers) + 1L
      h$timers[[id]] <- list(callback = callback, at = h$clock + delay, cancelled = FALSE)
      function() h$timers[[id]]$cancelled <- TRUE
    },
    grace = 4, now = function() h$clock, heartbeat_secs = heartbeat,
    log_event = function(event, ...) h$log[[length(h$log) + 1L]] <- c(list(event = event), list(...))
  )
  # Advance the clock, firing due timers in order.
  h$advance <- function(secs) {
    target <- h$clock + secs
    repeat {
      live <- which(vapply(h$timers, function(t) !t$cancelled && is.function(t$callback) && t$at <= target, logical(1)))
      if (!length(live)) break
      id <- live[[which.min(vapply(h$timers[live], `[[`, numeric(1), "at"))]]
      timer <- h$timers[[id]]
      h$timers[[id]]$callback <- NULL
      h$clock <- max(h$clock, timer$at)
      timer$callback()
    }
    h$clock <- target
  }
  h$events <- function() vapply(h$log, `[[`, "", "event")
  h
}

test_that("the last page with a heartbeat leaving restores despite a silent ghost", {
  h <- ghost_harness()
  h$restore$session_started(id = "ghost")
  h$restore$session_started(id = "live")
  h$advance(10)
  h$restore$note_ping("live")
  h$advance(15)
  h$restore$note_ping("live")
  h$advance(10)                       # ghost silent for 35 s > 2 x 15 s
  h$restore$session_ended(NULL, id = "live")
  expect_true("page_left" %in% h$events())
  h$advance(4)
  expect_identical(h$reopened, 1L)
  expect_identical(h$restore$snapshot()$open_sessions, 1L)
})

test_that("a page still pinging keeps the restore from starting", {
  h <- ghost_harness()
  h$restore$session_started(id = "a")
  h$restore$session_started(id = "b")
  h$advance(10)
  h$restore$note_ping("a"); h$restore$note_ping("b")
  h$restore$session_ended(NULL, id = "a")
  h$advance(10)
  expect_false("page_left" %in% h$events())
  expect_identical(h$reopened, 0L)
})

test_that("when every remaining page falls silent, the restore starts by itself", {
  h <- ghost_harness()
  h$restore$session_started(id = "only")
  h$restore$note_ping("only")
  h$advance(30)
  expect_identical(h$reopened, 0L)
  h$advance(1 + 4)                    # 2 x 15 s + 1 s without a ping, then the grace
  expect_true("page_left" %in% h$events())
  expect_identical(h$reopened, 1L)
  left <- Filter(function(e) identical(e$event, "page_left"), h$log)[[1]]
  expect_identical(left$reason, "silent")
})

test_that("with the heartbeat off every open session counts (old behavior)", {
  h <- ghost_harness(heartbeat = 0)
  h$restore$session_started(id = "ghost")
  h$restore$session_started(id = "live")
  h$advance(100)
  h$restore$session_ended(NULL, id = "live")
  expect_false("page_left" %in% h$events())
  h$advance(100)
  expect_identical(h$reopened, 0L)
  expect_length(Filter(function(t) !t$cancelled && is.function(t$callback), h$timers), 0L)
})

test_that("a page coming back cancels the silent-page check", {
  h <- ghost_harness()
  h$restore$session_started(id = "a")
  h$restore$note_ping("a")
  h$advance(20)
  h$restore$note_ping("a")
  h$advance(20)
  h$restore$note_ping("a")
  h$advance(25)
  expect_identical(h$reopened, 0L)
  # One pending check at a time, never a repeating timer.
  pending <- Filter(function(t) !t$cancelled && is.function(t$callback), h$timers)
  expect_length(pending, 1L)
})

test_that("the reason says which: last page left, or every page fell silent", {
  h <- ghost_harness()
  h$restore$session_started(id = "ghost")
  h$restore$session_started(id = "live")
  h$advance(10); h$restore$note_ping("live")
  h$advance(25); h$restore$session_ended(NULL, id = "live")
  left <- Filter(function(e) identical(e$event, "page_left"), h$log)
  expect_identical(left[[1]]$reason, "last_page")
  expect_identical(left[[1]]$open_sessions, 1L)
})

# 0.5.8.9045: a hidden page (another browser tab, a hidden Viewer) gets its timers
# throttled by the browser, down to one heartbeat a minute. Its last page_state
# said hidden, so it counts as open for max(2 heartbeats, 10 min) since it was
# last heard from; a page that sends nothing for that long is still a ghost.
test_that("a hidden page with a throttled heartbeat is not taken for silent", {
  h <- ghost_harness()
  h$restore$session_started(id = "p")
  h$restore$note_ping("p")
  h$restore$note_state("p", "hidden")
  for (i in 1:5) { h$advance(60); h$restore$note_ping("p") }   # one ping a minute
  h$advance(5 * 60)                                             # then 5 min without one
  expect_false("page_left" %in% h$events())
  expect_identical(h$reopened, 0L)
  expect_identical(h$restore$snapshot()$live_sessions, 1L)
  pending <- Filter(function(t) !t$cancelled && is.function(t$callback), h$timers)
  expect_length(pending, 1L)                                    # still one check, not a loop
})

test_that("a hidden page that sends nothing for 10 minutes is still found", {
  h <- ghost_harness()
  h$restore$session_started(id = "p")
  h$restore$note_state("p", "hidden")
  h$advance(599)
  expect_identical(h$reopened, 0L)
  h$advance(2 + 4)                                              # past 10 min, then the grace
  left <- Filter(function(e) identical(e$event, "page_left"), h$log)
  expect_length(left, 1L)
  expect_identical(left[[1]]$reason, "silent")
  expect_identical(h$reopened, 1L)
})

test_that("a page that is visible again goes back to the short limit", {
  h <- ghost_harness()
  h$restore$session_started(id = "p")
  h$restore$note_state("p", "hidden")
  h$advance(120)
  h$restore$note_state("p", "visible")                          # counts as heard from
  h$advance(30)
  expect_identical(h$reopened, 0L)
  h$advance(1 + 4)
  expect_identical(h$reopened, 1L)
})

test_that("a hidden ghost does not hold the restore after the live page leaves for 10 min", {
  h <- ghost_harness()
  h$restore$session_started(id = "ghost")
  h$restore$note_state("ghost", "hidden")
  h$restore$session_started(id = "live")
  h$advance(10); h$restore$note_ping("live")
  h$restore$session_ended(NULL, id = "live")
  expect_false("page_left" %in% h$events())                     # the hidden page may still be there
  h$advance(601 + 4)
  expect_true("page_left" %in% h$events())
  expect_identical(h$reopened, 1L)
})

test_that("page_state for an unknown session or a bad value is ignored", {
  h <- ghost_harness()
  h$restore$session_started(id = "p")
  expect_silent(h$restore$note_state("nope", "hidden"))
  expect_silent(h$restore$note_state("p", NA_character_))
  h$advance(31 + 4)
  expect_identical(h$reopened, 1L)                              # still the short limit
})

test_that("the restore target carries when the page last reported its view", {
  h <- ghost_harness()
  h$restore$session_started(id = "p")
  h$restore$note_view(list(threadId = "t_1", project = "/x"))
  viewed_at <- h$clock
  h$advance(31 + 4)                                             # silent, then ask
  expect_identical(h$reopened, 1L)
  target <- h$restore$session_started(id = "q")
  expect_identical(target$threadId, "t_1")
  expect_identical(target$at, viewed_at)
})

# 0.5.9.9010: the page's unload beacon, the shorter hidden-page limit and the open
# count of sessions taken as gone (Job log 2026-12-23: the Viewer frame was torn
# down 11 ms after the page went hidden, with the WebSocket already closed; the Job
# never saw the session end and waited out the 10 min hidden limit).

beacon_req <- function(body = NULL, method = "POST", length = NULL) {
  raw_body <- if (is.null(body)) raw() else charToRaw(body)
  pos <- 0L
  input <- list(read = function(n) {
    if (pos >= length(raw_body)) return(raw())
    out <- raw_body[seq.int(pos + 1L, min(length(raw_body), pos + n))]
    pos <<- pos + length(out)
    out
  })
  list(REQUEST_METHOD = method, CONTENT_LENGTH = as.character(length %||% length(raw_body)),
       rook.input = input)
}

test_that("the beacon filter accepts only a small POST with the right token", {
  filter_of <- getFromNamespace(".viewer_restore_beacon_filter", "shinyAssistantUI")
  seen <- character()
  f <- filter_of("abc123", function(reason) seen <<- c(seen, reason))
  expect_identical(f(NULL, beacon_req('{"token":"abc123"}', method = "GET"))$status, 405L)
  expect_identical(f(NULL, beacon_req('{"token":"abc124","reason":"ide_unload"}'))$status, 403L)
  expect_identical(f(NULL, beacon_req('{"reason":"ide_unload"}'))$status, 403L)
  expect_identical(f(NULL, beacon_req("not json"))$status, 403L)
  expect_identical(f(NULL, beacon_req(strrep("x", 2000)))$status, 413L)
  expect_identical(f(NULL, beacon_req('{"token":"abc123"}', length = 5000))$status, 413L)
  expect_length(seen, 0L)
  expect_identical(f(NULL, beacon_req('{"token":"abc123","reason":"ide_unload"}'))$status, 204L)
  expect_identical(f(NULL, beacon_req('{"token":"abc123","reason":"whatever"}'))$status, 204L)
  expect_identical(seen, c("ide_unload", "page_hide"))
})

test_that("a filter without a token rejects everything", {
  filter_of <- getFromNamespace(".viewer_restore_beacon_filter", "shinyAssistantUI")
  f <- filter_of(NULL, function(reason) stop("must not run"))
  expect_identical(f(NULL, beacon_req('{"token":""}'))$status, 403L)
})

test_that("the bound page gets a beacon URL and token; a valid beacon ends its session once", {
  make <- getFromNamespace(".new_viewer_restore", "shinyAssistantUI")
  bind <- getFromNamespace(".bind_viewer_restore", "shinyAssistantUI")
  clock <- 100
  timers <- list()
  logged <- list()
  restore <- make(reopen = function() NULL, notify = function(text) NULL,
                  schedule = function(callback, delay) {
                    timers[[length(timers) + 1L]] <<- list(callback = callback, delay = delay)
                    function() NULL
                  },
                  now = function() clock, heartbeat_secs = 15, beacon_token = "feedc0de",
                  log_event = function(event, ...) logged[[length(logged) + 1L]] <<- c(list(event = event), list(...)))
  filter <- NULL
  config <- NULL
  shiny::testServer(function(input, output, session) {
    config <<- bind(restore, session, "chat_input", now = function() clock,
                    register = function(name, f) { filter <<- f; paste0("session/x/dataobj/", name) })
  }, {
    expect_identical(restore$snapshot()$open_sessions, 1L)
    expect_identical(filter(NULL, beacon_req('{"token":"feedc0de","reason":"page_hide"}'))$status, 204L)
    expect_identical(restore$snapshot()$open_sessions, 0L)
    expect_identical(filter(NULL, beacon_req('{"token":"feedc0de"}'))$status, 204L)  # repeat: no effect
  })
  expect_identical(config$beacon, list(url = "session/x/dataobj/aui_page_beacon", token = "feedc0de"))
  events <- vapply(logged, `[[`, "", "event")
  expect_identical(sum(events == "page_left"), 1L)
  expect_identical(sum(events == "page_end"), 1L)            # the later Shiny end is ignored
  end <- Filter(function(e) identical(e$event, "page_end"), logged)[[1]]
  expect_identical(end$reason, "beacon_page_hide")
  left <- Filter(function(e) identical(e$event, "page_left"), logged)[[1]]
  expect_identical(left$reason, "last_page")
})

test_that("no beacon when the session cannot register an endpoint", {
  make <- getFromNamespace(".new_viewer_restore", "shinyAssistantUI")
  bind <- getFromNamespace(".bind_viewer_restore", "shinyAssistantUI")
  restore <- make(reopen = function() NULL, notify = function(text) NULL,
                  schedule = function(callback, delay) function() NULL, beacon_token = "feedc0de")
  config <- NULL
  shiny::testServer(function(input, output, session) {
    config <<- bind(restore, session, "chat_input", register = function(name, f) stop("no"))
  }, {})
  expect_null(config$beacon)
})

test_that("a beaconed page that pings again counts as open and stops the asks", {
  h <- ghost_harness()
  h$restore$session_started(id = "p")
  h$restore$session_ended("ide_unload", id = "p", via = "beacon")
  expect_identical(h$restore$snapshot()$open_sessions, 0L)
  h$advance(4)
  expect_identical(h$reopened, 1L)
  h$restore$note_ping("p")
  expect_identical(h$restore$snapshot()$open_sessions, 1L)
  stops <- Filter(function(e) identical(e$event, "viewer_restore_stop"), h$log)
  expect_identical(stops[[1]]$reason, "page_alive")
  h$restore$session_ended(NULL, id = "p")                    # its Shiny session ends later
  expect_identical(h$restore$snapshot()$open_sessions, 0L)
})

test_that("a hidden page is taken for silent after max(3 heartbeats, 180 s)", {
  h <- ghost_harness()
  h$restore$session_started(id = "p")
  h$restore$note_state("p", "hidden")
  h$advance(179)
  expect_identical(h$reopened, 0L)
  h$advance(2 + 4)
  expect_identical(h$reopened, 1L)
  left <- Filter(function(e) identical(e$event, "page_left"), h$log)
  expect_identical(left[[1]]$reason, "silent")
})

test_that("the hidden limit follows the option and never drops below 3 heartbeats", {
  get_secs <- getFromNamespace(".viewer_restore_hidden_silent_secs", "shinyAssistantUI")
  withr::local_options(shinyAssistantUI.hidden_silent_secs = 60)
  expect_identical(get_secs(), 60)
  withr::local_options(shinyAssistantUI.hidden_silent_secs = "bad")
  expect_identical(get_secs(), 180)
  make <- getFromNamespace(".new_viewer_restore", "shinyAssistantUI")
  clock <- 0; due <- NULL
  r <- make(reopen = function() NULL, notify = function(text) NULL,
            schedule = function(callback, delay) { due <<- delay; function() NULL },
            now = function() clock, heartbeat_secs = 30, hidden_silent_secs = 10)
  r$session_started(id = "p")
  r$note_state("p", "hidden")
  expect_identical(due, 3 * 30 + 1)
})

test_that("sessions taken for silent leave the open count, and their late end is ignored", {
  h <- ghost_harness()
  for (id in c("g1", "g2", "g3")) h$restore$session_started(id = id)
  h$restore$session_started(id = "live")
  for (i in 1:3) { h$advance(10); h$restore$note_ping("live") }
  h$advance(5)
  h$restore$note_ping("live")                                # the check after 31 s pruned the ghosts
  expect_identical(h$restore$snapshot()$open_sessions, 1L)
  ends <- Filter(function(e) identical(e$event, "page_end"), h$log)
  expect_identical(vapply(ends, `[[`, "", "reason"), rep("silent", 3))
  h$restore$session_ended(NULL, id = "g1")                   # a ghost's Shiny end finally arrives
  expect_identical(h$restore$snapshot()$open_sessions, 1L)
  expect_false("page_left" %in% h$events())
  h$restore$session_ended(NULL, id = "live")
  expect_identical(h$restore$snapshot()$open_sessions, 0L)
  expect_true("page_left" %in% h$events())
})

# 0.5.8.9039: the main session notices a Background Job that stopped answering
# (its R loop busy or stuck) from the Viewer-restore watcher it already runs. The
# heavy checks run every 15 s: the instance file's refresh is older than
# max(180 s, 3 x refresh period), or the live Job's own 127.0.0.1 port gives no
# HTTP answer within 3 s (non-blocking probe, checked on later ticks). It says so
# once per Job, writes a lifecycle event, and never stops the Job.

watchdog_harness <- function(record, probe_result = "ok") {
  h <- new.env(parent = emptyenv())
  h$clock <- 1000
  h$record <- record
  h$notes <- character()
  h$events <- list()
  h$opened <- 0L
  h$closed <- 0L
  h$result <- probe_result
  h$alive <- TRUE
  h$dog <- shinyAssistantUI:::.new_job_watchdog(
    read_record = function() h$record,
    log_event = function(event, ...) h$events[[length(h$events) + 1L]] <- c(list(event = event), list(...)),
    notify = function(text) h$notes <- c(h$notes, text),
    now = function() h$clock,
    pid_alive = function(record) h$alive,
    probe_open = function(host, port) {
      h$opened <- h$opened + 1L
      list(poll = function() h$result, close = function() h$closed <- h$closed + 1L)
    },
    refresh_secs = 60
  )
  h$run <- function(secs) for (i in seq_len(secs)) { h$clock <- h$clock + 1; h$dog$tick() }
  h
}

fresh_record <- function(clock) list(
  pid = 4242L, host = "127.0.0.1", port = 5100L, host_id = shinyAssistantUI:::.aui_host_id(),
  updated_at = format(as.POSIXct(clock, origin = "1970-01-01", tz = "UTC"), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
)

test_that("heavy checks run every 15 s only", {
  h <- watchdog_harness(fresh_record(1000))
  h$run(15)
  expect_identical(h$opened, 1L)    # first tick probes
  h$run(1)
  expect_identical(h$opened, 2L)
  h$run(30)
  expect_identical(h$opened, 4L)
  expect_length(h$notes, 0L)
})

test_that("no HTTP answer within 3 s: one message, one event, Job left running", {
  h <- watchdog_harness(fresh_record(1000), probe_result = "wait")
  h$run(3)
  expect_length(h$notes, 0L)
  h$run(1)
  expect_length(h$notes, 1L)
  expect_match(h$notes[[1]], "^\\[ADDIN\\] [0-9:]{8} The addin Background Job \\(pid 4242, port 5100\\) is not responding")
  expect_match(h$notes[[1]], "shinyAssistantUI::addin_status\\(\\)")
  expect_match(h$notes[[1]], "Background Jobs pane")
  expect_identical(h$events[[1]]$event, "job_not_responding")
  expect_identical(h$events[[1]]$reason, "no_http_answer")
  expect_identical(h$closed, 1L)
  expect_true(h$dog$unresponsive())
  h$run(60)
  expect_length(h$notes, 1L)          # same Job: said once
  expect_length(h$events, 1L)
  expect_gte(h$opened, 4L)            # still probed every 15 s to see it come back
  h$result <- "ok"
  h$run(15)
  expect_false(h$dog$unresponsive())
  expect_identical(h$events[[2]]$event, "job_responding")
  h$result <- "wait"
  h$run(30)
  expect_length(h$notes, 1L)          # still not repeated
})

test_that("a stale instance refresh counts as not responding", {
  h <- watchdog_harness(fresh_record(1000 - 181))
  h$run(1)
  expect_identical(h$events[[1]]$event, "job_not_responding")
  expect_identical(h$events[[1]]$reason, "stale_heartbeat")
  expect_identical(shinyAssistantUI:::.job_watchdog_stale_secs(60), 180)
  expect_identical(shinyAssistantUI:::.job_watchdog_stale_secs(100), 300)
})

test_that("a Job whose process is gone, or on another host, is not judged here", {
  h <- watchdog_harness(fresh_record(1000 - 500), probe_result = "wait")
  h$alive <- FALSE
  h$run(20)
  expect_length(h$events, 0L)
  expect_identical(h$opened, 0L)
  remote <- fresh_record(1000); remote$host_id <- "pod-b/pid:[1]"
  r <- watchdog_harness(remote, probe_result = "wait")
  r$run(20)
  expect_length(r$events, 0L)
  expect_identical(r$opened, 0L)
})

test_that("the non-blocking probe sees an answer from a real local server", {
  skip_if_not_installed("httpuv")
  app <- list(call = function(req) list(status = 404L, headers = list(), body = ""))
  port <- httpuv::randomPort()
  server <- httpuv::startServer("127.0.0.1", port, app)
  on.exit(httpuv::stopServer(server), add = TRUE)
  probe <- shinyAssistantUI:::.job_watchdog_probe_open("127.0.0.1", port)
  on.exit(probe$close(), add = TRUE)
  started <- Sys.time()
  first <- probe$poll()
  expect_lt(as.numeric(difftime(Sys.time(), started, units = "secs")), 0.5)
  result <- first
  deadline <- Sys.time() + 3
  while (identical(result, "wait") && Sys.time() < deadline) {
    later::run_now(0.05); httpuv::service(10); result <- probe$poll()
  }
  expect_identical(result, "ok")
})

test_that("the watcher runs the watchdog and keeps going while the Job is stuck", {
  path <- file.path(withr::local_tempdir(), "claude-chat-x.log.viewer-request")
  queue <- list()
  sched <- function(callback, delay) queue[[length(queue) + 1L]] <<- callback
  ticks <- 0L
  dog <- list(tick = function() ticks <<- ticks + 1L, unresponsive = function() TRUE,
              running = function() TRUE)
  expect_true(shinyAssistantUI:::.watch_viewer_restore(
    path, "http://127.0.0.1:1/", show = function(u) NULL, alive = function() FALSE,
    alive_every = 2L, schedule = sched, watchdog = dog))
  for (i in 1:10) { cb <- queue[[1]]; queue[[1]] <- NULL; cb() }
  expect_identical(ticks, 10L)
  expect_true(exists(path, envir = shinyAssistantUI:::.viewer_restore_watchers))
  rm(list = path, envir = shinyAssistantUI:::.viewer_restore_watchers)
})

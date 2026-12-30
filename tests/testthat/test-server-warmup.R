fake_warmup_callbacks <- function(log) {
  function(thread_id, run_id = NULL, project = NULL, queued_ms = 0) {
    list(
      on_warming = function(active, resuming = FALSE) {
        log$events <- c(log$events, paste0(thread_id, ":", active))
      },
      on_commands = function(...) NULL
    )
  }
}

run_later_until <- function(condition, secs = 2) {
  deadline <- Sys.time() + secs
  while (!condition() && Sys.time() < deadline) later::run_now(0.02)
  condition()
}

test_that(".new_warmup_pump warms queued threads once and in order", {
  log <- new.env()
  log$events <- character()
  log$calls <- character()
  pump <- .new_warmup_pump(
    warmup_fn = function(thread_id, project = NULL, on_commands = NULL) {
      log$calls <- c(log$calls, paste0(thread_id, "@", project %||% ""))
      TRUE
    },
    allow_warmup = TRUE,
    scheduler_busy = function() FALSE,
    make_callbacks = fake_warmup_callbacks(log)
  )

  expect_true(pump$schedule("t1", project = "/p1"))
  expect_false(pump$schedule("t1"))
  expect_true(pump$schedule("t2"))
  expect_true(run_later_until(function() length(log$calls) == 2L))
  expect_identical(log$calls, c("t1@/p1", "t2@"))
  expect_true(run_later_until(function() identical(pump$state()$states$t2, "warmed")))
  expect_identical(pump$state()$states$t1, "warmed")
  expect_null(pump$current_thread())
  expect_false(pump$schedule("t1"))
  expect_false(pump$cancel("t1"))
  pump$close()
  expect_true(pump$state()$closed)
  expect_false(pump$schedule("t3"))
})

test_that(".new_warmup_pump waits while the scheduler is busy and cancels pending promises", {
  log <- new.env()
  log$events <- character()
  log$cancelled <- 0L
  busy <- TRUE
  pump <- .new_warmup_pump(
    warmup_fn = function(thread_id, project = NULL, on_commands = NULL) {
      p <- promises::promise(function(resolve, reject) NULL)
      attr(p, "cancel") <- function() log$cancelled <- log$cancelled + 1L
      p
    },
    allow_warmup = TRUE,
    scheduler_busy = function() busy,
    make_callbacks = fake_warmup_callbacks(log)
  )

  pump$schedule("t1")
  later::run_now(0.1)
  expect_null(pump$current_thread())
  expect_identical(pump$state()$queue, "t1")

  busy <- FALSE
  expect_true(run_later_until(function() identical(pump$current_thread(), "t1")))
  # Wait for the yielded call to hand over its cancel hook.
  run_later_until(function() FALSE, secs = 0.2)
  expect_true(pump$cancel("t1"))
  expect_identical(log$cancelled, 1L)
  expect_null(pump$current_thread())
  expect_null(pump$state()$states$t1)
  expect_identical(tail(log$events, 1L), "t1:FALSE")
  pump$close()
})

test_that(".new_warmup_pump honours allow_warmup = FALSE", {
  pump <- .new_warmup_pump(
    warmup_fn = function(...) TRUE,
    allow_warmup = FALSE,
    scheduler_busy = function() FALSE,
    make_callbacks = fake_warmup_callbacks(new.env())
  )
  expect_false(pump$schedule("t1"))
  expect_identical(pump$state()$queue, character())
})

# 0.5.8.9048: main-loop stall recorder (R/stall-recorder.R).

local_stall_log <- function(env = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = env)
  log <- file.path(dir, "claude-workspace-test.log")
  rows <- new.env()
  rows$events <- list()
  shinyAssistantUI:::.aui_stall_configure(log, on_stall = function(duration_ms, category) {
    rows$events[[length(rows$events) + 1L]] <- list(duration_ms = duration_ms, category = category)
  }, profile = FALSE)
  withr::defer(shinyAssistantUI:::.aui_stall_disable(), envir = env)
  list(log = log, stall = paste0(log, ".stall"), rows = rows)
}

test_that("nothing is recorded before the recorder is configured", {
  shinyAssistantUI:::.aui_stall_disable()
  expect_identical(shinyAssistantUI:::.aui_timed("x", 1 + 1), 2)
  expect_false(shinyAssistantUI:::.aui_stall_note_lag(5))
})

test_that("timed calls land in a ring of the last 64", {
  ctx <- local_stall_log()
  for (i in seq_len(70)) shinyAssistantUI:::.aui_timed(paste0("call_", i), NULL)
  recent <- shinyAssistantUI:::.aui_stall_recent()
  expect_identical(nrow(recent), 64L)
  expect_identical(recent$label[[1L]], "call_7")
  expect_identical(recent$label[[64L]], "call_70")
  expect_true(all(recent$duration >= 0))
})

test_that("a blocking call is named in the stall log and the lifecycle row", {
  ctx <- local_stall_log()
  shinyAssistantUI:::.aui_timed("quick_read", NULL)
  shinyAssistantUI:::.aui_timed("blocking_git", Sys.sleep(2.2))
  # The guard tick after the block was 2.3 s late.
  expect_true(shinyAssistantUI:::.aui_stall_note_lag(2.3))
  expect_true(file.exists(ctx$stall))
  lines <- readLines(ctx$stall)
  expect_match(lines[[1L]], "^stall at=\\S+Z lag_ms=2300 threshold_ms=2000 n=1 category=blocking_git$")
  hit <- grep("blocking_git$", lines[-1L], value = TRUE)
  expect_length(hit, 1L)
  expect_match(hit, "^  \\* start=\\S+ ms=2[0-9]{3} blocking_git$")
  expect_length(ctx$rows$events, 1L)
  expect_identical(ctx$rows$events[[1L]]$category, "blocking_git")
  expect_identical(ctx$rows$events[[1L]]$duration_ms, 2300)
})

test_that("short lags do not write and a call still running is listed", {
  ctx <- local_stall_log()
  expect_false(shinyAssistantUI:::.aui_stall_note_lag(1.5))
  expect_false(file.exists(ctx$stall))
  token <- shinyAssistantUI:::.aui_stall_enter("still_running")
  expect_true(shinyAssistantUI:::.aui_stall_note_lag(3))
  shinyAssistantUI:::.aui_stall_leave(token)
  lines <- readLines(ctx$stall)
  expect_true(any(grepl("^  running still_running since=", lines)))
  expect_match(lines[[1L]], "category=still_running$")
})

test_that("labels never carry free text", {
  expect_identical(shinyAssistantUI:::.aui_stall_label("a b/c\"d"), "a_b_c_d")
  expect_identical(nchar(shinyAssistantUI:::.aui_stall_label(strrep("x", 200))), 64L)
})

test_that("the threshold option is honoured", {
  ctx <- local_stall_log()
  withr::local_options(shinyAssistantUI.stall_threshold_secs = 5)
  expect_false(shinyAssistantUI:::.aui_stall_note_lag(3))
  expect_true(shinyAssistantUI:::.aui_stall_note_lag(6))
})

test_that("the optional elapsed profile keeps the interval of the first stall", {
  dir <- withr::local_tempdir()
  log <- file.path(dir, "job.log")
  shinyAssistantUI:::.aui_stall_configure(log, on_stall = function(...) NULL, profile = TRUE)
  withr::defer(shinyAssistantUI:::.aui_stall_disable())
  expect_true(file.exists(paste0(log, ".stall.prof.tmp")))
  expect_false(shinyAssistantUI:::.aui_stall_note_lag(0.1))   # tick without stall: restart
  until <- Sys.time() + 0.3
  while (Sys.time() < until) NULL
  expect_true(shinyAssistantUI:::.aui_stall_note_lag(2.5))
  expect_true(file.exists(paste0(log, ".stall.prof")))
  expect_false(file.exists(paste0(log, ".stall.prof.tmp")))
  expect_match(readLines(paste0(log, ".stall"))[[1L]], "profile=job.log.stall.prof$")
  # one capture per Job: the next stall has no profile
  expect_true(shinyAssistantUI:::.aui_stall_note_lag(2.5))
  expect_false(grepl("profile=", tail(grep("^stall", readLines(paste0(log, ".stall")), value = TRUE), 1L)))
})

test_that("a late memory guard tick reaches the recorder", {
  ctx <- local_stall_log()
  now <- 100
  timers <- list()
  guard <- shinyAssistantUI:::.new_memory_pressure_guard(
    sample = function() list(available = FALSE),
    busy_snapshot = function() list(),
    gc_full = function() NULL,
    schedule = function(callback, delay) {
      timers[[length(timers) + 1L]] <<- callback
      function() NULL
    },
    config = list(enabled = TRUE, idle_interval = 5, active_interval = 1),
    clock = function() now
  )
  guard$start()
  timers[[1L]]()            # tick 0 runs on time and schedules the next for t = 105
  now <- 108                # fires 3 s late
  timers[[length(timers)]]()
  expect_length(ctx$rows$events, 1L)
  expect_identical(ctx$rows$events[[1L]]$duration_ms, 3000)
})

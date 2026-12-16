# 0.5.8.9056: idle reclaim never closes a CLI with unattended work
# (R/cli-idle-unattended.R).

unattended_snapshot <- function(types) {
  structure(list(subtype = "background_tasks_changed", data = list(
    tasks = lapply(seq_along(types), function(i) list(task_id = paste0("t", i), task_type = types[[i]]))
  )), class = "SystemMessage")
}
unattended_use <- function(id, name, input) {
  structure(list(content = list(structure(list(type = "tool_use", id = id, name = name, input = input),
                                          class = "ToolUseBlock"))), class = "AssistantMessage")
}
unattended_result <- function(id, text, is_error = FALSE) {
  structure(list(content = list(structure(list(type = "tool_result", tool_use_id = id,
                                               content = text, is_error = is_error),
                                          class = "ToolResultBlock"))), class = "UserMessage")
}

test_that("the CLI's background task snapshot counts shells, monitors and agents", {
  tracker <- .new_claude_unattended_tracker()
  expect_false(tracker$busy())
  tracker$observe(unattended_snapshot(c("local_bash", "local_bash", "local_agent", "local_workflow")))
  expect_identical(tracker$active(), list(shells = 2L, agents = 1L, other = 1L, scheduled = 0L))
  expect_true(tracker$busy())
  tracker$observe(unattended_snapshot(character(0)))
  expect_false(tracker$busy())
})

test_that("a CronCreate counts until its CronDelete; failed calls never count", {
  tracker <- .new_claude_unattended_tracker()
  tracker$observe(unattended_use("u1", "CronCreate", list(cron = "*/5 * * * *", prompt = "x")))
  expect_false(tracker$busy())  # no result yet
  tracker$observe(unattended_result("u1", "Scheduled recurring job ab12cd34 (every 5 minutes)."))
  expect_identical(tracker$active()$scheduled, 1L)
  tracker$observe(unattended_use("u2", "CronCreate", list(cron = "0 9 * * *", prompt = "y")))
  tracker$observe(unattended_result("u2", "boom", is_error = TRUE))
  expect_identical(tracker$active()$scheduled, 1L)
  tracker$observe(unattended_use("u3", "CronDelete", list(id = "zzzz")))
  tracker$observe(unattended_result("u3", "No scheduled job with id 'zzzz'", is_error = TRUE))
  expect_identical(tracker$active()$scheduled, 1L)
  tracker$observe(unattended_use("u4", "CronDelete", list(id = "ab12cd34")))
  tracker$observe(unattended_result("u4", "Cancelled job ab12cd34."))
  expect_false(tracker$busy())
})

test_that("a job without a readable id is dropped by the next CronDelete", {
  tracker <- .new_claude_unattended_tracker()
  tracker$observe(unattended_use("u1", "CronCreate", list(cron = "*/5 * * * *")))
  tracker$observe(unattended_result("u1", "ok"))
  tracker$observe(unattended_use("u2", "CronDelete", list(id = "whatever")))
  tracker$observe(unattended_result("u2", "Cancelled."))
  expect_false(tracker$busy())
})

test_that("recurring crons end after cli_idle_schedule_max_days", {
  withr::local_options(shinyAssistantUI.cli_idle_schedule_max_days = 2)
  tracker <- .new_claude_unattended_tracker()
  t0 <- as.POSIXct("2026-12-16 20:00:00")
  tracker$observe(unattended_use("u1", "CronCreate", list(cron = "*/5 * * * *", recurring = TRUE)), now = t0)
  tracker$observe(unattended_result("u1", "Scheduled recurring job j1"), now = t0)
  expect_true(tracker$busy(now = t0 + 47 * 3600))
  expect_false(tracker$busy(now = t0 + 49 * 3600))
})

test_that("a one-shot cron ends 30 minutes after the time it pins", {
  t0 <- as.POSIXct("2026-12-16 20:00:00")
  due <- .claude_cron_one_shot_due("30 3 17 12 *", from = t0)
  expect_equal(as.numeric(due), as.numeric(as.POSIXct("2026-12-17 03:30:00")))
  expect_equal(as.numeric(.claude_cron_one_shot_due("0 1 1 1 *", from = t0)),
               as.numeric(as.POSIXct("2027-01-01 01:00:00")))
  expect_null(.claude_cron_one_shot_due("*/5 * * * *", from = t0))
  expect_null(.claude_cron_one_shot_due("bad", from = t0))
  tracker <- .new_claude_unattended_tracker()
  tracker$observe(unattended_use("u1", "CronCreate", list(cron = "30 3 17 12 *", recurring = FALSE)), now = t0)
  tracker$observe(unattended_result("u1", "Scheduled one-shot task j2"), now = t0)
  expect_true(tracker$busy(now = as.POSIXct("2026-12-17 03:50:00")))
  expect_false(tracker$busy(now = as.POSIXct("2026-12-17 04:05:00")))
})

test_that("ScheduleWakeup counts until its delay passes; a later one replaces it; stop ends it", {
  t0 <- as.POSIXct("2026-12-16 20:00:00")
  tracker <- .new_claude_unattended_tracker()
  tracker$observe(unattended_use("w1", "ScheduleWakeup", list(delaySeconds = 3600, prompt = "p")), now = t0)
  tracker$observe(unattended_result("w1", "Scheduled."), now = t0)
  expect_identical(tracker$active(now = t0)$scheduled, 1L)
  expect_true(tracker$busy(now = t0 + 3600 + 29 * 60))
  expect_false(tracker$busy(now = t0 + 3600 + 31 * 60))
  tracker$observe(unattended_use("w2", "ScheduleWakeup", list(delaySeconds = 60)), now = t0)
  tracker$observe(unattended_result("w2", "Scheduled."), now = t0)
  tracker$observe(unattended_use("w3", "ScheduleWakeup", list(delaySeconds = 600)), now = t0)
  tracker$observe(unattended_result("w3", "Scheduled."), now = t0)
  expect_identical(tracker$active(now = t0)$scheduled, 1L)
  tracker$observe(unattended_use("w4", "ScheduleWakeup", list(stop = TRUE)), now = t0)
  tracker$observe(unattended_result("w4", "Stopped."), now = t0)
  expect_false(tracker$busy(now = t0))
})

test_that("clear forgets everything", {
  tracker <- .new_claude_unattended_tracker()
  tracker$observe(unattended_snapshot("local_bash"))
  tracker$observe(unattended_use("u1", "CronCreate", list(cron = "*/5 * * * *")))
  tracker$observe(unattended_result("u1", "Scheduled recurring job j1"))
  tracker$clear()
  expect_false(tracker$busy())
})

unattended_client <- function() {
  env <- new.env(); env$disconnects <- 0L
  env$disconnect <- function() { env$disconnects <- env$disconnects + 1L; invisible(NULL) }
  env
}

test_that("reclaim keeps a CLI with a running shell or a cron, and closes it once they end", {
  withr::local_options(shinyAssistantUI.cli_idle_minutes = 1)
  handler <- make_claude_handler(session_map_path = tempfile(fileext = ".rds"))
  withr::defer(attr(handler, "cleanup")())
  dispatch <- attr(handler, ".dispatch_idle_event")
  long_ago <- Sys.time() - 120 * 60
  attr(handler, ".register_client")("shell", unattended_client())
  attr(handler, ".register_client")("cron", unattended_client())
  attr(handler, ".register_client")("plain", unattended_client())
  dispatch("shell", unattended_snapshot(c("local_bash", "local_bash")))
  dispatch("cron", unattended_use("u1", "CronCreate", list(cron = "0 */2 * * *")))
  dispatch("cron", unattended_result("u1", "Scheduled recurring job c1"))
  for (tid in c("shell", "cron", "plain")) attr(handler, ".touch_client")(tid, long_ago)
  expect_message(closed <- attr(handler, ".reap_idle_clients")(), "closed the idle")
  expect_identical(closed, "plain")
  expect_true(attr(handler, ".has_client")("shell"))
  expect_true(attr(handler, ".has_client")("cron"))
  # Busy threads count as active, so they need a full idle period after the work ends.
  snapshot <- attr(handler, ".clients_snapshot")()
  expect_true(all(vapply(snapshot, `[[`, logical(1), "busy")))
  dispatch("shell", unattended_snapshot(character(0)))
  dispatch("cron", unattended_use("u2", "CronDelete", list(id = "c1")))
  dispatch("cron", unattended_result("u2", "Cancelled job c1."))
  expect_length(attr(handler, ".reap_idle_clients")(), 0L)
  for (tid in c("shell", "cron")) attr(handler, ".touch_client")(tid, long_ago)
  expect_message(closed <- attr(handler, ".reap_idle_clients")(), "closed the idle")
  expect_setequal(closed, c("shell", "cron"))
  later::run_now(0.2)
})

test_that("the exit note says how the CLI ended", {
  expect_match(.claude_cli_exit_note(list(exit_code = 1L, signal = NULL)), "exit code 1")
  expect_match(.claude_cli_exit_note(list(exit_code = NULL, signal = 9L)), "signal 9, possibly out of memory")
  expect_match(.claude_cli_exit_note(list(exit_code = NULL, signal = NULL)), "ended by itself\\. The next")
  expect_identical(.claude_client_exit_status(new.env()), list(exit_code = NULL, signal = NULL))
  proc <- processx::process$new("sh", c("-c", "exit 3"))
  proc$wait(5000)
  client <- local({
    transport <- new.env(); transport$.__enclos_env__ <- list(private = list(proc = proc))
    client <- new.env(); client$.__enclos_env__ <- list(private = list(transport = transport))
    client
  })
  expect_identical(.claude_client_exit_status(client), list(exit_code = 3L, signal = NULL))
  proc <- processx::process$new("sleep", "30")
  proc$kill()
  proc$wait(5000)
  client$.__enclos_env__$private$transport$.__enclos_env__$private$proc <- proc
  expect_identical(.claude_client_exit_status(client)$signal, 9L)
})

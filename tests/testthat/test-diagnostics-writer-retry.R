# 0.5.8.9039: the diagnostics writer no longer turns itself off for good when the
# retention lock is held by another process. It backs off and retries for up to
# 60 s; a disable is reported to the main process (lifecycle log, [ADDIN] line,
# Settings) instead of passing silently.

retry_config <- function(root) {
  shinyAssistantUI:::.normalize_diagnostics_config(
    list(enabled = TRUE, directory = root, buffer_max_events = 1000L,
         max_file_bytes = 10485760L, retention_max_bytes = 52428800,
         retention_seconds = 604800),
    sample_uniform = function() 0
  )
}

test_that("a held retention lock delays the first write instead of disabling", {
  root <- tempfile("writer-retry-"); dir.create(root, mode = "0700")
  on.exit(unlink(root, recursive = TRUE, force = TRUE), add = TRUE)
  clock <- 100; statuses <- character(); warned <- character()
  writer <- shinyAssistantUI:::.new_diagnostics_writer(
    retry_config(root), schedule = NULL, warn = function(category) warned <<- c(warned, category),
    elapsed = function() 0, retry_clock = function() clock,
    on_status = function(status) statuses <<- c(statuses, status)
  )
  lock <- shinyAssistantUI:::.diagnostics_retention_lock_acquire(root)
  expect_true(writer$write_event("backend", "chunk_summary", list(count = 1, bytes = 2)))
  expect_false(writer$flush())
  expect_true(writer$snapshot()$enabled)
  expect_identical(writer$snapshot()$status, "busy")
  expect_identical(writer$snapshot()$buffered_events, 1L)
  due <- writer$retry_at()
  expect_true(is.numeric(due) && due > clock)
  expect_false(writer$flush())            # not due yet: nothing tried
  shinyAssistantUI:::.diagnostics_retention_lock_release(lock)
  clock <- due
  expect_true(writer$flush())
  expect_identical(writer$snapshot()$written_events, 1)
  expect_null(writer$retry_at())
  expect_identical(statuses, c("busy", "ok"))
  expect_length(warned, 0L)
  writer$close()
})

test_that("the writer gives up after 60 s of a held lock and says why", {
  root <- tempfile("writer-giveup-"); dir.create(root, mode = "0700")
  on.exit(unlink(root, recursive = TRUE, force = TRUE), add = TRUE)
  clock <- 0; warned <- character()
  writer <- shinyAssistantUI:::.new_diagnostics_writer(
    retry_config(root), schedule = NULL, warn = function(category) warned <<- c(warned, category),
    elapsed = function() 0, retry_clock = function() clock
  )
  lock <- shinyAssistantUI:::.diagnostics_retention_lock_acquire(root)
  on.exit(shinyAssistantUI:::.diagnostics_retention_lock_release(lock), add = TRUE)
  writer$write_event("backend", "chunk_summary", list(count = 1, bytes = 2))
  for (i in 1:40) {
    writer$flush()
    if (!writer$snapshot()$enabled) break
    clock <- writer$retry_at() %||% clock
  }
  expect_false(writer$snapshot()$enabled)
  expect_identical(warned, "busy")
  expect_gte(clock, 60)
  expect_lt(clock, 70)
})

test_that("the isolated writer writes once a held lock is released", {
  skip_if_not_installed("callr")
  skip_if_not(identical(shinyAssistantUI:::.worker_supervision_capability()$category, "ok"))
  root <- tempfile("isolated-retry-"); dir.create(root, mode = "0700")
  on.exit(unlink(root, recursive = TRUE, force = TRUE), add = TRUE)
  lock <- shinyAssistantUI:::.diagnostics_retention_lock_acquire(root)
  writer <- shinyAssistantUI:::.new_isolated_diagnostics_writer(retry_config(root), schedule = NULL)
  on.exit(writer$close(), add = TRUE)
  expect_true(writer$write_event("backend", "chunk_summary", list(count = 1, bytes = 2)))
  expect_true(writer$drain_now())
  deadline <- Sys.time() + 5
  while (!identical(writer$snapshot()$category, "busy") && Sys.time() < deadline) Sys.sleep(0.05)
  expect_identical(writer$snapshot()$category, "busy")
  shinyAssistantUI:::.diagnostics_retention_lock_release(lock)
  logs <- function() list.files(root, pattern = "^diag-v1-.*\\.jsonl$", full.names = TRUE)
  deadline <- Sys.time() + 10
  while (!(length(logs()) && any(file.size(logs()) > 0)) && Sys.time() < deadline) Sys.sleep(0.1)
  expect_true(any(file.size(logs()) > 0))
  expect_identical(writer$snapshot()$category, "ok")
})

test_that("a worker that gave up is reported with its reason", {
  disabled <- character()
  root <- tempfile("isolated-dead-"); dir.create(root, mode = "0700")
  on.exit(unlink(root, recursive = TRUE, force = TRUE), add = TRUE)
  skip_if_not_installed("callr")
  skip_if_not(identical(shinyAssistantUI:::.worker_supervision_capability()$category, "ok"))
  writer <- shinyAssistantUI:::.new_isolated_diagnostics_writer(
    retry_config(root), schedule = NULL,
    on_disable = function(category) disabled <<- c(disabled, category)
  )
  on.exit(writer$close(), add = TRUE)
  writeLines("failed=write", file.path(root, writer$snapshot()$state_name))
  tools::pskill(writer$snapshot()$worker_pid, tools::SIGKILL)
  deadline <- Sys.time() + 5
  while (writer$snapshot()$worker_alive && Sys.time() < deadline) Sys.sleep(0.05)
  snap <- writer$snapshot()
  expect_false(snap$enabled)
  expect_identical(snap$category, "write")
  expect_identical(disabled, "write")
})

test_that("Settings sees busy and failed writers with the reason", {
  launch <- list(diagnostics = list(enabled = TRUE))
  service <- function(snapshot) list(snapshot = function() snapshot)
  cfg <- function(snap) shinyAssistantUI:::.addin_diagnostics_launch_config(launch, service(snap))
  busy <- cfg(list(state = "started", enabled = TRUE, category = "busy"))
  expect_identical(busy$writerStartup, "busy")
  expect_identical(busy$writerReason, "busy")
  dead <- cfg(list(state = "started", enabled = FALSE, category = "closed", disabled_category = "closed"))
  expect_identical(dead$writerStartup, "failed")
  expect_identical(dead$writerReason, "closed")
  nostart <- cfg(list(state = "failed", start_category = "ready_timeout"))
  expect_identical(nostart$writerStartup, "failed")
  expect_identical(nostart$writerReason, "ready_timeout")
  ok <- cfg(list(state = "started", enabled = TRUE, category = "ok"))
  expect_identical(ok$writerStartup, "started")
  expect_null(ok$writerReason)
})

test_that("a disable prints one [ADDIN] line and goes to the lifecycle log", {
  home <- withr::local_tempdir()
  log <- file.path(home, "claude-chat-x.log")
  expect_message(shinyAssistantUI:::.diagnostics_lifecycle_note(log, "diagnostics_disabled", "busy"),
                 "^\\[ADDIN\\] [0-9:]{8} Diagnostic logging stopped \\(busy\\)")
  expect_message(shinyAssistantUI:::.diagnostics_lifecycle_note(log, "diagnostics_start", "ready_timeout"),
                 "Diagnostic logging could not start \\(ready_timeout\\)")
  expect_silent(shinyAssistantUI:::.diagnostics_lifecycle_note(log, "diagnostics_start", "ok"))
  rows <- shinyAssistantUI:::.aui_lifecycle_rows(log)
  expect_identical(vapply(rows, function(r) r$category, ""), c("busy", "ready_timeout", "ok"))
})

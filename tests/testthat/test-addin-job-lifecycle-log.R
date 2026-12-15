# 0.5.8.9039: the Job's lifecycle log (plain text, no diagnostics writer) records
# each page start/end with the open-page count, the "page went away, showing it
# again in N s" step, the diagnostics writer's start result and every disable,
# and, for a vanished Job, when its instance file was last refreshed.

lifecycle_home <- function(env = parent.frame()) {
  home <- withr::local_tempdir(.local_envir = env)
  withr::local_envvar(SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"), .local_envir = env)
  dir <- shinyAssistantUI:::.aui_storage_path("logs")
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  dir
}

lifecycle_restore <- function(log) {
  make <- getFromNamespace(".new_viewer_restore", "shinyAssistantUI")
  make(
    reopen = function() NULL, notify = function(text) NULL,
    schedule = function(callback, delay) function() NULL, grace = 4,
    log_event = function(event, ...) shinyAssistantUI:::.claude_bg_log_event(log, event, ...)
  )
}

test_that("page start and end are logged with the open-page count", {
  dir <- lifecycle_home()
  log <- file.path(dir, "claude-chat-x.log")
  restore <- lifecycle_restore(log)
  restore$session_started()
  restore$session_started()
  restore$session_ended("ide_unload")
  restore$session_ended(NULL)
  rows <- shinyAssistantUI:::.aui_lifecycle_rows(log)
  events <- vapply(rows, function(r) r$event, "")
  expect_identical(events, c("page_start", "page_start", "page_end", "page_end", "page_left"))
  expect_identical(vapply(rows[1:4], function(r) r$open_sessions, ""), c("1", "2", "1", "0"))
  expect_identical(rows[[3]]$reason, "ide_unload")
  expect_identical(rows[[4]]$reason, "none")
  expect_identical(rows[[5]]$next_secs, "4")
})

test_that("the lifecycle logger keeps category and last refresh fields", {
  dir <- lifecycle_home()
  log <- file.path(dir, "claude-chat-y.log")
  shinyAssistantUI:::.claude_bg_log_event(log, "diagnostics_start", category = "busy")
  shinyAssistantUI:::.claude_bg_log_event(log, "vanished", last_refresh = "2026-12-15T06:10:00Z")
  rows <- shinyAssistantUI:::.aui_lifecycle_rows(log)
  expect_identical(rows[[1]]$category, "busy")
  expect_identical(rows[[2]]$last_refresh, "2026-12-15T06:10:00Z")
})

test_that("a vanished Job is recorded with its last instance refresh", {
  dir <- lifecycle_home()
  log <- file.path(dir, "claude-chat-h1-g1-p5101.log")
  shinyAssistantUI:::.claude_bg_log_event(log, "starting", mode = "chat", port = 5100L)
  path <- shinyAssistantUI:::.aui_instance_path(log)
  shinyAssistantUI:::.aui_instance_write_json(path, list(
    mode = "chat", host = "127.0.0.1", pid = 2147483000L, start_token = "x",
    host_id = shinyAssistantUI:::.aui_host_id(), updated_at = "2026-12-15T06:09:30Z"
  ))
  shinyAssistantUI:::.aui_sweep_stale_instances(dir)
  rows <- shinyAssistantUI:::.aui_lifecycle_rows(log)
  expect_identical(rows[[2]]$event, "vanished")
  expect_identical(rows[[2]]$last_refresh, "2026-12-15T06:09:30Z")
})

test_that("page rows stay out of the recent start/exit summary", {
  dir <- lifecycle_home()
  log <- file.path(dir, "claude-chat-z.log")
  shinyAssistantUI:::.claude_bg_log_event(log, "starting", mode = "chat")
  for (i in 1:20) shinyAssistantUI:::.claude_bg_log_event(log, "page_start", open_sessions = 1L)
  recent <- shinyAssistantUI:::.aui_recent_lifecycle(dir)
  expect_identical(recent$event, "starting")
})

test_that("the diagnostics service reports its start result and each disable", {
  seen <- list(); made <- NULL
  writer_factory <- function(config, context, schedule = NULL, on_disable = NULL) {
    state <- new.env(); state$enabled <- TRUE
    state$on_disable <- on_disable
    made <<- list(write_event = function(...) TRUE, ingest_frontend_batch = function(...) TRUE,
         close = function() TRUE,
         snapshot = function() list(enabled = state$enabled, category = "ok"),
         fail = function(category) { state$enabled <- FALSE; on_disable(category) })
    made
  }
  service <- shinyAssistantUI:::.new_diagnostics_service(
    list(enabled = TRUE, directory = withr::local_tempdir()),
    writer_factory = writer_factory,
    on_event = function(event, category) seen[[length(seen) + 1L]] <<- list(event, category)
  )
  expect_identical(seen[[1]], list("diagnostics_start", "ok"))
  made$fail("closed")
  expect_identical(seen[[2]], list("diagnostics_disabled", "closed"))
  expect_identical(service$snapshot()$disabled_category, "closed")

  failed <- list()
  shinyAssistantUI:::.new_diagnostics_service(
    list(enabled = TRUE, directory = withr::local_tempdir()),
    writer_factory = function(...) NULL,
    on_event = function(event, category) failed[[length(failed) + 1L]] <<- list(event, category)
  )
  expect_identical(failed[[1]][[1]], "diagnostics_start")
  expect_identical(failed[[1]][[2]], "start_failed")
})

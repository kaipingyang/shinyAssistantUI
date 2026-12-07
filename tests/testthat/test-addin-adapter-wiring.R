# Spec addin-backend-decoupling task 1.3: the addin shell reaches backend
# controls through the adapter, and member failures are recorded instead of
# vanishing inside `tryCatch(..., error = function(e) NULL)`.

recording_handler <- function(calls, fail = character(0)) {
  handler <- function(...) NULL
  member <- function(name) {
    force(name)
    function(...) {
      calls$log[[length(calls$log) + 1L]] <- list(name = name, args = list(...))
      if (name %in% fail) stop("boom in ", name)
      invisible(name)
    }
  }
  for (name in c("set_default_permission_mode", "set_run_r_enabled", "set_autorun",
                 "reset_clients", "release_session", "cleanup")) {
    attr(handler, name) <- member(name)
  }
  handler
}

new_calls <- function() {
  calls <- new.env(parent = emptyenv())
  calls$log <- list()
  calls
}

call_names <- function(calls) vapply(calls$log, `[[`, character(1), "name")

fake_diagnostics <- function() {
  state <- new.env(parent = emptyenv())
  state$events <- character(0)
  list(
    state = state,
    emit = function(event, metrics = list()) {
      state$events <- c(state$events, event)
      TRUE
    }
  )
}

test_that(".addin_adapter_call forwards to the member synchronously", {
  calls <- new_calls()
  adapter <- claude_adapter(recording_handler(calls))
  expect_identical(.addin_adapter_call(adapter, "set_autorun", TRUE), "set_autorun")
  expect_identical(call_names(calls), "set_autorun")
  expect_identical(calls$log[[1L]]$args, list(TRUE))
})

test_that("a failing member is recorded (ring + diagnostics) and degrades to default", {
  .addin_adapter_failures_reset()
  on.exit(.addin_adapter_failures_reset(), add = TRUE)
  calls <- new_calls()
  adapter <- claude_adapter(recording_handler(calls, fail = "reset_clients"))
  diag <- fake_diagnostics()

  expect_no_warning(expect_no_error(
    out <- .addin_adapter_call(adapter, "reset", default = "fallback",
                               diagnostics_service = diag)
  ))
  expect_identical(out, "fallback")
  failures <- .addin_adapter_failures()
  expect_length(failures, 1L)
  expect_identical(failures[[1L]]$adapter_id, "claude")
  expect_identical(failures[[1L]]$member, "reset")
  expect_match(failures[[1L]]$message, "boom in reset_clients")
  expect_identical(diag$state$events, "backend_adapter_call_error")
})

test_that("failure ring is bounded and works without a diagnostics service", {
  .addin_adapter_failures_reset()
  on.exit(.addin_adapter_failures_reset(), add = TRUE)
  adapter <- claude_adapter(recording_handler(new_calls(), fail = "set_autorun"))
  for (i in seq_len(25L)) .addin_adapter_call(adapter, "set_autorun", TRUE)
  expect_length(.addin_adapter_failures(), 20L)
})

test_that("missing adapter or member is a silent no-op returning default", {
  expect_null(.addin_adapter_call(NULL, "reset"))
  adapter <- claude_adapter(function(...) NULL)
  expect_identical(.addin_adapter_call(adapter, "reset", default = 1L), 1L)
})

test_that("the diagnostics alias maps onto an existing canonical v1 event", {
  normalized <- .diagnostics_normalize_event("backend", "backend_adapter_call_error", list())
  expect_identical(normalized$event, "window_error_category")
  expect_identical(normalized$metrics, list(category = "unknown"))
  expect_true(normalized$event %in% names(.diagnostics_schema()$events))
})

test_that("setting side effects reach adapter members; failures do not escape", {
  .addin_adapter_failures_reset()
  on.exit(.addin_adapter_failures_reset(), add = TRUE)
  calls <- new_calls()
  adapter <- claude_adapter(recording_handler(calls, fail = "set_default_permission_mode"))
  diag <- fake_diagnostics()
  expect_true(.apply_addin_setting_side_effect(
    "defaultPermissionMode", "plan", adapter = adapter, diagnostics_service = diag))
  expect_true(.apply_addin_setting_side_effect(
    "runREnabled", TRUE, adapter = adapter, diagnostics_service = diag))
  expect_true(.apply_addin_setting_side_effect(
    "runREnabled", FALSE, adapter = adapter, run_r_available = FALSE))
  expect_identical(call_names(calls),
                   c("set_default_permission_mode", "set_run_r_enabled"))
  expect_identical(calls$log[[1L]]$args, list("plan"))
  expect_identical(calls$log[[2L]]$args, list(TRUE))
  expect_identical(diag$state$events, "backend_adapter_call_error")
  expect_identical(.addin_adapter_failures()[[1L]]$member, "set_permission_mode")
})

test_that("once-guarded cleanup goes through the adapter and swallows failures", {
  .addin_adapter_failures_reset()
  on.exit(.addin_adapter_failures_reset(), add = TRUE)
  calls <- new_calls()
  cleanup <- .claude_once_handler_cleanup(
    claude_adapter(recording_handler(calls, fail = "cleanup")))
  expect_true(cleanup())
  expect_false(cleanup())
  expect_identical(call_names(calls), "cleanup")
  expect_identical(.addin_adapter_failures()[[1L]]$member, "cleanup")
})

test_that("session delete still deletes when release fails, and records it", {
  skip_if_not_installed("ClaudeAgentSDK")
  .addin_adapter_failures_reset()
  on.exit(.addin_adapter_failures_reset(), add = TRUE)
  calls <- new_calls()
  adapter <- claude_adapter(recording_handler(calls, fail = "release_session"))
  diag <- fake_diagnostics()
  archived <- tempfile(fileext = ".rds")
  smap <- tempfile(fileext = ".rds"); saveRDS(list(t1 = "sid-x"), smap)
  deleted <- NULL
  local_mocked_bindings(.delete_claude_session = function(session_id, directory = NULL) {
    deleted <<- session_id
    TRUE
  })
  ok <- .claude_delete_session("sid-x", project = tempdir(), handler = adapter,
                               archived_path = archived, session_map_path = smap,
                               diagnostics_service = diag)
  expect_true(ok)
  expect_identical(deleted, "sid-x")
  expect_identical(call_names(calls), "release_session")
  expect_identical(calls$log[[1L]]$args, list("sid-x"))
  expect_identical(diag$state$events, "backend_adapter_call_error")
  expect_null(.read_claude_session_map(smap)[["t1"]])
})

test_that("the addin app wires autorun, run_r, working-dir reset and delete via the adapter", {
  skip_if_not_installed("ClaudeAgentSDK")
  .addin_adapter_failures_reset()
  on.exit(.addin_adapter_failures_reset(), add = TRUE)
  home <- withr::local_tempdir()
  withr::local_envvar(HOME = home)
  project <- normalizePath(withr::local_tempdir(), mustWork = TRUE)
  other <- normalizePath(withr::local_tempdir(), mustWork = TRUE)
  calls <- new_calls()
  server_args <- NULL
  deleted <- NULL
  local_mocked_bindings(
    make_claude_handler = function(...) recording_handler(calls, fail = "reset_clients"),
    load_claude_skills = function(project_dir) list(),
    make_claude_session_loader = function(session_map_path) function(...) NULL,
    list_claude_sessions = function(directory, limit = 100L, archived_ids = character()) list(),
    .addin_run_r_server = function(console_url) list(name = "r"),
    .new_run_r_review_service = function(...) list(close = function() TRUE),
    .start_run_r_review_server = function(...) NULL,
    .addin_run_r_review_env = function(server, url) server,
    .bind_run_r_review = function(...) list(config = list(), broadcast_enabled = function(...) NULL),
    .delete_claude_session = function(session_id, directory = NULL) {
      deleted <<- session_id
      TRUE
    },
    assistantUIServer = function(...) {
      server_args <<- list(...)
      list(send_sessions = function(...) NULL, send_commands = function(...) NULL,
           send_working_dir = function(...) NULL, send_git_branch = function(...) NULL,
           send_projects = function(...) NULL)
    }
  )

  app <- .claude_chat_app(project, options = list(), prewarm = FALSE,
                          console_url = "ipc://unused")
  # Persisted run_r setting is applied once at build time, before any session.
  expect_identical(call_names(calls), "set_run_r_enabled")
  shiny::testServer(app$serverFuncSource(), {
    session$flushReact()
    server_args$on_toggle_auto_run(TRUE)
    # reset_clients fails: recorded, and the working-dir switch still completes.
    expect_identical(server_args$on_set_working_dir(other), other)
    expect_identical(server_args$on_set_working_dir(other), other)  # unchanged: no reset
    expect_true(server_args$on_delete_session("sid-9"))
  })
  attr(app, "shinyAssistantUI_cleanup")()

  expect_identical(call_names(calls), c(
    "set_run_r_enabled", "set_autorun", "reset_clients", "release_session", "cleanup"
  ))
  expect_identical(calls$log[[2L]]$args, list(TRUE))
  expect_identical(calls$log[[4L]]$args, list("sid-9"))
  expect_identical(deleted, "sid-9")
  members <- vapply(.addin_adapter_failures(), `[[`, character(1), "member")
  expect_identical(members, "reset")
})

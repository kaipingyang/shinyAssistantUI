# OPT-011: make_opts() rebuilds ClaudeAgentOptions on every (re)connect. Fields
# the caller set and the handler does not manage (cli_path, extra_args, add_dirs,
# ...) must survive every rebuild; otherwise the SDK falls back to `claude` on
# PATH, which once made a test gate talk to the real Claude CLI.

local_fake_claude_cli <- function(env = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = env)
  marker <- file.path(dir, "spawned")
  cli <- file.path(dir, "fake-claude")
  writeLines(c("#!/bin/sh", paste0("touch '", marker, "'"), "exit 1"), cli)
  Sys.chmod(cli, "0755")
  list(cli = cli, marker = marker)
}

carry_through_options <- function(cli, extra = list()) {
  c(list(
    permission_mode             = "default",
    permission_prompt_tool_name = "stdio",
    include_partial_messages    = TRUE,
    cli_path                    = cli,
    extra_args                  = list("replay-user-messages" = NULL),
    add_dirs                    = c("/tmp/opt011-extra-dir"),
    enable_file_checkpointing   = TRUE,
    max_turns                   = 7L,
    disallowed_tools            = c("WebFetch"),
    setting_sources             = c("project"),
    fallback_model              = "fallback-model",
    # Per-thread / handler-owned: must NOT leak into every connection.
    session_id                  = "caller-session",
    continue_conversation       = TRUE,
    fork_session                = TRUE,
    can_use_tool                = function(...) stop("handler owns approvals")
  ), extra)
}

expect_carried <- function(opts, cli) {
  expect_s3_class(opts, "ClaudeAgentOptions")
  expect_identical(opts$cli_path, cli)
  expect_true("replay-user-messages" %in% names(opts$extra_args))
  expect_identical(opts$add_dirs, "/tmp/opt011-extra-dir")
  expect_true(isTRUE(opts$enable_file_checkpointing))
  expect_identical(opts$max_turns, 7L)
  expect_identical(opts$disallowed_tools, "WebFetch")
  expect_identical(opts$setting_sources, "project")
  expect_identical(opts$fallback_model, "fallback-model")
  expect_null(opts$session_id)
  expect_false(isTRUE(opts$continue_conversation))
  expect_false(isTRUE(opts$fork_session))
  expect_null(opts$can_use_tool)
}

test_that("caller cli_path and unmanaged options survive every (re)connect", {
  skip_if_not_installed("ClaudeAgentSDK")
  fake <- local_fake_claude_cli()
  received <- list()
  client <- new.env(parent = emptyenv())
  client$connect <- function() invisible(NULL)
  client$disconnect <- function() invisible(NULL)
  testthat::local_mocked_bindings(
    .new_claude_client = function(options) {
      received[[length(received) + 1L]] <<- options
      client
    }
  )
  map_path <- tempfile(fileext = ".rds")
  .update_claude_session_map(map_path, "resumed", "sid-123")
  handler <- local_claude_handler(
    options = carry_through_options(fake$cli),
    session_map_path = map_path
  )

  attr(handler, "warmup")("t1")                          # initial connect
  expect_length(received, 1L)
  expect_carried(received[[1L]], fake$cli)
  expect_null(received[[1L]]$resume)

  attr(handler, "reset_clients")()                       # reconnect after reset
  attr(handler, "warmup")("t1")
  expect_length(received, 2L)
  expect_carried(received[[2L]], fake$cli)

  attr(handler, "warmup")("resumed")                     # resume a stored session
  expect_identical(received[[3L]]$resume, "sid-123")
  expect_carried(received[[3L]], fake$cli)

  status <- NULL
  attr(handler, "action_handler")("permissions:yolo", "t1",
    function(message, status = "ok", value = NULL) status <<- status)
  expect_identical(status, "ok")
  attr(handler, "warmup")("t1")                          # reconnect after permission switch
  last <- received[[length(received)]]
  expect_identical(last$permission_mode, "bypassPermissions")
  expect_null(last$permission_prompt_tool_name)
  expect_carried(last, fake$cli)

  attr(handler, "action_handler")("permissions:askAll", "t1",
    function(message, status = "ok", value = NULL) status <<- status)
  attr(handler, "warmup")("t1")
  last <- received[[length(received)]]
  expect_identical(last$settings, '{"permissions":{"ask":["*"]}}')
  expect_carried(last, fake$cli)

  # Every connection went through the fake seam; the CLI was never executed.
  expect_false(file.exists(fake$marker))
})

test_that("a model backend keeps the caller cli_path and its single --settings JSON", {
  skip_if_not_installed("ClaudeAgentSDK")
  fake <- local_fake_claude_cli()
  received <- NULL
  client <- new.env(parent = emptyenv())
  client$connect <- function() invisible(NULL)
  client$disconnect <- function() invisible(NULL)
  testthat::local_mocked_bindings(
    .new_claude_client = function(options) { received <<- options; client }
  )
  handler <- local_claude_handler(
    options = carry_through_options(fake$cli, list(settings = '{"model":"x"}')),
    session_map_path = tempfile(fileext = ".rds"),
    backend_provider = function(thread_id) list(
      settings_env = list(ANTHROPIC_BASE_URL = "http://127.0.0.1:1"),
      env = list(KIRO_API_KEY = "")
    )
  )
  attr(handler, "warmup")("t1")
  expect_carried(received, fake$cli)
  settings <- jsonlite::fromJSON(received$settings, simplifyVector = FALSE)
  expect_identical(settings$model, "x")
  expect_identical(settings$env$ANTHROPIC_BASE_URL, "http://127.0.0.1:1")
  expect_identical(received$env$KIRO_API_KEY, "")
  expect_false(file.exists(fake$marker))
})

test_that("the default handler options still connect without a cli_path", {
  skip_if_not_installed("ClaudeAgentSDK")
  received <- NULL
  client <- new.env(parent = emptyenv())
  client$connect <- function() invisible(NULL)
  client$disconnect <- function() invisible(NULL)
  testthat::local_mocked_bindings(
    .new_claude_client = function(options) { received <<- options; client }
  )
  handler <- local_claude_handler(session_map_path = tempfile(fileext = ".rds"))
  attr(handler, "warmup")("t1")
  expect_s3_class(received, "ClaudeAgentOptions")
  expect_null(received$cli_path)
  expect_identical(received$permission_prompt_tool_name, "stdio")
})

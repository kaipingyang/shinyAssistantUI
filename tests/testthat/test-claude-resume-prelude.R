# Plan 191 A: resuming an interrupted session makes the CLI run its own bookkeeping
# turn first (stopped-agent notification + a zero-turn, zero-API, empty success
# Result) before it receives the user's message. That Result must not end the
# user's turn or trigger the empty-response continuation.

prelude_result <- function(...) {
  ClaudeAgentSDK::ResultMessage(
    subtype = "success", duration_ms = 104, duration_api_ms = 0,
    is_error = FALSE, num_turns = 0, session_id = "resume-prelude", result = "", ...
  )
}

test_that(".claude_result_is_prelude only matches the CLI's empty bookkeeping result", {
  skip_if_not_installed("ClaudeAgentSDK")
  is_prelude <- getFromNamespace(".claude_result_is_prelude", "shinyAssistantUI")
  expect_true(is_prelude(prelude_result(), activity_seen = FALSE))
  # Once this turn has produced anything, a Result is the turn's own terminal.
  expect_false(is_prelude(prelude_result(), activity_seen = TRUE))
  real <- function(num_turns = 1, api = 900, text = "", is_error = FALSE) {
    ClaudeAgentSDK::ResultMessage(
      subtype = if (is_error) "error_during_execution" else "success",
      duration_ms = 1000, duration_api_ms = api, is_error = is_error,
      num_turns = num_turns, session_id = "s", result = text
    )
  }
  expect_false(is_prelude(real(), activity_seen = FALSE))
  expect_false(is_prelude(real(num_turns = 0, api = 0, text = "Total cost: $0"), activity_seen = FALSE))
  expect_false(is_prelude(real(num_turns = 0, api = 500), activity_seen = FALSE))
  expect_false(is_prelude(real(num_turns = 0, api = 0, is_error = TRUE), activity_seen = FALSE))
  expect_false(is_prelude(NULL, activity_seen = FALSE))
})

test_that("a resumed interrupted session answers the user's message, not the CLI prelude", {
  skip_if_not_installed("ClaudeAgentSDK")
  skip_if_not_installed("promises")
  skip_if_not_installed("later")
  queue <- list(
    ClaudeAgentSDK::TaskNotificationMessage(
      subtype = "task_notification", data = list(), task_id = "agent-1",
      status = "stopped", output_file = "", summary = "1 background agent didn't finish",
      uuid = "n1", session_id = "resume-prelude"
    ),
    prelude_result(),
    ClaudeAgentSDK::AssistantMessage(
      content = list(ClaudeAgentSDK::TextBlock("Picking up where I stopped.")),
      model = "mock-model", session_id = "resume-prelude"
    ),
    ClaudeAgentSDK::ResultMessage(
      subtype = "success", duration_ms = 2000, duration_api_ms = 1500,
      is_error = FALSE, num_turns = 2, session_id = "resume-prelude",
      result = "Picking up where I stopped.", stop_reason = "end_turn"
    )
  )
  client <- new.env(parent = emptyenv())
  client$connect <- function() invisible(NULL)
  client$disconnect <- function() invisible(NULL)
  client$send <- function(content) invisible(NULL)
  client$deny_tool <- function(...) invisible(NULL)
  client$approve_tool <- function(...) invisible(NULL)
  client$interrupt <- function(...) invisible(NULL)
  client$poll_messages <- function() { current <- queue; queue <<- list(); current }
  local_mocked_bindings(
    .new_claude_options = function(...) list(...),
    .new_claude_client = function(options) client,
    .claude_drain_timeout_seconds = function() 0.01,
    .package = "shinyAssistantUI"
  )
  handler <- make_claude_handler(
    options = list(permission_mode = "default", permission_prompt_tool_name = "stdio",
                   include_partial_messages = TRUE),
    session_map_path = tempfile(fileext = ".rds")
  )
  on.exit(attr(handler, "cleanup")(), add = TRUE)
  got <- new.env(parent = emptyenv())
  got$chunks <- character(); got$done <- FALSE; got$error <- NULL; got$auto <- list()
  turn_loop <- later::create_loop()
  settled <- FALSE
  turn <- later::with_loop(turn_loop, handler(
    message = "continue", thread_id = "resume-thread", attachments = list(),
    on_chunk = function(text) got$chunks <- c(got$chunks, text),
    on_done = function(...) got$done <- TRUE,
    on_error = function(message) got$error <- message,
    on_auto_continue = function(notice, prompt, kind = NULL) got$auto[[length(got$auto) + 1L]] <- prompt,
    on_tool_call = function(...) NULL, on_tool_result = function(...) NULL,
    on_thinking = function(...) NULL, is_cancelled = function() FALSE,
    wait_for_approval = function(...) promises::promise_resolve(list(approved = FALSE))
  ))
  promises::then(turn, function(value) settled <<- TRUE, function(error) settled <<- TRUE)
  for (i in seq_len(500)) {
    later::run_now(timeoutSecs = 0, all = FALSE)
    if (settled) break
    Sys.sleep(0.002)
  }
  expect_true(got$done)
  expect_null(got$error)
  expect_identical(paste0(got$chunks, collapse = ""), "Picking up where I stopped.")
  expect_length(got$auto, 0L)
})

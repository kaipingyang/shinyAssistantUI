plan91_sdk_message <- function(class, ...) structure(list(...), class = class)

test_that("a CLI-initiated turn keeps publishing previews after an AskUserQuestion answer", {
  skip_if_not_installed("coro")
  skip_if_not_installed("promises")
  skip_if_not_installed("later")
  old_delay <- getOption("shinyAssistantUI.claude_idle_start_delay")
  options(shinyAssistantUI.claude_idle_start_delay = 0)
  on.exit(options(shinyAssistantUI.claude_idle_start_delay = old_delay), add = TRUE)

  queue <- list()
  row <- function(id, part) list(id = paste0("h-", id), role = "assistant", content = list(part))
  text_part <- function(text) list(type = "text", text = text)
  tool_part <- function(id, name) list(type = "tool-call", toolCallId = id, toolName = name, args = list())
  transcript <- list(row("a0", text_part("started")))
  approved <- list()
  client <- new.env(parent = emptyenv())
  client$connect <- function() invisible(NULL)
  client$disconnect <- function() invisible(NULL)
  client$send <- function(content) invisible(NULL)
  client$interrupt <- function(...) invisible(NULL)
  client$deny_tool <- function(...) invisible(NULL)
  client$approve_tool <- function(request_id, ...) {
    approved[[length(approved) + 1L]] <<- list(request_id = request_id, ...)
    invisible(NULL)
  }
  client$poll_messages <- function() {
    if (!length(queue)) return(list())
    value <- queue[[1L]]
    queue <<- queue[-1L]
    value
  }
  local_mocked_bindings(
    .new_claude_options = function(...) list(...),
    .new_claude_client = function(options) client,
    .get_claude_session_messages = function(session_id, directory = NULL, ...) transcript,
    .claude_msgs_to_thread = function(messages, ...) messages,
    .claude_drain_timeout_seconds = function() 0.01
  )
  map_path <- tempfile(fileext = ".rds")
  saveRDS(list(`thread-q` = "session-q"), map_path)
  handler <- make_claude_handler(
    options = list(permission_mode = "default", include_partial_messages = TRUE),
    session_map_path = map_path
  )
  proactive <- list()
  tool_calls <- character()
  done <- FALSE
  resolve_answer <- NULL
  queue <- list(list(plan91_sdk_message(
    "ResultMessage", session_id = "session-q", is_error = FALSE, result = "ok", usage = list()
  )))
  handler(
    message = "go", thread_id = "thread-q", run_id = "run-1",
    project = "/project/q", attachments = list(),
    on_chunk = function(...) invisible(NULL),
    on_done = function(...) done <<- TRUE,
    on_error = function(message) stop(message),
    on_tool_call = function(tool_call_id, ...) tool_calls <<- c(tool_calls, tool_call_id),
    on_tool_result = function(...) invisible(NULL),
    on_thinking = function(...) invisible(NULL),
    on_proactive_messages = function(messages, revision, after_run_id = NULL) {
      proactive[[length(proactive) + 1L]] <<- messages
    },
    on_proactive_task = function(...) invisible(NULL),
    on_proactive_rate_limit = function(...) invisible(NULL),
    on_proactive_status = function(...) invisible(NULL),
    is_cancelled = function() FALSE,
    wait_for_approval = function(id) promises::promise(function(resolve, reject) resolve_answer <<- resolve)
  )
  pump <- function(until) for (i in seq_len(500L)) { later::run_now(0.01); if (isTRUE(until())) break }
  pump(function() done)
  expect_true(done)

  # A task notification starts a turn that asks a question.
  transcript <- c(transcript, list(row("a1", tool_part("tool-ask", "AskUserQuestion"))))
  queue <- list(list(
    plan91_sdk_message("UserMessage", session_id = "session-q",
                       content = "<task-notification>event</task-notification>"),
    plan91_sdk_message("AssistantMessage", session_id = "session-q", uuid = "a1",
                       content = list(list(type = "tool_use", id = "tool-ask",
                                           name = "AskUserQuestion", input = list()))),
    plan91_sdk_message("PermissionRequestMessage", session_id = "session-q",
                       request_id = "perm-1", tool_name = "AskUserQuestion",
                       tool_use_id = "tool-ask", tool_input = list(questions = list()))
  ))
  pump(function() is.function(resolve_answer))
  expect_true(is.function(resolve_answer))
  resolve_answer(list(approved = TRUE, answers = list(Pick = "A"), toolCallId = "tool-ask"))
  pump(function() length(approved) > 0)
  expect_length(approved, 1L)

  # The turn continues: a Bash call must appear before the turn's Result.
  before <- length(proactive)
  transcript <- c(transcript, list(row("a2", tool_part("tool-bash", "Bash"))))
  queue <- list(list(
    plan91_sdk_message("UserMessage", session_id = "session-q",
                       content = list(list(type = "tool_result", tool_use_id = "tool-ask",
                                           content = "answered"))),
    plan91_sdk_message("AssistantMessage", session_id = "session-q", uuid = "a2",
                       content = list(list(type = "tool_use", id = "tool-bash",
                                           name = "Bash", input = list())))
  ))
  pump(function() length(proactive) > before)
  expect_gt(length(proactive), before)
  last <- proactive[[length(proactive)]]
  expect_identical(last[[length(last)]]$id, "h-a2")
  attr(handler, "cleanup")()
})

test_that("the history_snapshot diagnostics row is canonical and carries no thread id", {
  row <- .diagnostics_canonical_row(
    "history_snapshot", .history_snapshot_metrics("backend", "sent", "thread-\u00e91", 3L)
  )
  expect_false(is.null(row))
  # Same 32-bit key as the page's shortKey() (srcjs/runtime.test.tsx).
  expect_identical(row$metrics$threadKey, 1896620120)
  expect_identical(row$metrics$messageCount, 3)
  expect_false(grepl("thread-", paste(unlist(row), collapse = " "), fixed = TRUE))
  expect_null(.diagnostics_canonical_row(
    "history_snapshot", .history_snapshot_metrics("backend", "lost", "t", 1L)
  ))
})

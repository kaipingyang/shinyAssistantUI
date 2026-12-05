msg_text <- function(text) structure(list(type = "text", text = text), class = c("TextBlock", "list"))
assistant <- function(content, parent = NULL) structure(
  list(content = content, parent_tool_use_id = parent, model = "m"),
  class = c("AssistantMessage", "list")
)

test_that("forwarded sub-agent text becomes an output task event", {
  event <- .claude_subagent_text_event(assistant(list(msg_text("One."), msg_text(" Two. ")), parent = "toolu_9"))
  expect_equal(event, list(task_id = "", kind = "output", tool_use_id = "toolu_9", text = "One.\n\n Two."))
})

test_that("top-level, empty and tool-only messages produce nothing", {
  expect_null(.claude_subagent_text_event(assistant(list(msg_text("hi")))))
  expect_null(.claude_subagent_text_event(assistant(list(msg_text("hi")), parent = "")))
  expect_null(.claude_subagent_text_event(assistant(list(msg_text("   ")), parent = "p")))
  tool <- structure(list(id = "x", name = "Bash", input = list()), class = c("ToolUseBlock", "list"))
  expect_null(.claude_subagent_text_event(assistant(list(tool), parent = "p")))
  expect_null(.claude_subagent_text_event(list(content = list(msg_text("x")), parent_tool_use_id = "p")))
})

test_that("long text keeps its end", {
  event <- .claude_subagent_text_event(assistant(list(msg_text(paste0(strrep("a", 5000), "END"))), parent = "p"))
  expect_equal(nchar(event$text), .SUBAGENT_OUTPUT_MAX_CHARS)
  expect_true(endsWith(event$text, "END"))
  expect_true(startsWith(event$text, "…"))
})

test_that("task started events carry the Agent tool use id", {
  started <- structure(list(task_id = "a1", description = "d", tool_use_id = "toolu_1",
                            task_type = "local_agent", data = list()),
                       class = c("TaskStartedMessage", "SystemMessage", "list"))
  expect_equal(.claude_task_event(started)$tool_use_id, "toolu_1")
})

test_that("the task payload passes the output fields", {
  payload <- .task_message_payload("", "output", thread_id = "t", tool_use_id = "toolu_1", text = "hello")
  expect_equal(payload$toolUseId, "toolu_1")
  expect_equal(payload$text, "hello")
  started <- .task_message_payload("a1", "started", thread_id = "t", tool_use_id = "toolu_1", text = "ignored")
  expect_equal(started$toolUseId, "toolu_1")
  expect_null(started$text)
})

test_that("the call helper forwards output fields to a callback with dots", {
  seen <- NULL
  .claude_call_task(function(task_id, kind, ...) seen <<- list(task_id, kind, list(...)),
                    list(task_id = "", kind = "output", tool_use_id = "u", text = "x"))
  expect_equal(seen[[3]], list(tool_use_id = "u", text = "x"))
})

test_that("Claude options forward sub-agent text unless turned off", {
  skip_if_not_installed("ClaudeAgentSDK")
  opts <- ClaudeAgentSDK::ClaudeAgentOptions(permission_mode = "default")
  expect_false(isTRUE(opts$forward_subagent_text))
  expect_true(.claude_forward_subagent_text(opts)$forward_subagent_text)
  expect_s3_class(.claude_forward_subagent_text(opts), "ClaudeAgentOptions")
  withr::local_options(shinyAssistantUI.forward_subagent_text = FALSE)
  expect_false(isTRUE(.claude_forward_subagent_text(opts)$forward_subagent_text))
  expect_equal(.claude_forward_subagent_text(list(a = 1)), list(a = 1))
})

# LOCAL-018: background task logs (agent mini log + shell output tail).

block <- function(class, ...) structure(list(...), class = c(class, "list"))
parented <- function(class, content, parent = "toolu_agent", tool_use_result = NULL) {
  structure(list(content = content, parent_tool_use_id = parent, tool_use_result = tool_use_result),
            class = c(class, "list"))
}

test_that("a sub-agent's tool calls become log entries with a short argument", {
  event <- .claude_task_log_event(parented("AssistantMessage", list(
    block("TextBlock", type = "text", text = "Looking."),
    block("ToolUseBlock", id = "toolu_b1", name = "Bash",
          input = list(command = "echo agent-probe", description = "Print probe text")),
    block("ToolUseBlock", id = "toolu_r1", name = "Read", input = list(file_path = "/p/a.R"))
  )))
  expect_equal(event$kind, "log")
  expect_equal(event$task_id, "")
  expect_equal(event$tool_use_id, "toolu_agent")
  expect_equal(event$entries, list(
    list(id = "toolu_b1", type = "tool", name = "Bash", detail = "echo agent-probe"),
    list(id = "toolu_r1", type = "tool", name = "Read", detail = "/p/a.R")
  ))
})

test_that("tool results report ok or failed with the failing line", {
  event <- .claude_task_log_event(parented("UserMessage", list(
    block("ToolResultBlock", tool_use_id = "toolu_b1", content = "agent-probe", is_error = FALSE),
    block("ToolResultBlock", tool_use_id = "toolu_b2", is_error = TRUE,
          content = "Exit code 2\n/usr/bin/ls: cannot access '/x': No such file or directory")
  )))
  expect_equal(event$entries[[1]], list(id = "toolu_b1", type = "result", ok = TRUE))
  expect_false(event$entries[[2]]$ok)
  expect_equal(event$entries[[2]]$detail,
               "Exit code 2: /usr/bin/ls: cannot access '/x': No such file or directory")
})

test_that("top-level and text-only messages produce no log", {
  expect_null(.claude_task_log_event(parented("AssistantMessage", list(
    block("ToolUseBlock", id = "x", name = "Bash", input = list(command = "ls"))), parent = NULL)))
  expect_null(.claude_task_log_event(parented("AssistantMessage", list(
    block("TextBlock", type = "text", text = "hi")))))
  expect_null(.claude_task_log_event(list(content = list(), parent_tool_use_id = "p")))
})

test_that("tool briefs are one bounded line", {
  long <- paste(rep("word", 100), collapse = "\n")
  brief <- .claude_tool_brief("Bash", list(command = long))
  expect_false(grepl("\n", brief))
  expect_equal(nchar(brief), .TASK_LOG_TEXT_MAX)
  expect_true(endsWith(brief, "…"))
  expect_equal(.claude_tool_brief("Grep", list(pattern = "TODO", path = "R")), "TODO")
  expect_equal(.claude_tool_brief("mcp__x__y", list(n = 1, q = "find me")), "find me")
  expect_equal(.claude_tool_brief("Bash", list()), "")
})

test_that("the task payload passes log entries only for log events", {
  entries <- list(list(id = "a", type = "tool", name = "Bash", detail = "ls"))
  payload <- .task_message_payload("", "log", thread_id = "t", tool_use_id = "toolu_1", entries = entries)
  expect_equal(payload$entries, entries)
  expect_equal(payload$toolUseId, "toolu_1")
  expect_null(.task_message_payload("a", "started", thread_id = "t", entries = entries)$entries)
})

test_that("only paths the CLI names for that task are accepted", {
  ok <- "/tmp/claude-1/-p/sess/tasks/bsvjfvwcn.output"
  expect_true(.claude_task_output_path_ok(ok, "bsvjfvwcn"))
  expect_false(.claude_task_output_path_ok(ok, "other"))
  expect_false(.claude_task_output_path_ok("tasks/bsvjfvwcn.output", "bsvjfvwcn"))
  expect_false(.claude_task_output_path_ok("/tmp/x/bsvjfvwcn.output", "bsvjfvwcn"))
  expect_false(.claude_task_output_path_ok("/tmp/../etc/tasks/bsvjfvwcn.output", "bsvjfvwcn"))
  expect_false(.claude_task_output_path_ok("/tmp/tasks/..output", "."))
  expect_false(.claude_task_output_path_ok(ok, "../x"))
})

test_that("the registry learns shell paths from the tool result and the notification", {
  outputs <- .new_claude_task_outputs(max_tasks = 2L)
  shell_path <- "/tmp/c/-p/s/tasks/bsh1.output"
  outputs$observe(parented("UserMessage", list(), parent = NULL, tool_use_result = list(
    stdout = "", backgroundTaskId = "bsh1", backgroundOutputPath = shell_path)))
  expect_equal(outputs$path("bsh1"), shell_path)
  outputs$observe(structure(list(task_id = "bsh2", output_file = "/tmp/c/-p/s/tasks/bsh2.output"),
                            class = c("TaskNotificationMessage", "SystemMessage", "list")))
  expect_equal(outputs$path("bsh2"), "/tmp/c/-p/s/tasks/bsh2.output")
  # A path that does not belong to the task is ignored.
  outputs$observe(parented("UserMessage", list(), parent = NULL, tool_use_result = list(
    backgroundTaskId = "bsh3", backgroundOutputPath = "/etc/passwd")))
  expect_null(outputs$path("bsh3"))
  outputs$remember("bsh4", "/tmp/c/-p/s/tasks/bsh4.output")
  expect_null(outputs$path("bsh1"))
  expect_equal(outputs$size(), 2L)
  expect_null(outputs$path(NULL))
})

test_that("the output tail is bounded, cleaned and skips unchanged reads", {
  dir <- file.path(withr::local_tempdir(), "tasks")
  dir.create(dir)
  path <- file.path(dir, "b1.output")
  writeLines(c("\033[32mgreen\033[0m", "50%\r100%", "last"), path)
  first <- .claude_read_task_output(path)
  expect_true(first$ok)
  expect_equal(first$text, "green\n100%\nlast")
  expect_false(first$truncated)
  same <- .claude_read_task_output(path, known_size = first$size, known_mtime = first$mtime)
  expect_true(same$unchanged)
  expect_null(same$text)

  writeLines(sprintf("line-%04d", 1:1000), path)
  tail <- .claude_read_task_output(path, max_bytes = 2000L, max_lines = 50L)
  lines <- strsplit(tail$text, "\n")[[1]]
  expect_true(tail$truncated)
  expect_length(lines, 50L)
  expect_equal(lines[[50]], "line-1000")
  expect_true(all(grepl("^line-\\d{4}$", lines)))

  expect_equal(.claude_read_task_output(file.path(dir, "none.output"))$error, "not_found")
  expect_equal(.claude_read_task_output(NULL)$error, "unknown_task")
  skip_on_os("windows")
  link <- file.path(dir, "a1.output")
  file.symlink(path, link)
  expect_equal(.claude_read_task_output(link)$error, "not_a_file")
})

test_that("invalid UTF-8 and NUL bytes do not break the read", {
  dir <- file.path(withr::local_tempdir(), "tasks")
  dir.create(dir)
  path <- file.path(dir, "b2.output")
  writeBin(c(charToRaw("ok "), as.raw(c(0xff, 0x00)), charToRaw(" end\n")), path)
  out <- .claude_read_task_output(path)
  expect_true(out$ok)
  expect_true(validUTF8(out$text))
  expect_true(grepl("^ok .* end$", out$text))
})

test_that("assistantUIServer answers task-output requests through the handler", {
  calls <- list()
  handler <- function(...) NULL
  attr(handler, "task_output") <- function(thread_id, task_id, known_size = NULL, known_mtime = NULL) {
    calls[[length(calls) + 1L]] <<- list(thread_id, task_id, known_size, known_mtime)
    list(ok = TRUE, text = "shell-line-1", size = 13, mtime = 5, truncated = FALSE, requestId = "spoof")
  }
  sent <- list()
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = handler)
  }, {
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    expect_identical(widget_config(output$chat)$task_output_protocol, 1L)
    session$setInputs(chat_input_task_output = list(
      version = 1L, requestId = "to-1", threadId = "t1", taskId = "bsh1", knownSize = 3, knownMtime = 4))
    session$flushReact()
    expect_warning(session$setInputs(chat_input_task_output = list(
      version = 1L, requestId = "to-2", threadId = "t1", taskId = "bsh1", path = "/etc/passwd",
      knownSize = "x")), "Invalid task-output request")
    expect_warning(session$setInputs(chat_input_task_output = list(
      version = 1L, requestId = "to-3", threadId = "t1", taskId = strrep("a", 65))),
      "Invalid task-output request")
  })
  expect_equal(calls, list(list("t1", "bsh1", 3, 4)))
  hits <- Filter(function(x) identical(x$type, "chat_input:task-output"), sent)
  expect_length(hits, 1L)
  expect_identical(hits[[1]]$message$requestId, "to-1")
  expect_identical(hits[[1]]$message$taskId, "bsh1")
  expect_identical(hits[[1]]$message$text, "shell-line-1")
})

test_that("handlers without task output do not offer it", {
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL)
  }, {
    session$flushReact()
    expect_null(widget_config(output$chat)$task_output_protocol)
  })
})

test_that("the Claude handler reads output only for tasks its own thread saw", {
  skip_if_not_installed("ClaudeAgentSDK")
  handler <- make_claude_handler(ClaudeAgentSDK::ClaudeAgentOptions(permission_mode = "default"))
  reader <- attr(handler, "task_output")
  expect_true(is.function(reader))
  expect_equal(reader("t-unknown", "bsh1")$error, "unknown_task")
  expect_equal(reader(NULL, "bsh1")$error, "unknown_task")
})

test_that("task events through a forwarding wrapper keep every field in place", {
  seen <- NULL
  on_task <- function(task_id, kind, description = NULL, status = NULL, tool_name = NULL,
                      summary = NULL, ...) {
    seen <<- c(list(task_id = task_id, kind = kind, description = description, status = status,
                    tool_name = tool_name), list(...))
  }
  wrapper <- function(...) .call_compatible_callback(on_task, list(...))
  .claude_call_task(wrapper, list(task_id = "a1", kind = "started", description = "tiny probe",
                                  tool_name = "local_agent", task_type = "local_agent",
                                  parent_task_id = NULL, tool_use_id = "toolu_1"))
  expect_equal(seen$task_id, "a1")
  expect_equal(seen$kind, "started")
  expect_null(seen$status)
  expect_equal(seen$task_type, "local_agent")
  expect_equal(seen$tool_use_id, "toolu_1")
  legacy <- NULL
  .claude_call_task(function(id, what) legacy <<- c(id, what), list(task_id = "a1", kind = "progress"))
  expect_equal(legacy, c("a1", "progress"))
})

test_that("a sub-agent's file edits carry the path and line counts (0.5.8.9020)", {
  event <- .claude_task_log_event(parented("AssistantMessage", list(
    block("ToolUseBlock", id = "toolu_w1", name = "Write",
          input = list(file_path = "/p/tests/test-a.R", content = "a\nb\nc\n")),
    block("ToolUseBlock", id = "toolu_e1", name = "Edit",
          input = list(file_path = "/p/R/a.R", old_string = "x <- 1\ny <- 2\nz <- 3",
                       new_string = "x <- 1\ny <- 20\ny2 <- 21\nz <- 3")),
    block("ToolUseBlock", id = "toolu_m1", name = "MultiEdit",
          input = list(file_path = "/p/R/b.R", edits = list(
            list(old_string = "a", new_string = "b"), list(old_string = "c\nd", new_string = "")))),
    block("ToolUseBlock", id = "toolu_r1", name = "Read", input = list(file_path = "/p/a.R"))
  )))
  entries <- event$entries
  expect_equal(entries[[1]][c("path", "added", "removed")], list(path = "/p/tests/test-a.R", added = 3, removed = 0))
  expect_equal(entries[[2]][c("added", "removed")], list(added = 2, removed = 1))
  expect_equal(entries[[3]][c("added", "removed")], list(added = 1, removed = 3))
  expect_null(entries[[4]]$path)
  result <- .claude_task_log_event(parented("UserMessage", list(
    block("ToolResultBlock", tool_use_id = "toolu_w1", is_error = FALSE,
          content = "File created successfully at: /p/tests/test-a.R"))))
  expect_true(result$entries[[1]]$created)
})

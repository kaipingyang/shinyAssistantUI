# Plan 191 C: task messages carry the task tree and the CLI's background snapshot.

test_that(".claude_task_event maps TaskStarted with its parent agent", {
  skip_if_not_installed("ClaudeAgentSDK")
  event <- getFromNamespace(".claude_task_event", "shinyAssistantUI")
  started <- ClaudeAgentSDK::TaskStartedMessage(
    subtype = "task_started",
    data = list(task_type = "local_bash", parent_task_id = "agent-1",
                owned_by_subagent = TRUE, is_backgrounded = TRUE),
    task_id = "shell-1", description = "Wait for the build", uuid = "u", session_id = "s",
    tool_use_id = "toolu_1", task_type = "local_bash"
  )
  got <- event(started)
  expect_identical(got$kind, "started")
  expect_identical(got$task_type, "local_bash")
  expect_identical(got$tool_name, "local_bash")
  expect_identical(got$parent_task_id, "agent-1")
  expect_true(got$owned_by_subagent)
})

test_that(".claude_task_event turns background_tasks_changed into a snapshot", {
  skip_if_not_installed("ClaudeAgentSDK")
  event <- getFromNamespace(".claude_task_event", "shinyAssistantUI")
  snap <- ClaudeAgentSDK::SystemMessage(subtype = "background_tasks_changed", data = list(
    type = "system", subtype = "background_tasks_changed",
    tasks = list(
      list(task_id = "agent-1", run_id = "r1", task_type = "local_agent",
           subagent_type = "general-purpose", description = "Prototype A"),
      list(task_id = "shell-1", run_id = "r2", task_type = "local_bash",
           description = "Wait", parent_task_id = "agent-1")
    )
  ))
  got <- event(snap)
  expect_identical(got$kind, "snapshot")
  expect_length(got$tasks, 2L)
  expect_identical(got$tasks[[2]]$parentTaskId, "agent-1")
  expect_identical(got$tasks[[1]]$subagentType, "general-purpose")
  empty <- event(ClaudeAgentSDK::SystemMessage(subtype = "background_tasks_changed",
                                              data = list(tasks = list())))
  expect_identical(empty$kind, "snapshot")
  expect_length(empty$tasks, 0L)
  expect_null(event(ClaudeAgentSDK::SystemMessage(subtype = "status", data = list())))
})

test_that(".claude_call_task keeps older callbacks working", {
  call <- getFromNamespace(".claude_call_task", "shinyAssistantUI")
  seen <- NULL
  old <- function(task_id, kind, description = NULL, status = NULL, tool_name = NULL, summary = NULL) {
    seen <<- list(task_id, kind, description, tool_name)
  }
  call(old, list(task_id = "t", kind = "started", description = "d", tool_name = "local_bash",
                 task_type = "local_bash", parent_task_id = "a"))
  expect_identical(seen, list("t", "started", "d", "local_bash"))
})

test_that(".task_message_payload adds tree fields and snapshot tasks", {
  payload <- getFromNamespace(".task_message_payload", "shinyAssistantUI")
  p <- payload("shell-1", "started", "Wait", NULL, "local_bash", NULL, "th", "run",
               task_type = "local_bash", parent_task_id = "agent-1", owned_by_subagent = TRUE)
  expect_identical(p$parentTaskId, "agent-1")
  expect_true(p$ownedBySubagent)
  expect_identical(p$threadId, "th")
  s <- payload("", "snapshot", thread_id = "th", tasks = list(list(taskId = "a")))
  expect_identical(s$tasks[[1]]$taskId, "a")
  expect_identical(payload("", "snapshot", thread_id = "th")$tasks, list())
})

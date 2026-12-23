# 0.5.9.9008: approval dock — which agent asks, and how many requests wait.

aq_message <- function(class, ...) structure(list(...), class = class)

aq_scheduler <- function() {
  items <- list()
  list(
    schedule = function(callback, delay) {
      item <- new.env(parent = emptyenv())
      item$callback <- callback
      item$cancelled <- FALSE
      items[[length(items) + 1L]] <<- item
      function() {
        item$cancelled <- TRUE
        invisible(NULL)
      }
    },
    run_next = function() {
      while (length(items) && isTRUE(items[[1L]]$cancelled)) items <<- items[-1L]
      if (!length(items)) return(invisible(FALSE))
      item <- items[[1L]]
      items <<- items[-1L]
      item$callback()
      invisible(TRUE)
    }
  )
}

test_that("a permission request names its background agent and Agent call", {
  tracker <- shinyAssistantUI:::.new_claude_background_task_ownership()
  tracker$observe(aq_message(
    "TaskStartedMessage", task_id = "agent-1", tool_use_id = "toolu_agent",
    description = "Review tests", data = list(subagent_type = "general-purpose")
  ), foreground = TRUE)
  request <- aq_message(
    "PermissionRequestMessage", request_id = "req-1", tool_use_id = "toolu_child",
    tool_name = "Bash", agent_id = "agent-1", tool_input = list(command = "secret")
  )
  expect_identical(
    shinyAssistantUI:::.claude_approval_agent_annotations(request, tracker),
    list(agentId = "agent-1", parentToolCallId = "toolu_agent", agentLabel = "Review tests")
  )
  # Main conversation: no agent fields at all.
  main <- aq_message("PermissionRequestMessage", request_id = "req-0", tool_name = "Bash")
  expect_identical(shinyAssistantUI:::.claude_approval_agent_annotations(main, tracker), list())

  entries <- shinyAssistantUI:::.claude_approval_queue_entries(list(request, main), tracker)
  expect_identical(entries[[1L]], list(
    requestId = "req-1", toolCallId = "toolu_child", toolName = "Bash",
    agentId = "agent-1", agentLabel = "Review tests"
  ))
  expect_identical(entries[[2L]], list(requestId = "req-0", toolName = "Bash"))
  # The tool input never goes into the queue.
  expect_false(grepl("secret", paste(unlist(entries), collapse = " "), fixed = TRUE))

  # The label falls back to the sub-agent type; an ended agent is unknown.
  tracker$observe(aq_message(
    "TaskStartedMessage", task_id = "agent-2", tool_use_id = "toolu_agent2",
    data = list(subagent_type = "Explore")
  ), foreground = TRUE)
  expect_identical(tracker$agent_info("agent-2")$label, "Explore")
  tracker$observe(aq_message(
    "TaskNotificationMessage", task_id = "agent-2", status = "completed"
  ))
  expect_null(tracker$agent_info("agent-2"))
})

test_that("the coordinator reports the permission requests waiting behind the shown one", {
  scheduler <- aq_scheduler()
  reports <- list()
  shown <- character()
  completes <- list()
  perm <- function(id) aq_message("PermissionRequestMessage", request_id = id, tool_name = "Bash")
  queue <- list(
    list(perm("p1"), perm("p2")),
    list(aq_message("StreamEvent", event = list(type = "ping")), perm("p3")),
    list(), list(), list(), list()
  )
  coordinator <- shinyAssistantUI:::.new_claude_consumer_coordinator(
    poll_messages = function() {
      if (!length(queue)) return(list())
      value <- queue[[1L]]
      queue <<- queue[-1L]
      value
    },
    schedule = scheduler$schedule,
    now = function() 0,
    on_idle_event = function(message) invisible(NULL),
    on_idle_result = function(message, on_complete) on_complete(),
    on_idle_failure = function(reason, on_complete) on_complete(),
    handle_idle_permission = function(message, on_complete, on_failure) {
      shown <<- c(shown, message$request_id)
      completes[[length(completes) + 1L]] <<- on_complete
      TRUE
    },
    deny_idle_permission = function(message) invisible(NULL),
    interrupt = function() invisible(NULL),
    on_queue_change = function(waiting) {
      reports[[length(reports) + 1L]] <<- vapply(waiting, `[[`, character(1), "request_id")
    }
  )
  ids <- function() reports[[length(reports)]]

  coordinator$start_idle()
  scheduler$run_next()
  expect_identical(shown, "p1")
  expect_identical(ids(), "p2")
  # The next poll (while p1 waits) reads p3: two wait now. No report when unchanged.
  scheduler$run_next()
  expect_identical(ids(), c("p2", "p3"))
  n <- length(reports)
  scheduler$run_next()
  expect_length(reports, n)

  completes[[1L]]()
  scheduler$run_next()
  expect_identical(shown, c("p1", "p2"))
  expect_identical(ids(), "p3")
  completes[[2L]]()
  scheduler$run_next()
  expect_identical(shown, c("p1", "p2", "p3"))
  expect_identical(ids(), character())

  coordinator$invalidate()
  expect_identical(ids(), character())
})

test_that("the foreground poll reports a request taken from the buffer", {
  reports <- list()
  perm <- function(id) aq_message("PermissionRequestMessage", request_id = id, tool_name = "Bash")
  queue <- list(list(perm("f1"), aq_message("StreamEvent", event = list()), perm("f2")))
  coordinator <- shinyAssistantUI:::.new_claude_consumer_coordinator(
    poll_messages = function() {
      if (!length(queue)) return(list())
      value <- queue[[1L]]
      queue <<- queue[-1L]
      value
    },
    schedule = function(callback, delay) function() invisible(NULL),
    now = function() 0,
    on_idle_event = function(message) invisible(NULL),
    on_idle_result = function(message, on_complete) on_complete(),
    on_idle_failure = function(reason, on_complete) on_complete(),
    deny_idle_permission = function(message) invisible(NULL),
    interrupt = function() invisible(NULL),
    on_queue_change = function(waiting) {
      reports[[length(reports) + 1L]] <<- vapply(waiting, `[[`, character(1), "request_id")
    }
  )
  coordinator$acquire("fg", function() invisible(NULL))
  first <- coordinator$poll_one("fg")
  expect_identical(first$request_id, "f1")
  expect_identical(reports[[length(reports)]], "f2")
  n <- length(reports)
  coordinator$poll_one("fg")  # the stream event: no report
  expect_length(reports, n)
  second <- coordinator$poll_one("fg")
  expect_identical(second$request_id, "f2")
  expect_identical(reports[[length(reports)]], character())
})

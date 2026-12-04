# Plan 191 B: history conversion marks a transcript that stopped mid-turn, so the
# browser can offer to continue it; the CLI's own repair entry is not shown.

entry <- function(type, content, uuid, ts = "2026-12-04T12:31:06.000Z", model = NULL) {
  m <- list(type = type, uuid = uuid, timestamp = ts,
            message = list(role = type, content = content))
  if (!is.null(model)) m$message$model <- model
  m
}
tool_use <- function(id, name = "Bash") list(type = "tool_use", id = id, name = name, input = list(command = "ls"))
tool_result <- function(id) list(type = "tool_result", tool_use_id = id, content = "ok")
to_thread <- function(msgs) getFromNamespace(".claude_msgs_to_thread", "shinyAssistantUI")(msgs)

test_that("a transcript ending on a tool result carries endedAt on its last message", {
  msgs <- list(
    entry("user", "run it", "u1"),
    entry("assistant", list(tool_use("t1")), "a1"),
    entry("user", list(tool_result("t1")), "r1")
  )
  thread <- to_thread(msgs)
  last <- thread[[length(thread)]]
  expect_identical(last$role, "assistant")
  expect_identical(last$metadata$custom$endedAt, "2026-12-04T12:31:06.000Z")
  expect_null(last$metadata$custom$userStopped)
})

test_that("a turn that ended with text has no endedAt marker", {
  msgs <- list(
    entry("user", "run it", "u1"),
    entry("assistant", list(tool_use("t1")), "a1"),
    entry("user", list(tool_result("t1")), "r1"),
    entry("assistant", list(list(type = "text", text = "Done.")), "a2")
  )
  thread <- to_thread(msgs)
  expect_null(thread[[length(thread)]]$metadata)
})

test_that("the CLI 'No response requested.' repair entry is hidden", {
  msgs <- list(
    entry("user", "run it", "u1"),
    entry("assistant", list(tool_use("t1")), "a1"),
    entry("user", list(tool_result("t1")), "r1"),
    entry("assistant", list(list(type = "text", text = "No response requested.")), "syn",
          model = "<synthetic>")
  )
  thread <- to_thread(msgs)
  expect_false(any(vapply(thread, function(m) identical(m$id, "h-syn"), logical(1))))
  expect_identical(thread[[length(thread)]]$metadata$custom$endedAt, "2026-12-04T12:31:06.000Z")
  # The same words from the model itself are a real reply.
  real <- msgs
  real[[4]]$message$model <- "claude-model"
  expect_true(any(vapply(to_thread(real), function(m) identical(m$id, "h-syn"), logical(1))))
})

test_that("a turn the user stopped is marked userStopped", {
  msgs <- list(
    entry("user", "run it", "u1"),
    entry("assistant", list(tool_use("t1")), "a1"),
    entry("user", list(tool_result("t1")), "r1"),
    entry("user", list(list(type = "text", text = "[Request interrupted by user for tool use]")), "stop")
  )
  last <- to_thread(msgs)
  last <- last[[length(last)]]
  expect_true(isTRUE(last$metadata$custom$userStopped))
})

test_that("the resume context is sent to Claude and stripped from history", {
  append <- getFromNamespace(".append_resume_context", "shinyAssistantUI")
  strip <- getFromNamespace(".strip_ide_context_suffix", "shinyAssistantUI")
  expect_identical(append("继续", FALSE), "继续")
  sent <- append("继续", TRUE)
  expect_match(sent, "stopped unexpectedly", fixed = TRUE)
  expect_match(sent, "do not repeat completed tool calls", fixed = TRUE)
  expect_identical(strip(sent), "继续")
  ide <- getFromNamespace(".append_ide_context", "shinyAssistantUI")
  both <- ide(sent, list(selection_visible = TRUE, path = "R/a.R"))
  expect_identical(strip(both), "继续")
  history <- to_thread(list(entry("user", both, "u9")))
  expect_identical(history[[1]]$content[[1]]$text, "继续")
})

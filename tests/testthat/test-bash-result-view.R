# 0.5.8.9034: what the tool card receives as a Bash (and other built-in tool)
# result, live and from history. Synthetic data only.

user_message <- function(content, tool_use_result = NULL) {
  structure(
    list(content = content, tool_use_result = tool_use_result),
    class = c("UserMessage", "list")
  )
}

result_block <- function(id, content, is_error = FALSE) {
  structure(
    list(tool_use_id = id, content = content, is_error = is_error),
    class = c("ToolResultBlock", "list")
  )
}

text_block <- function(text) structure(list(text = text), class = c("TextBlock", "list"))

bash_structured <- function(stdout = "out", stderr = "err") {
  list(
    stdout = stdout, stderr = stderr, interrupted = FALSE, isImage = FALSE,
    noOutputExpected = FALSE,
    bashEditDiff = list(filePath = "x.R", structuredPatch = list())
  )
}

test_that("live Bash result keeps stdout/stderr and drops other fields", {
  message <- user_message(list(result_block("b1", "out\nerr")), bash_structured())
  result <- .claude_user_tool_results(message)[[1L]]
  expect_identical(result$tool_use_id, "b1")
  expect_identical(
    result$result,
    list(stdout = "out", stderr = "err", interrupted = FALSE, isImage = FALSE,
         noOutputExpected = FALSE)
  )
  expect_identical(result$structured$bashEditDiff$filePath, "x.R")
})

test_that("live Bash result without tool_use_result is the block text", {
  message <- user_message(list(result_block("b2", "plain text")))
  expect_identical(.claude_user_tool_results(message)[[1L]]$result, "plain text")

  blocks <- user_message(list(result_block("b3", list(text_block("one"), text_block("two")))))
  expect_identical(.claude_user_tool_results(blocks)[[1L]]$result, "one\ntwo")

  raw_blocks <- user_message(list(result_block(
    "b4", list(list(type = "text", text = "raw"))
  )))
  expect_identical(.claude_user_tool_results(raw_blocks)[[1L]]$result, "raw")
})

test_that("long Bash output falls back to the block text so the lazy rules apply", {
  withr::local_options(shinyAssistantUI.lazy_tool_result_threshold_bytes = 100)
  long <- strrep("x", 200)
  message <- user_message(list(result_block("b5", long)), bash_structured(stdout = long))
  expect_identical(.claude_user_tool_results(message)[[1L]]$result, long)
})

test_that("display-only built-in results use the block text, structured stays available", {
  edit <- list(
    filePath = "/p/a.R", oldString = "a", newString = "b", originalFile = "a\n",
    structuredPatch = list(), userModified = FALSE, replaceAll = FALSE
  )
  message <- user_message(list(result_block("e1", "The file /p/a.R has been updated.")), edit)
  result <- .claude_user_tool_results(message)[[1L]]
  expect_identical(result$result, "The file /p/a.R has been updated.")
  expect_identical(result$structured$originalFile, "a\n")

  shapes <- list(
    read = list(type = "text", file = list(filePath = "/p/a.R", content = "x", numLines = 1L)),
    write = list(type = "create", filePath = "/p/b.R", content = "x", structuredPatch = list()),
    grep = list(mode = "files_with_matches", numFiles = 1L, filenames = list("a.R")),
    glob = list(filenames = list("a.R"), numFiles = 1L, durationMs = 3L, truncated = FALSE),
    fetch = list(url = "https://example.invalid", code = 200L, codeText = "OK", result = "body"),
    search = list(query = "q", results = list(), durationSeconds = 1)
  )
  for (name in names(shapes)) {
    message <- user_message(list(result_block(name, "text for model")), shapes[[name]])
    expect_identical(.claude_user_tool_results(message)[[1L]]$result, "text for model", info = name)
  }
})

test_that("structured results other tools rely on are unchanged", {
  task <- list(taskId = "task-1", subject = "Do it")
  message <- user_message(list(result_block("t1", "Task #1 created")), task)
  expect_identical(.claude_user_tool_results(message)[[1L]]$result, task)

  image <- list(type = "image", file = list(base64 = "AAAA", type = "image/png"))
  message <- user_message(list(result_block("r1", list())), image)
  expect_identical(.claude_user_tool_results(message)[[1L]]$result, image)
})

bash_history <- function(tool_use_result = NULL, content = "out\nerr") {
  list(
    history_entry("user", "u1", content = "run"),
    history_entry("assistant", "a1", "u1", list(list(
      type = "tool_use", id = "bash-1", name = "Bash", input = list(command = "ls")
    ))),
    c(
      history_entry("user", "r1", "a1", list(list(
        type = "tool_result", tool_use_id = "bash-1", content = content, is_error = FALSE
      ))),
      if (!is.null(tool_use_result)) list(toolUseResult = tool_use_result)
    ),
    history_entry("assistant", "a2", "r1", list(list(type = "text", text = "done")))
  )
}

history_entry <- function(type, uuid, parent = NULL, content = NULL) {
  list(
    type = type, uuid = uuid, parentUuid = parent,
    sessionId = "22222222-2222-4222-8222-222222222222",
    message = list(content = content)
  )
}

history_bash_result <- function(entries) {
  path <- tempfile(fileext = ".jsonl")
  text <- paste(vapply(entries, function(entry) {
    as.character(jsonlite::toJSON(entry, auto_unbox = TRUE, null = "null"))
  }, character(1)), collapse = "\n")
  writeLines(text, path, useBytes = TRUE)
  index <- .build_claude_history_index(path, sdk_version = "0.3.1")
  page <- .claude_index_page(index, limit = 10L, traversal_id = "t-bash")
  parts <- unlist(lapply(page$messages, `[[`, "content"), recursive = FALSE)
  tool <- Filter(function(part) identical(part$type, "tool-call"), parts)[[1L]]
  tool$result
}

test_that("history Bash result uses the transcript's toolUseResult when present", {
  expect_identical(
    history_bash_result(bash_history(bash_structured())),
    list(stdout = "out", stderr = "err", interrupted = FALSE, isImage = FALSE,
         noOutputExpected = FALSE)
  )
})

test_that("history Bash result is the block text without toolUseResult", {
  expect_identical(history_bash_result(bash_history()), "out\nerr")
  blocks <- list(list(type = "text", text = "a"), list(type = "text", text = "b"))
  expect_identical(history_bash_result(bash_history(content = blocks)), "a\nb")
})

test_that("history keeps the block text for non-Bash toolUseResult", {
  edit <- list(filePath = "/p/a.R", oldString = "a", newString = "b",
               originalFile = "a\n", structuredPatch = list())
  expect_identical(history_bash_result(bash_history(edit, content = "updated")), "updated")
})

test_that(".claude_msgs_to_thread accepts a structured Bash result", {
  msgs <- list(
    list(type = "assistant", uuid = "a1", message = list(content = list(list(
      type = "tool_use", id = "bash-9", name = "Bash", input = list(command = "true")
    )))),
    list(type = "user", uuid = "r1",
         tool_use_result = list(stdout = "", stderr = "", interrupted = FALSE),
         message = list(content = list(list(
           type = "tool_result", tool_use_id = "bash-9", content = "", is_error = FALSE
         ))))
  )
  thread <- .claude_msgs_to_thread(msgs)
  part <- thread[[1L]]$content[[1L]]
  expect_identical(part$result, list(stdout = "", stderr = "", interrupted = FALSE))
})

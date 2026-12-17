# 0.5.8.9059: Edit cards number lines from Claude Code's structuredPatch.
# Current CLIs often send `originalFile = null`, so the originalFile-based
# diffStartLine recovery found nothing and the card hid its line numbers.

patch_history_entry <- function(type, uuid, parent = NULL, content = NULL) {
  list(
    type = type, uuid = uuid, parentUuid = parent,
    sessionId = "33333333-3333-4333-8333-333333333333",
    message = list(content = content)
  )
}

patch_hunks <- function() {
  list(
    list(oldStart = 40, oldLines = 4, newStart = 40, newLines = 5,
         lines = list(" ctx a", " ctx b", "-old line", "+new line", "+added", " ctx c")),
    list(oldStart = 90, oldLines = 1, newStart = 91, newLines = 1,
         lines = list("-x <- 1", "+x <- 2"))
  )
}

edit_result <- function(original_file = NULL, hunks = patch_hunks()) {
  list(
    filePath = "/p/demo.R", oldString = "old line", newString = "new line\nadded",
    originalFile = original_file, structuredPatch = hunks,
    userModified = FALSE, replaceAll = FALSE
  )
}

test_that(".claude_edit_patch keeps valid Edit hunks only", {
  hunks <- .claude_edit_patch(edit_result())
  expect_length(hunks, 2L)
  expect_identical(hunks[[1L]]$oldStart, 40L)
  expect_identical(hunks[[2L]]$newStart, 91L)
  expect_identical(hunks[[2L]]$lines, list("-x <- 1", "+x <- 2"))
  # A single line stays a JSON array (lists are never unboxed).
  one <- .claude_edit_patch(edit_result(hunks = list(
    list(oldStart = 3, oldLines = 0, newStart = 3, newLines = 1, lines = list("+a"))
  )))
  expect_identical(
    as.character(jsonlite::toJSON(one[[1L]]$lines, auto_unbox = TRUE)), "[\"+a\"]"
  )

  expect_null(.claude_edit_patch(NULL))
  expect_null(.claude_edit_patch(edit_result(hunks = list())))
  expect_null(.claude_edit_patch(list(stdout = "x", stderr = "")))
  # Write results carry a patch too, but their card is not a diff.
  expect_null(.claude_edit_patch(list(
    type = "update", filePath = "/p/a.R", content = "a", structuredPatch = patch_hunks()
  )))
  bad <- patch_hunks()
  bad[[1L]]$oldStart <- "40"
  expect_null(.claude_edit_patch(edit_result(hunks = bad)))
  bad <- patch_hunks()
  bad[[2L]]$lines <- list(1)
  expect_null(.claude_edit_patch(edit_result(hunks = bad)))
  bad <- patch_hunks()
  bad[[1L]]$newStart <- -1
  expect_null(.claude_edit_patch(edit_result(hunks = bad)))
})

test_that(".claude_edit_patch drops patches over the line budget", {
  big <- list(list(oldStart = 1, oldLines = 0, newStart = 1, newLines = 6000,
                   lines = as.list(rep("+x", 6000))))
  expect_null(.claude_edit_patch(edit_result(hunks = big)))
  withr::local_options(shinyAssistantUI.edit_patch_max_lines = 10000)
  expect_length(.claude_edit_patch(edit_result(hunks = big)), 1L)
})

test_that("MultiEdit results keep their patch", {
  multi <- list(filePath = "/p/a.R", edits = list(list(old_string = "a", new_string = "b")),
                originalFileContents = NULL, structuredPatch = patch_hunks())
  expect_length(.claude_edit_patch(multi), 2L)
})

test_that("Edit recovery returns hunks when originalFile is null", {
  args <- list(file_path = "/p/demo.R", old_string = "old line", new_string = "new line\nadded")
  recovery <- .claude_edit_result_recovery(edit_result(), args)
  expect_identical(recovery$args, args)
  expect_null(recovery$diffStartLine)
  expect_length(recovery$diffHunks, 2L)

  with_file <- .claude_edit_result_recovery(
    edit_result(original_file = "l1\nold line\nl3"), args
  )
  expect_identical(with_file$diffStartLine, 2L)
  expect_length(with_file$diffHunks, 2L)

  expect_null(.claude_edit_result_recovery(edit_result(hunks = list()), args))
})

test_that("history Edit card gets diffHunks from the transcript's toolUseResult", {
  entries <- list(
    patch_history_entry("user", "u1", content = "edit"),
    patch_history_entry("assistant", "a1", "u1", list(list(
      type = "tool_use", id = "edit-1", name = "Edit",
      input = list(file_path = "/p/demo.R", old_string = "old line",
                   new_string = "new line\nadded")
    ))),
    c(
      patch_history_entry("user", "r1", "a1", list(list(
        type = "tool_result", tool_use_id = "edit-1", content = "updated", is_error = FALSE
      ))),
      list(toolUseResult = edit_result())
    ),
    patch_history_entry("assistant", "a2", "r1", list(list(type = "text", text = "done")))
  )
  path <- tempfile(fileext = ".jsonl")
  writeLines(paste(vapply(entries, function(entry) {
    as.character(jsonlite::toJSON(entry, auto_unbox = TRUE, null = "null"))
  }, character(1)), collapse = "\n"), path, useBytes = TRUE)
  index <- .build_claude_history_index(path, sdk_version = "0.3.1")
  page <- .claude_index_page(index, limit = 10L, traversal_id = "t-edit")
  parts <- unlist(lapply(page$messages, `[[`, "content"), recursive = FALSE)
  tool <- Filter(function(part) identical(part$type, "tool-call"), parts)[[1L]]
  expect_identical(tool$result, "updated")
  hunks <- tool$artifact$diffHunks
  expect_length(hunks, 2L)
  expect_identical(hunks[[1L]]$oldStart, 40L)
  expect_identical(hunks[[1L]]$lines[[3L]], "-old line")
})

test_that("history ignores a patch on an error result or a non-Edit tool", {
  msgs <- function(name, is_error) list(
    list(type = "assistant", uuid = "a1", message = list(content = list(list(
      type = "tool_use", id = "t-1", name = name,
      input = list(file_path = "/p/a.R", old_string = "a", new_string = "b", content = "c")
    )))),
    list(type = "user", uuid = "r1", edit_patch = patch_hunks(),
         message = list(content = list(list(
           type = "tool_result", tool_use_id = "t-1", content = "x", is_error = is_error
         ))))
  )
  edit_ok <- .claude_msgs_to_thread(msgs("Edit", FALSE))[[1L]]$content[[1L]]
  expect_length(edit_ok$artifact$diffHunks, 2L)
  edit_err <- .claude_msgs_to_thread(msgs("Edit", TRUE))[[1L]]$content[[1L]]
  expect_null(edit_err$artifact$diffHunks)
  write <- .claude_msgs_to_thread(msgs("Write", FALSE))[[1L]]$content[[1L]]
  expect_null(write$artifact$diffHunks)
})

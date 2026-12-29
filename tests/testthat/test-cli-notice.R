# 0.5.9.9024: divider before a turn the CLI starts after a task notification.

cli_notice_text <- function(summary = NULL, status = "completed") {
  paste0(
    "<task-notification>\n<task-id>t1</task-id>\n<status>", status, "</status>\n",
    if (!is.null(summary)) paste0("<summary>", summary, "</summary>\n"),
    "<result>RAW_RESULT_TEXT</result>\n</task-notification>"
  )
}

cli_notice_msgs <- function(notice_text) {
  list(
    list(type = "user", uuid = "u1", message = list(content = "start it")),
    list(type = "assistant", uuid = "a1", message = list(content = list(
      list(type = "text", text = "launched")
    ))),
    list(type = "user", uuid = "n1", timestamp = "2026-12-29T08:05:00Z",
         message = list(content = notice_text)),
    list(type = "assistant", uuid = "a2", message = list(content = list(
      list(type = "text", text = "it finished")
    )))
  )
}

test_that("a notification that opens a CLI turn becomes a marker, not a bubble", {
  out <- .claude_msgs_to_thread(cli_notice_msgs(cli_notice_text('Agent "Helper" finished')))
  expect_length(out, 3L)
  expect_identical(vapply(out, `[[`, "", "role"), c("user", "assistant", "assistant"))
  notice <- out[[3L]]$metadata$custom$cliNotice
  expect_identical(notice$summary, 'Agent "Helper" finished')
  expect_identical(notice$status, "completed")
  expect_identical(notice$at, "2026-12-29T08:05:00Z")
  expect_null(out[[2L]]$metadata$custom$cliNotice)
  json <- as.character(jsonlite::toJSON(out, auto_unbox = TRUE))
  expect_false(grepl("RAW_RESULT_TEXT|task-notification", json))
})

test_that("summary is optional and truncated", {
  out <- .claude_msgs_to_thread(cli_notice_msgs(cli_notice_text(NULL, "event")))
  notice <- out[[3L]]$metadata$custom$cliNotice
  expect_null(notice$summary)
  expect_identical(notice$status, "event")
  long <- strrep("x", 200)
  notice <- .claude_cli_notice(cli_notice_text(long))
  expect_identical(nchar(notice$summary), 80L)
  expect_true(endsWith(notice$summary, "\u2026"))
  expect_null(.claude_cli_notice("<system-reminder>x</system-reminder>"))
})

test_that("a notification during a turn adds no marker", {
  msgs <- cli_notice_msgs(cli_notice_text("done"))
  # The previous assistant message ends with a tool call: the turn is still open.
  msgs[[2L]]$message$content <- list(list(type = "tool_use", id = "t", name = "Bash", input = list()))
  out <- .claude_msgs_to_thread(msgs)
  expect_null(out[[length(out)]]$metadata$custom$cliNotice)
  # Right after a real user message (sent and notified together).
  out <- .claude_msgs_to_thread(msgs[-2L])
  expect_null(out[[length(out)]]$metadata$custom$cliNotice)
})

test_that("several notifications before one turn are counted", {
  msgs <- cli_notice_msgs(cli_notice_text("first"))
  extra <- list(type = "user", uuid = "n2", timestamp = "2026-12-29T08:06:00Z",
                message = list(content = cli_notice_text("second")))
  out <- .claude_msgs_to_thread(append(msgs, list(extra), after = 3L))
  notice <- out[[3L]]$metadata$custom$cliNotice
  expect_identical(notice$summary, "first")
  expect_identical(notice$count, 2L)
  expect_identical(notice$at, "2026-12-29T08:06:00Z")
})

test_that("history index pages carry the marker", {
  line <- function(type, uuid, parent, content, ...) {
    as.character(jsonlite::toJSON(c(list(
      type = type, uuid = uuid, parentUuid = parent,
      sessionId = "11111111-1111-4111-8111-111111111111",
      timestamp = "2026-12-29T08:05:00Z",
      message = list(role = type, content = content)
    ), list(...)), auto_unbox = TRUE, null = "null"))
  }
  root <- withr::local_tempdir()
  path <- file.path(root, "s.jsonl")
  writeLines(c(
    line("user", "u1", NULL, "start it"),
    line("assistant", "a1", "u1", list(list(type = "text", text = "launched"))),
    line("user", "n1", "a1", cli_notice_text('Agent "Helper" finished')),
    line("assistant", "a2", "n1", list(list(type = "tool_use", id = "tool-1", name = "Bash",
                                            input = list(command = "echo")))),
    line("user", "r1", "a2", list(list(type = "tool_result", tool_use_id = "tool-1",
                                       content = "ok", is_error = FALSE))),
    line("assistant", "a3", "r1", list(list(type = "text", text = "done")))
  ), path)
  index <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  page <- .claude_index_page(index, traversal_id = "t")
  ids <- vapply(page$messages, `[[`, "", "id")
  expect_identical(ids, c("h-u1", "h-a1", "h-a2", "h-a3"))
  notice <- page$messages[[3L]]$metadata$custom$cliNotice
  expect_identical(notice$summary, 'Agent "Helper" finished')
  expect_identical(notice$at, "2026-12-29T08:05:00Z")
  expect_null(page$messages[[4L]]$metadata$custom$cliNotice)
  json <- as.character(jsonlite::toJSON(page$messages, auto_unbox = TRUE))
  expect_false(grepl("RAW_RESULT_TEXT", json, fixed = TRUE))
})

test_that("escaped summaries are decoded", {
  notice <- .claude_cli_notice(cli_notice_text("Background command &quot;a &amp;&amp; b&quot; completed"))
  expect_identical(notice$summary, 'Background command "a && b" completed')
})

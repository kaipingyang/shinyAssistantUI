# 0.5.8.9055: ToolSearch answers with `tool_reference` blocks, not text. The
# card must show which tools were loaded, live and from history, and a result
# made only of blocks we cannot show must still finish the card. Synthetic data.

ref_user_message <- function(content, tool_use_result = NULL) {
  structure(
    list(content = content, tool_use_result = tool_use_result),
    class = c("UserMessage", "list")
  )
}

ref_result_block <- function(id, content) {
  structure(
    list(tool_use_id = id, content = content, is_error = NULL),
    class = c("ToolResultBlock", "list")
  )
}

tool_ref <- function(name) list(type = "tool_reference", tool_name = name)

toolsearch_structured <- function(...) {
  list(matches = as.list(c(...)), query = "select:WebSearch", total_deferred_tools = 17L)
}

test_that("live ToolSearch result lists the loaded tools", {
  message <- ref_user_message(
    list(ref_result_block("ts1", list(tool_ref("WebSearch")))),
    toolsearch_structured("WebSearch")
  )
  result <- .claude_user_tool_results(message)[[1L]]
  expect_identical(result$result, "Loaded tools: WebSearch")
  expect_identical(result$structured$matches, list("WebSearch"))

  # Without the record's tool_use_result (e.g. a resent block) the blocks alone suffice.
  bare <- ref_user_message(list(ref_result_block(
    "ts2", list(tool_ref("WebSearch"), tool_ref("WebFetch"))
  )))
  expect_identical(.claude_user_tool_results(bare)[[1L]]$result, "Loaded tools: WebSearch, WebFetch")
})

test_that("live result with no usable content still gives the card a result", {
  unknown <- ref_user_message(list(ref_result_block("u1", list(list(type = "mystery")))))
  expect_identical(.claude_user_tool_results(unknown)[[1L]]$result, "(no text result)")
  empty <- ref_user_message(list(ref_result_block("u2", NULL)))
  expect_identical(.claude_user_tool_results(empty)[[1L]]$result, "(no text result)")
})

history_tool_msgs <- function(result_content, tool_use_result = NULL) {
  list(
    list(type = "user", uuid = "u0", message = list(content = "find a tool")),
    list(type = "assistant", uuid = "a1", message = list(content = list(
      list(type = "tool_use", id = "ts1", name = "ToolSearch",
           input = list(query = "select:WebSearch"))
    ))),
    list(type = "user", uuid = "u1", tool_use_result = tool_use_result,
         message = list(content = list(
           list(type = "tool_result", tool_use_id = "ts1", content = result_content)
         )))
  )
}

history_tool_part <- function(thread) {
  for (entry in thread) for (part in entry$content) {
    if (identical(part$type, "tool-call")) return(part)
  }
  NULL
}

test_that("history ToolSearch result lists the loaded tools, not Session ended", {
  part <- history_tool_part(.claude_msgs_to_thread(history_tool_msgs(
    list(tool_ref("WebSearch")), toolsearch_structured("WebSearch")
  )))
  expect_identical(part$result, "Loaded tools: WebSearch")
  expect_false(part$isError)
})

test_that("history result with only unknown blocks completes instead of Session ended", {
  part <- history_tool_part(.claude_msgs_to_thread(history_tool_msgs(list(list(type = "mystery")))))
  expect_identical(part$result, "(no text result)")
})

test_that("history tool call with no result record still says Session ended", {
  msgs <- history_tool_msgs(list(tool_ref("WebSearch")))[1:2]
  expect_identical(history_tool_part(.claude_msgs_to_thread(msgs))$result, "Session ended")
})

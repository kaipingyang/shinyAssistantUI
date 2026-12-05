usage_fixture <- function() list(
  categories = list(
    list(id = "sys", name = "System tools", tokens = 6408L, color = "inactive", kind = "system"),
    list(id = "msg", name = "Messages", tokens = 7419L, color = "#ff00aa"),
    list(name = "Evil", tokens = 1L, color = "red; background:url(x)"),
    list(name = "No tokens"),
    list(tokens = 5L)
  ),
  totalTokens = 15899L, maxTokens = 990000L, rawMaxTokens = 1000000L, percentage = 2L,
  model = "claude-test", autoCompactThreshold = 967000L, isAutoCompactEnabled = TRUE,
  messageBreakdown = list(toolCallTokens = 82L, toolResultTokens = 250L, attachmentTokens = 0L,
                          somethingNew = 5L),
  memoryFiles = list(list(path = "/home/someone/private/CLAUDE.md", tokens = 120L)),
  mcpTools = list(list(name = "a"), list(name = "b")),
  skills = list(totalSkills = 13L, includedSkills = 12L, tokens = 2072L)
)

test_that("context view is structured and safe", {
  view <- .claude_context_view(usage_fixture())
  expect_equal(view$model, "claude-test")
  expect_equal(view$totalTokens, 15899)
  expect_equal(view$maxTokens, 1e6)
  expect_equal(view$percentage, 2)
  expect_equal(view$autoCompact, list(enabled = TRUE, threshold = 967000))
  expect_equal(vapply(view$categories, `[[`, "", "name"), c("System tools", "Messages", "Evil"))
  expect_equal(view$categories[[1]]$color, "inactive")
  expect_equal(view$categories[[2]]$color, "#ff00aa")
  expect_null(view$categories[[3]]$color)
  expect_equal(view$breakdown, list(list(label = "Tool calls", tokens = 82), list(label = "Tool results", tokens = 250)))
  expect_equal(view$memoryFiles, list(list(name = "CLAUDE.md", tokens = 120)))
  expect_false(grepl("private", jsonlite::toJSON(view, auto_unbox = TRUE)))
  expect_equal(view$mcpToolCount, 2L)
  expect_equal(view$skillCount, 12)
  expect_null(.claude_context_view(NULL))
  empty <- .claude_context_view(list())
  expect_equal(empty$categories, list())
  expect_null(empty$totalTokens)
})

test_that("context_view action reports through ok / err", {
  events <- list()
  ok <- function(msg, value = NULL) events[[length(events) + 1L]] <<- list("ok", value)
  err <- function(msg) events[[length(events) + 1L]] <<- list("error", msg)
  .claude_run_context_view(NULL, ok, err)
  expect_false(events[[1]][[2]]$connected)
  client <- list(get_context_usage_async = function(timeout_ms = 5000L, on_fulfilled = NULL, on_rejected = NULL) {
    on_fulfilled(usage_fixture())
  })
  .claude_run_context_view(client, ok, err)
  expect_true(events[[2]][[2]]$connected)
  expect_equal(events[[2]][[2]]$view$totalTokens, 15899)
  failing <- list(get_context_usage_async = function(timeout_ms = 5000L, on_fulfilled = NULL, on_rejected = NULL) {
    on_rejected(simpleError("timeout"))
  })
  .claude_run_context_view(failing, ok, err)
  expect_equal(events[[3]], list("error", "timeout"))
  old <- list(get_context_usage_async = function(timeout_ms = 5000L) NULL)
  .claude_run_context_view(old, ok, err)
  expect_match(events[[4]][[2]], "Update ClaudeAgentSDK")
})

test_that("Claude handler advertises the context view capability", {
  skip_if_not_installed("ClaudeAgentSDK")
  expect_equal(attr(make_claude_handler(), "ui_capabilities")$context_view$version, 1L)
})

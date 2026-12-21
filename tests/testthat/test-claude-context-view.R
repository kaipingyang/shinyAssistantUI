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
  mcpTools = list(list(name = "a", serverName = "srv", tokens = 10L),
                  list(name = "b", serverName = "srv", tokens = 900L)),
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
  expect_equal(view$mcpTools, list(list(name = "b", server = "srv", tokens = 900),
                                   list(name = "a", server = "srv", tokens = 10)))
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

test_that("MCP tool rows are bounded, named, largest first", {
  tools <- lapply(seq_len(260), function(i) list(name = paste0("tool_", i), serverName = "s", tokens = i))
  tools[[5]] <- list(serverName = "s", tokens = 99999L)
  tools[[6]] <- list(name = strrep("x", 400), tokens = 1L)
  view <- .claude_context_view(list(mcpTools = tools))
  expect_equal(view$mcpToolCount, 260L)
  expect_length(view$mcpTools, 200L)
  expect_equal(view$mcpTools[[1]], list(name = "tool_260", server = "s", tokens = 260))
  expect_false(any(vapply(view$mcpTools, function(row) nchar(row$name) > 120L, logical(1))))
  expect_equal(.context_mcp_rows(list(list(toolName = "t", server_name = "x")), max_rows = 5L),
               list(list(name = "t", server = "x", tokens = NULL)))
  expect_equal(.context_mcp_rows(NULL), list())
  expect_equal(.claude_context_view(list())$mcpTools, list())
})

test_that("usage events carry the cache split only when the backend sends it", {
  sent <- list()
  handler <- function(message, on_usage, on_done, ...) {
    on_usage(cost_usd = 0.1, tokens = 64000, turns = 1)
    on_usage(cost_usd = 0.2, tokens = 64012, context_tokens = 62400, turns = 2,
             duration_ms = 84200, model = "m", context_window = 200000L,
             input_tokens = 1600, cache_read_tokens = 58100, cache_write_tokens = 4312)
    on_done()
  }
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = handler)
  }, {
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input = list(
      text = "hi", threadId = "thread-u", runId = "run-u", attachments = list(), ts = 1
    ))
    for (i in seq_len(100L)) {
      later::run_now(0.01)
      session$flushReact()
      if (any(vapply(sent, function(x) identical(x$type, "chat_input:done"), logical(1)))) break
    }
    usage <- Filter(function(x) identical(x$type, "chat_input:usage"), sent)
    expect_length(usage, 2L)
    expect_false(any(c("inputTokens", "cacheReadTokens", "cacheWriteTokens") %in% names(usage[[1L]]$message)))
    second <- usage[[2L]]$message
    expect_identical(second$tokens, 64012)
    expect_identical(second$inputTokens, 1600)
    expect_identical(second$cacheReadTokens, 58100)
    expect_identical(second$cacheWriteTokens, 4312)
    expect_identical(second$threadId, "thread-u")
  })
})

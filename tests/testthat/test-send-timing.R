fake_clock <- function() {
  state <- new.env(parent = emptyenv())
  state$t <- 100
  list(now = function() state$t, advance = function(secs) state$t <- state$t + secs)
}

msg <- function(cls, ...) structure(list(...), class = cls)

test_that("cold send splits every stage and records the CLI version", {
  clock <- fake_clock()
  timing <- shinyAssistantUI:::.new_send_timing(now = clock$now)
  clock$advance(0.5); timing$mark("cold-connect")
  clock$advance(2.0); timing$mark("consumer-acquire")
  clock$advance(0.1); timing$mark("sending")
  clock$advance(0.02); timing$mark("awaiting-model")
  clock$advance(0.3)
  expect_false(timing$observe(msg("SystemMessage", subtype = "init",
                                  data = list(claude_code_version = "2.1.355"))))
  clock$advance(1.0)
  expect_false(timing$observe(msg("StreamEvent", event = list(type = "message_start"))))
  expect_true(timing$observe(msg("StreamEvent", event = list(
    type = "content_block_delta", delta = list(type = "text_delta", text = "x")))))
  expect_false(timing$observe(msg("StreamEvent", event = list(
    type = "content_block_delta", delta = list(type = "text_delta", text = "y")))))
  row <- timing$take("thread-a", reused_client = FALSE, resumed = TRUE)
  expect_identical(row[c("modelSwitchMs", "coldConnectMs", "consumerAcquireMs",
                         "sendingMs", "firstEventMs", "firstTokenMs")],
                   list(modelSwitchMs = 0, coldConnectMs = 2000, consumerAcquireMs = 100,
                        sendingMs = 20, firstEventMs = 320, firstTokenMs = 1320))
  expect_identical(row[c("tokenSeen", "reusedClient", "resumed", "cliVersion")],
                   list(tokenSeen = "true", reusedClient = "false", resumed = "true",
                        cliVersion = 2001355))
  expect_identical(row$threadKey, shinyAssistantUI:::.claude_short_key("thread-a"))
  expect_null(timing$take("thread-a", FALSE, TRUE))
  expect_false(is.null(shinyAssistantUI:::.diagnostics_canonical_row("send_timing", row)))
})

test_that("reused send with no token reports zero token time and unknown version", {
  clock <- fake_clock()
  timing <- shinyAssistantUI:::.new_send_timing(now = clock$now)
  timing$mark("model-switch")
  clock$advance(0.25); timing$mark("consumer-acquire")
  clock$advance(0.01); timing$mark("sending")
  clock$advance(0.01); timing$mark("awaiting-model")
  clock$advance(0.5)
  expect_false(timing$observe(msg("ResultMessage", subtype = "success")))
  row <- timing$take("thread-b", reused_client = TRUE, resumed = FALSE)
  expect_identical(row$modelSwitchMs, 250)
  expect_identical(row$coldConnectMs, 0)
  expect_identical(row$firstEventMs, 510)
  expect_identical(row$firstTokenMs, 0)
  expect_identical(row[c("tokenSeen", "reusedClient", "cliVersion")],
                   list(tokenSeen = "false", reusedClient = "true", cliVersion = 0))
  expect_false(is.null(shinyAssistantUI:::.diagnostics_canonical_row("send_timing", row)))
})

test_that("token classifier ignores sub-agent output and counts tool starts", {
  is_token <- shinyAssistantUI:::.send_timing_is_token
  expect_true(is_token(msg("StreamEvent", event = list(
    type = "content_block_start", content_block = list(type = "tool_use")))))
  expect_false(is_token(msg("StreamEvent", parent_tool_use_id = "toolu_1", event = list(
    type = "content_block_delta", delta = list(type = "text_delta")))))
  expect_false(is_token(msg("StreamEvent", event = list(
    type = "content_block_delta", delta = list(type = "thinking_delta")))))
  expect_identical(shinyAssistantUI:::.send_timing_version_code("bad"), 0)
})

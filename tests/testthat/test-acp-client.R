# Plan 170: generic ACP (Agent Client Protocol) client over stdio.
skip_if_not_installed("processx")
skip_if_not_installed("later")
skip_if_not_installed("promises")

peer_script <- function() {
  p <- test_path("fixtures", "fake_acp_peer.R")
  skip_if_not(file.exists(p))
  normalizePath(p)
}
`%||%` <- function(x, y) if (is.null(x)) y else x

new_client <- function(mode = "normal", chunks = 5, delay = 0.05, on_notification = NULL,
                       on_request = NULL, env = parent.frame(), ...) {
  client <- shinyAssistantUI:::.acp_client(
    command = file.path(R.home("bin"), "Rscript"),
    args = c("--vanilla", peer_script()),
    env = c(ACP_MODE = mode, ACP_CHUNKS = as.character(chunks), ACP_DELAY = as.character(delay),
            R_LIBS = paste(.libPaths(), collapse = ":")),
    on_notification = on_notification, on_request = on_request, ...
  )
  withr::defer(client$close(), envir = env)
  client
}

# Drive the event loop until `cond()` is TRUE.
pump_until <- function(cond, secs = 20) {
  deadline <- Sys.time() + secs
  while (!isTRUE(cond()) && Sys.time() < deadline) later::run_now(0.01)
  isTRUE(cond())
}
settle <- function(p, secs = 20) {
  box <- new.env(); box$done <- FALSE
  promises::then(p, function(v) { box$value <- v; box$done <- TRUE },
                 function(e) { box$error <- e; box$done <- TRUE })
  expect_true(pump_until(function() box$done, secs))
  box
}

test_that("requests resolve with their own responses", {
  client <- new_client()
  init <- settle(client$request("initialize", list(protocolVersion = 1L)))
  expect_identical(init$value$agentInfo$name, "fake-acp")
  sess <- settle(client$request("session/new", list(cwd = tempdir(), mcpServers = list())))
  expect_identical(sess$value$sessionId, "s1")
  missing <- settle(client$request("nope/method", list()))
  expect_s3_class(missing$error, "acp_error")
  expect_identical(missing$error$code, -32601L)
})

test_that("notifications stream in order while the prompt is running", {
  seen <- character()
  client <- new_client(chunks = 6, delay = 0.05, on_notification = function(method, params) {
    if (identical(params$update$sessionUpdate, "agent_message_chunk")) seen <<- c(seen, params$update$content$text)
  })
  settle(client$request("initialize", list(protocolVersion = 1L)))
  prompt <- client$request("session/prompt", list(sessionId = "s1", prompt = list()))
  expect_true(pump_until(function() length(seen) >= 2L))
  partial <- length(seen)
  res <- settle(prompt)
  expect_identical(res$value$stopReason, "end_turn")
  expect_length(seen, 6L)
  expect_true(partial < 6L)   # chunks arrived before the prompt finished
  expect_identical(seen, sort(seen))
})

test_that("chunks are delivered while being produced, not at the end", {
  arrivals <- list()
  client <- new_client(chunks = 10, delay = 0.1, on_notification = function(method, params) {
    text <- params$update$content$text %||% ""
    sent <- as.numeric(sub("^\\[c[0-9]+@([0-9.]+)\\]$", "\\1", text))
    arrivals[[length(arrivals) + 1L]] <<- c(sent = sent, seen = as.numeric(Sys.time()))
  })
  settle(client$request("initialize", list(protocolVersion = 1L)))
  settle(client$request("session/prompt", list(sessionId = "s1", prompt = list())))
  m <- do.call(rbind, arrivals)
  lag <- m[, "seen"] - m[, "sent"]
  expect_equal(nrow(m), 10L)
  expect_lt(stats::median(lag), 0.2)
  expect_gt(diff(range(m[, "seen"])), 0.7 * diff(range(m[, "sent"])))
})

test_that("the event loop stays responsive during a stream", {
  ticks <- 0L
  client <- new_client(chunks = 10, delay = 0.05)
  settle(client$request("initialize", list(protocolVersion = 1L)))
  # The ticker reschedules itself, so it must be cancelled when the test ends:
  # a leaked forever-timer keeps the global later loop busy and made later
  # files (shiny::testServer in test-addin-plugin-boundary.R) hang in a
  # single-process suite run (OPT-023).
  cancel_tick <- NULL
  tick <- function() { ticks <<- ticks + 1L; cancel_tick <<- later::later(tick, 0.02) }
  cancel_tick <- later::later(tick, 0.02)
  withr::defer(cancel_tick())
  settle(client$request("session/prompt", list(sessionId = "s1", prompt = list())))
  expect_gt(ticks, 10L)
})

test_that("lines split across reads are reassembled", {
  seen <- 0L
  client <- new_client(mode = "split", chunks = 4, on_notification = function(method, params) seen <<- seen + 1L)
  settle(client$request("initialize", list(protocolVersion = 1L)))
  res <- settle(client$request("session/prompt", list(sessionId = "s1", prompt = list())))
  expect_identical(res$value$stopReason, "end_turn")
  expect_identical(seen, 4L)
})

test_that("agent requests are answered, also asynchronously", {
  asked <- NULL; updates <- character()
  client <- new_client(mode = "permission", chunks = 1,
    on_notification = function(method, params) updates <<- c(updates, params$update$sessionUpdate),
    on_request = function(method, params) {
      asked <<- method
      promises::promise(function(resolve, reject) later::later(function()
        resolve(list(outcome = list(outcome = "selected", optionId = "allow"))), 0.1))
    })
  settle(client$request("initialize", list(protocolVersion = 1L)))
  res <- settle(client$request("session/prompt", list(sessionId = "s1", prompt = list())))
  expect_identical(asked, "session/request_permission")
  expect_identical(res$value$stopReason, "end_turn")
  expect_true("tool_call_update" %in% updates)
})

test_that("an unhandled agent request gets a method-not-found error, not a hang", {
  client <- new_client(mode = "permission", chunks = 1)
  settle(client$request("initialize", list(protocolVersion = 1L)))
  res <- settle(client$request("session/prompt", list(sessionId = "s1", prompt = list())))
  expect_identical(res$value$stopReason, "end_turn")
})

test_that("cancel stops the stream", {
  seen <- 0L
  client <- new_client(chunks = 50, delay = 0.05, on_notification = function(method, params) seen <<- seen + 1L)
  settle(client$request("initialize", list(protocolVersion = 1L)))
  prompt <- client$request("session/prompt", list(sessionId = "s1", prompt = list()))
  expect_true(pump_until(function() seen >= 3L))
  client$notify("session/cancel", list(sessionId = "s1"))
  res <- settle(prompt)
  expect_identical(res$value$stopReason, "cancelled")
  expect_lt(seen, 50L)
})

test_that("errors and peer exit reject pending requests", {
  client <- new_client(mode = "error")
  settle(client$request("initialize", list(protocolVersion = 1L)))
  res <- settle(client$request("session/prompt", list(sessionId = "s1", prompt = list())))
  expect_s3_class(res$error, "acp_error")
  expect_match(conditionMessage(res$error), "boom")

  gone <- new_client(mode = "exit_after_init")
  settle(gone$request("initialize", list(protocolVersion = 1L)))
  res <- settle(gone$request("session/new", list(cwd = tempdir())))
  expect_s3_class(res$error, "acp_closed")
  expect_false(gone$is_alive())
})

test_that("close stops the process and rejects later requests", {
  client <- new_client()
  settle(client$request("initialize", list(protocolVersion = 1L)))
  pid <- client$pid()
  client$close()
  expect_true(pump_until(function() !client$is_alive(), 5))
  res <- settle(client$request("session/new", list()))
  expect_s3_class(res$error, "acp_closed")
  expect_false(isTRUE(tryCatch(tools::pskill(pid, 0L), error = function(e) FALSE)))
})

test_that("an agent that writes a lot to stderr does not block", {
  client <- new_client(mode = "stderr_flood")
  res <- settle(client$request("initialize", list(protocolVersion = 1L)), 30)
  expect_identical(res$value$agentInfo$name, "fake-acp")
})

test_that("a malformed error response rejects only that request and polling continues", {
  client <- new_client()
  settle(client$request("initialize", list(protocolVersion = 1L)))
  bad <- settle(client$request("bad/error", list()))
  expect_s3_class(bad$error, "acp_error")
  ok <- settle(client$request("session/new", list(cwd = tempdir())))
  expect_identical(ok$value$sessionId, "s1")
})

test_that("response ids are matched with their type", {
  client <- new_client()
  res <- settle(client$request("string/id", list()))
  expect_identical(res$value$ok, "typed")
})

test_that("UTF-8 split inside a character is reassembled", {
  client <- new_client()
  res <- settle(client$request("utf8/split", list()))
  expect_identical(res$value$text, "\u7814\u7a76\u5c5e\u6027 \u00e9t\u00e9")
})

test_that("a non-condition rejection from on_request still answers the agent", {
  client <- new_client(mode = "permission", chunks = 1,
    on_request = function(method, params) promises::promise_reject("plain string"))
  settle(client$request("initialize", list(protocolVersion = 1L)))
  res <- settle(client$request("session/prompt", list(sessionId = "s1", prompt = list())))
  expect_identical(res$value$stopReason, "end_turn")
})

test_that("an oversized message closes the client, terminated or not", {
  seen <- 0L
  client <- new_client(chunks = 3, max_line_bytes = 64L, on_notification = function(...) seen <<- seen + 1L)
  res <- settle(client$request("initialize", list(protocolVersion = 1L)))   # the reply line is > 64 bytes
  expect_s3_class(res$error, "acp_protocol")
  expect_identical(seen, 0L)
  expect_true(pump_until(function() !client$is_alive(), 5))

  partial <- new_client(mode = "split", chunks = 1, max_line_bytes = 150L)   # init reply ~143 B, chunk ~170 B
  res <- settle(partial$request("initialize", list(protocolVersion = 1L)))
  expect_identical(res$value$agentInfo$name, "fake-acp")
  out <- settle(partial$request("session/prompt", list(sessionId = "s1", prompt = list())))
  expect_s3_class(out$error, "acp_protocol")   # the chunk line arrives in two reads
})

test_that("on_response runs synchronously before later lines of the same read batch (Plan 174)", {
  # In-memory process: one read returns the prompt response followed by an update.
  fake <- new.env()
  fake$out <- character()
  fake$written <- character()
  fake_process <- function(...) list(
    is_alive = function() TRUE,
    write_input = function(text) { fake$written <- c(fake$written, text); invisible(NULL) },
    read_output = function() { out <- paste(fake$out, collapse = ""); fake$out <- character(); out },
    read_error = function() "",
    kill_tree = function() invisible(NULL),
    wait = function(...) invisible(NULL),
    get_exit_status = function() 0L,
    get_pid = function() 0L
  )
  order <- character()
  client <- shinyAssistantUI:::.acp_client(
    command = "fake", process_factory = fake_process,
    on_notification = function(method, params) order <<- c(order, "notification")
  )
  withr::defer(client$close())
  prompt <- client$request("session/prompt", list(sessionId = "s1"),
                           on_response = function(message) {
                             order <<- c(order, paste0("response:", message$result$stopReason))
                           })
  promises::then(prompt, function(value) order <<- c(order, "resolved"))
  fake$out <- paste0(
    '{"jsonrpc":"2.0","id":1,"result":{"stopReason":"end_turn"}}\n',
    '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1"}}\n'
  )
  expect_true(pump_until(function() "resolved" %in% order, secs = 5))
  expect_identical(order, c("response:end_turn", "notification", "resolved"))

  # A failing hook never blocks settlement; error responses also reach the hook.
  seen <- NULL
  failing <- client$request("x", NULL, on_response = function(message) stop("boom"))
  errored <- client$request("y", NULL, on_response = function(message) seen <<- message$error$code)
  promises::catch(errored, function(e) NULL)  # handled before the pump
  fake$out <- paste0('{"jsonrpc":"2.0","id":2,"result":{}}\n',
                     '{"jsonrpc":"2.0","id":3,"error":{"code":-32000,"message":"nope"}}\n')
  expect_false(is.null(settle(failing)$value))
  expect_s3_class(settle(errored)$error, "acp_error")
  expect_identical(seen, -32000L)
})

test_that("this file leaves no self-rescheduling timers on the global loop (OPT-023)", {
  # Every client is closed by its defer; a bounded drain must empty the loop.
  expect_true(pump_until(function() later::loop_empty(), secs = 10))
})

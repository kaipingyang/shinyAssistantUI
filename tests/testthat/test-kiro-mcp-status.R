# Plan 201: Kiro MCP status for the inspector's MCP tab (status + reconnect).
skip_if_not_installed("later")
skip_if_not_installed("promises")

mcp_pump_until <- function(condition, seconds = 5) {
  deadline <- Sys.time() + seconds
  while (!isTRUE(condition()) && Sys.time() < deadline) later::run_now(0.01)
  isTRUE(condition())
}

# Records requests; session/new answers a v3-style id; notifications are pushed by the test.
mcp_fake_client <- function(session_id = "sess_mcp-1") {
  log <- new.env(parent = emptyenv())
  log$requests <- list()
  factory <- function(on_notification = NULL, ...) {
    log$notify <- on_notification
    list(
      request = function(method, params = NULL, on_response = NULL) {
        log$requests[[length(log$requests) + 1L]] <- list(method = method, params = params)
        if (identical(method, "session/new")) return(promises::promise_resolve(list(sessionId = session_id)))
        if (identical(method, "session/prompt")) {
          if (is.function(on_response)) on_response(list(result = list(stopReason = "end_turn")))
          return(promises::promise_resolve(list(stopReason = "end_turn")))
        }
        if (identical(method, "_kiro/mcp/resetServer")) return(promises::promise_resolve(list(success = TRUE)))
        promises::promise_resolve(list())
      },
      notify = function(method, params = NULL) invisible(TRUE),
      close = function() invisible(TRUE)
    )
  }
  list(log = log, factory = factory)
}

mcp_run_turn <- function(handler, thread_id) {
  state <- new.env(parent = emptyenv())
  state$done <- FALSE
  handler(message = "hi", thread_id = thread_id, attachments = list(),
          on_chunk = function(text) NULL, on_done = function(...) state$done <- TRUE,
          on_error = function(message) state$error <- message,
          on_tool_call = function(...) NULL, on_tool_result = function(...) NULL,
          is_cancelled = function() FALSE, register_cancel = function(fn) NULL)
  expect_true(mcp_pump_until(function() isTRUE(state$done)))
  state
}

probe_servers <- list(
  list(name = "probe_ok", status = "connected",
       tools = list(list(name = "echo", disabled = FALSE)),
       prompts = list(), `_meta` = list(kiro = list(resource = list(krn = "krn:session:x")))),
  list(name = "probe_broken", status = "failed", failedAuthorization = FALSE,
       errorMessage = "spawn /tmp/x/no-such-mcp-server ENOENT"),
  list(name = "remote", status = "failed", failedAuthorization = TRUE,
       errorMessage = "401 from https://mcp.example.test/v1?token=abc"),
  list(name = "slow", status = "connecting"),
  list(status = "connected")
)

test_that("Kiro MCP status maps to the shared view with display fields only", {
  view <- shinyAssistantUI:::.kiro_mcp_servers_view(probe_servers)
  expect_identical(vapply(view, function(s) s$name, ""), c("probe_ok", "probe_broken", "remote", "slow"))
  expect_identical(vapply(view, function(s) s$status, ""), c("connected", "failed", "needs-auth", "pending"))
  expect_identical(view[[1L]]$toolCount, 1L)
  expect_null(view[[4L]]$toolCount)
  expect_identical(view[[2L]]$error, "spawn /tmp/x/no-such-mcp-server ENOENT")
  for (server in view) expect_true(all(names(server) %in% c("name", "status", "error", "toolCount")))
  expect_false(grepl("example.test|token=abc|krn:", jsonlite::toJSON(view, auto_unbox = TRUE)))
})

test_that("MCP error text is scrubbed and shortened", {
  scrub <- shinyAssistantUI:::.kiro_mcp_scrub_error
  expect_identical(scrub("failed: https://host.example/a?b=c"), "failed: <url>")
  expect_identical(scrub("ENOENT (see https://host.example/x)"), "ENOENT (see <url>)")
  expect_identical(scrub("bad token=s3cr3tvalue here"), "bad token=<redacted> here")
  expect_identical(scrub(paste("key", strrep("A", 40))), "key <redacted>")
  long <- scrub(strrep("word ", 200))
  expect_lte(nchar(long), 301L)
  expect_null(scrub(""))
  expect_null(scrub(NULL))
})

test_that("v2 per-server notifications update the view", {
  upsert <- shinyAssistantUI:::.kiro_mcp_upsert
  view <- upsert(NULL, "a", "connected")
  view <- upsert(view, "b", "failed", error = "boom")
  view <- upsert(view, "a", "failed", error = "lost")
  expect_identical(vapply(view, function(s) s$status, ""), c("failed", "failed"))
  expect_identical(view[[1L]]$error, "lost")
})

test_that("the handler keeps the latest status per session and resets through ACP", {
  rec <- mcp_fake_client()
  handler <- make_kiro_handler(command = "unused", client_factory = rec$factory)
  withr::defer(attr(handler, "teardown")())
  expect_null(attr(handler, "mcp_status")("t1"))
  expect_error(attr(handler, "mcp_reset")("t1", "probe_ok"), "No active Kiro session")
  mcp_run_turn(handler, "t1")
  expect_identical(attr(handler, "mcp_status")("t1"), list())
  rec$log$notify("_kiro/mcp/status", list(sessionId = "sess_mcp-1", servers = probe_servers))
  view <- attr(handler, "mcp_status")("t1")
  expect_length(view, 4L)
  rec$log$notify("_kiro/mcp/status", list(sessionId = "sess_mcp-1",
                                          servers = list(list(name = "probe_ok", status = "connecting"))))
  expect_identical(attr(handler, "mcp_status")("t1")[[1L]]$status, "pending")
  # Another session's status does not leak into this thread.
  rec$log$notify("_kiro/mcp/status", list(sessionId = "sess_other", servers = probe_servers))
  expect_length(attr(handler, "mcp_status")("t1"), 1L)
  reply <- NULL
  promises::then(attr(handler, "mcp_reset")("t1", "probe_ok"), function(value) reply <<- value)
  expect_true(mcp_pump_until(function() !is.null(reply)))
  sent <- Filter(function(r) identical(r$method, "_kiro/mcp/resetServer"), rec$log$requests)
  expect_length(sent, 1L)
  expect_identical(sent[[1L]]$params, list(sessionId = "sess_mcp-1", serverName = "probe_ok", startOAuth = FALSE))
})

test_that("reconnect is only offered for v3 sessions", {
  rec <- mcp_fake_client(session_id = "legacy-1")
  handler <- make_kiro_handler(command = "unused", client_factory = rec$factory)
  withr::defer(attr(handler, "teardown")())
  mcp_run_turn(handler, "t1")
  rec$log$notify("_kiro.dev/mcp/server_initialized", list(sessionId = "legacy-1", serverName = "a"))
  rec$log$notify("_kiro.dev/mcp/server_init_failure",
                 list(sessionId = "legacy-1", serverName = "b", error = "spawn ENOENT"))
  view <- attr(handler, "mcp_status")("t1")
  expect_identical(vapply(view, function(s) s$status, ""), c("connected", "failed"))
  expect_identical(view[[2L]]$error, "spawn ENOENT")
  expect_error(attr(handler, "mcp_reset")("t1", "a"), "current Kiro engine")
})

mcp_results <- function() {
  out <- new.env(parent = emptyenv())
  out$items <- list()
  out$ok <- function(msg, value = NULL) out$items[[length(out$items) + 1L]] <- list(status = "ok", msg = msg, value = value)
  out$err <- function(msg) out$items[[length(out$items) + 1L]] <- list(status = "error", msg = msg)
  out$progress <- function(msg) out$items[[length(out$items) + 1L]] <- list(status = "progress", msg = msg)
  out
}

test_that("status, reconnect and toggle actions report through the action channel", {
  run <- shinyAssistantUI:::.kiro_run_mcp_action
  out <- mcp_results()
  run(list(kind = "status"), "t1", function(id) NULL, NULL, out$ok, out$err, out$progress)
  expect_identical(out$items[[1L]]$value, list(servers = NULL, connected = FALSE))

  views <- list(
    list(list(name = "a", status = "pending")),
    list(list(name = "a", status = "connected", toolCount = 2L))
  )
  calls <- 0L
  out <- mcp_results()
  reset_calls <- character()
  run(list(kind = "reconnect", name = "a"), "t1",
      function(id) if (calls < 2L) { calls <<- calls + 1L; views[[1L]] } else views[[2L]],
      function(id, name) { reset_calls <<- c(reset_calls, name); promises::promise_resolve(list(success = TRUE)) },
      out$ok, out$err, out$progress, poll = 0.05, first_delay = 0.05)
  expect_true(mcp_pump_until(function() any(vapply(out$items, function(i) i$status, "") == "ok")))
  expect_identical(reset_calls, "a")
  expect_identical(out$items[[1L]]$status, "progress")
  final <- out$items[[length(out$items)]]
  expect_identical(final$value$servers[[1L]]$status, "connected")

  out <- mcp_results()
  run(list(kind = "toggle", name = "a", enabled = FALSE), "t1", function(id) list(), NULL,
      out$ok, out$err, out$progress)
  expect_identical(out$items[[1L]]$status, "error")
  expect_match(out$items[[1L]]$msg, "not available with Kiro")

  out <- mcp_results()
  run(list(kind = "reconnect", name = "a"), "t1", function(id) NULL, function(...) stop("unused"),
      out$ok, out$err, out$progress)
  expect_match(out$items[[1L]]$msg, "No active Kiro session")
})

test_that("the Kiro shell routes MCP actions to the thread's project handler", {
  inner <- function(...) NULL
  attr(inner, "mcp_status") <- function(thread_id) list(list(name = "x", status = "connected"))
  attr(inner, "mcp_reset") <- function(thread_id, name) promises::promise_resolve(list(success = TRUE))
  seen <- NULL
  adapter <- list(handler_for = function(project) { seen <<- project; inner },
                  set_permission_mode = function(mode) NULL)
  shell <- shinyAssistantUI:::.kiro_shell_handler(adapter, project_for = function(thread_id, project) "/proj")
  caps <- attr(shell, "ui_capabilities")
  expect_identical(caps$mcp, list(version = 1L, toggle = FALSE))
  sent <- list()
  attr(shell, "action_handler")("mcp_status", thread_id = "t1",
    send_action_result = function(msg, status, value = NULL) sent[[length(sent) + 1L]] <<- list(status, value))
  expect_identical(seen, "/proj")
  expect_identical(sent[[1L]][[1L]], "ok")
  expect_identical(sent[[1L]][[2L]]$servers[[1L]]$name, "x")
  attr(shell, "action_handler")("mcp_toggle:off:x", thread_id = "t1",
    send_action_result = function(msg, status, value = NULL) sent[[length(sent) + 1L]] <<- list(status, msg))
  expect_identical(sent[[2L]][[1L]], "error")
})

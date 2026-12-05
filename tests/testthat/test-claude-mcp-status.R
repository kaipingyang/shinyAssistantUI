test_that("MCP view keeps display fields and drops server config", {
  response <- list(mcpServers = list(
    list(name = "r_session", status = "connected",
         serverInfo = list(name = "r", version = "1.2.0"),
         config = list(command = "Rscript", env = list(TOKEN = "SECRET_SENTINEL")),
         scope = "dynamic", tools = list(list(name = "run_r"), list(name = "view"))),
    list(name = "github", status = "failed", error = strrep("x", 400), tools = NULL),
    list(name = "odd", status = "weird"),
    list(status = "connected"),
    "not a list"
  ))
  view <- .claude_mcp_servers_view(response)
  expect_length(view, 3L)
  expect_equal(view[[1]]$name, "r_session")
  expect_equal(view[[1]]$toolCount, 2L)
  expect_equal(view[[1]]$version, "1.2.0")
  expect_equal(view[[1]]$scope, "dynamic")
  expect_false("config" %in% names(view[[1]]))
  expect_false(grepl("SECRET_SENTINEL", jsonlite::toJSON(view, auto_unbox = TRUE)))
  expect_equal(view[[2]]$status, "failed")
  expect_equal(nchar(view[[2]]$error), 301L)
  expect_null(view[[2]]$toolCount)
  expect_equal(view[[3]]$status, "unknown")
  expect_equal(.claude_mcp_servers_view(NULL), list())
  expect_equal(.claude_mcp_servers_view(list(mcp_servers = list())), list())
})

test_that("MCP action ids parse", {
  expect_equal(.claude_mcp_action("mcp_status"), list(kind = "status"))
  expect_equal(.claude_mcp_action("mcp_reconnect:github"), list(kind = "reconnect", name = "github"))
  expect_equal(.claude_mcp_action("mcp_toggle:off:a:b"), list(kind = "toggle", name = "a:b", enabled = FALSE))
  expect_equal(.claude_mcp_action("mcp_toggle:on:x")$enabled, TRUE)
  expect_null(.claude_mcp_action("mcp_reconnect:"))
  expect_null(.claude_mcp_action("mcp_toggle:maybe:x"))
  expect_null(.claude_mcp_action("mcp"))
  expect_null(.claude_mcp_action("model:sonnet"))
})

fake_mcp_client <- function(response, async = TRUE) {
  calls <- new.env()
  calls$log <- character()
  transport <- if (async) list(send_async_callback = function(request, on_fulfilled, on_rejected, timeout_ms) {
    calls$log <- c(calls$log, paste0("async:", request$subtype))
    on_fulfilled(response)
  }) else list()
  private <- new.env(); private$transport <- transport
  enclos <- new.env(); enclos$private <- private
  client <- list(
    .__enclos_env__ = enclos,
    get_mcp_status = function(timeout_ms) { calls$log <- c(calls$log, "blocking"); response },
    reconnect_mcp_server = function(name) calls$log <- c(calls$log, paste0("reconnect:", name)),
    toggle_mcp_server = function(name, enabled) calls$log <- c(calls$log, paste0("toggle:", name, ":", enabled))
  )
  list(client = client, calls = calls)
}

collect <- function() {
  out <- new.env(); out$events <- list()
  list(
    out = out,
    ok = function(msg, value = NULL) out$events[[length(out$events) + 1L]] <- list(status = "ok", msg = msg, value = value),
    err = function(msg) out$events[[length(out$events) + 1L]] <- list(status = "error", msg = msg),
    progress = function(msg) out$events[[length(out$events) + 1L]] <- list(status = "progress", msg = msg)
  )
}

test_that("status uses the non-blocking transport when available", {
  fake <- fake_mcp_client(list(mcpServers = list(list(name = "a", status = "connected", tools = list()))))
  sink <- collect()
  .claude_run_mcp_action(list(kind = "status"), fake$client, sink$ok, sink$err, sink$progress)
  expect_equal(fake$calls$log, "async:mcp_status")
  expect_equal(sink$out$events[[1]]$status, "ok")
  expect_true(sink$out$events[[1]]$value$connected)
  expect_equal(sink$out$events[[1]]$value$servers[[1]]$name, "a")
  expect_equal(sink$out$events[[1]]$value$servers[[1]]$toolCount, 0L)
})

test_that("status falls back to one short blocking read", {
  fake <- fake_mcp_client(list(mcpServers = list()), async = FALSE)
  sink <- collect()
  .claude_run_mcp_action(list(kind = "status"), fake$client, sink$ok, sink$err, sink$progress)
  expect_equal(fake$calls$log, "blocking")
  expect_equal(sink$out$events[[1]]$msg, "0 MCP servers")
})

test_that("no client reports not connected", {
  sink <- collect()
  .claude_run_mcp_action(list(kind = "status"), NULL, sink$ok, sink$err, sink$progress)
  expect_false(sink$out$events[[1]]$value$connected)
})

test_that("reconnect and toggle report progress, then the new status", {
  fake <- fake_mcp_client(list(mcpServers = list(list(name = "gh", status = "connected"))))
  sink <- collect()
  scheduled <- NULL
  schedule <- function(fn, delay) scheduled <<- fn
  .claude_run_mcp_action(list(kind = "reconnect", name = "gh"), fake$client, sink$ok, sink$err,
                         sink$progress, schedule = schedule)
  expect_equal(sink$out$events[[1]]$status, "progress")
  expect_match(sink$out$events[[1]]$msg, "Reconnecting gh")
  scheduled()
  expect_equal(sink$out$events[[2]]$status, "ok")
  .claude_run_mcp_action(list(kind = "toggle", name = "gh", enabled = FALSE), fake$client, sink$ok,
                         sink$err, sink$progress, schedule = schedule)
  expect_match(sink$out$events[[3]]$msg, "Disabling gh")
  expect_equal(fake$calls$log, c("reconnect:gh", "async:mcp_status", "toggle:gh:FALSE"))
})

test_that("a failing control request is reported as an error", {
  fake <- fake_mcp_client(list())
  fake$client$reconnect_mcp_server <- function(name) stop("not connected")
  sink <- collect()
  .claude_run_mcp_action(list(kind = "reconnect", name = "x"), fake$client, sink$ok, sink$err,
                         sink$progress, schedule = function(...) stop("must not schedule"))
  expect_equal(sink$out$events[[1]], list(status = "error", msg = "not connected"))
})

test_that("Claude handler advertises the MCP capability", {
  skip_if_not_installed("ClaudeAgentSDK")
  handler <- make_claude_handler()
  expect_equal(attr(handler, "ui_capabilities")$mcp$version, 1L)
})

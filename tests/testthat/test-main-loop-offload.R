# 0.5.8.9042: heavy reads leave the Job's main loop (workers, later ticks).

drain_later_until <- function(done, secs = 30) {
  deadline <- Sys.time() + secs
  while (!isTRUE(done()) && Sys.time() < deadline) later::run_now(0.05)
  isTRUE(done())
}

test_that(".aui_worker_run returns the value of a package function from a child process", {
  skip_on_cran()
  skip_if_not(.aui_worker_available())
  result <- NULL
  .aui_worker_run(".history_fallback_limit", list(), on_done = function(value) result <<- value,
                  timeout = 120)
  expect_null(result)                      # nothing happens synchronously
  expect_true(drain_later_until(function() !is.null(result), 120))
  expect_true(result$ok)
  expect_identical(result$value, 200L)
})

test_that(".aui_worker_run kills a child past its timeout and reports it once", {
  skip_on_cran()
  skip_if_not(.aui_worker_available())
  calls <- 0L
  result <- NULL
  process <- NULL
  start <- function(fn, args) {
    process <<- callr::r_bg(function() Sys.sleep(60), supervise = TRUE)
    process
  }
  .aui_worker_run("ignored", list(), on_done = function(value) {
    calls <<- calls + 1L
    result <<- value
  }, timeout = 1, start = start)
  expect_true(drain_later_until(function() !is.null(result), 30))
  expect_false(result$ok)
  expect_true(result$timeout)
  expect_false(process$is_alive())
  later::run_now(0.2)
  expect_identical(calls, 1L)
})

test_that(".aui_worker_run reports a start failure and a cancelled run stays silent", {
  result <- NULL
  .aui_worker_run("x", list(), on_done = function(value) result <<- value,
                  start = function(fn, args) stop("no workers here"))
  expect_true(drain_later_until(function() !is.null(result), 5))
  expect_false(result$ok)
  expect_match(result$error, "no workers here")

  killed <- FALSE
  fake <- list(kill = function() killed <<- TRUE, is_alive = function() TRUE,
               get_poll_connection = function() stop("none"))
  silent <- TRUE
  cancel <- .aui_worker_run("x", list(), on_done = function(value) silent <<- FALSE,
                            start = function(fn, args) fake)
  cancel()
  expect_true(killed)
  later::run_now(1.2)
  expect_true(silent)
})

test_that("delete ids: a large transcript without a sidecar is read in a worker, not here", {
  path <- tempfile(fileext = ".jsonl")
  writeLines(strrep("x", 100), path)
  local_mocked_bindings(
    .claude_history_index_capability = function() list(
      ok = TRUE, version = "0.3.1", finder = function(session_id, directory) path
    ),
    .aui_worker_available = function() TRUE,
    .get_claude_session_messages = function(...) stop("SDK parse on the main loop"),
    .aui_worker_run = function(fn, args, on_done, timeout = 300, start = NULL) {
      started <<- fn
      later::later(function() on_done(list(ok = TRUE, value = c("toolu_1", "toolu_2"))), 0)
      function() invisible(NULL)
    }
  )
  started <- NULL
  withr::local_options(shinyAssistantUI.history_sdk_background_bytes = 10)
  ids <- NULL
  .session_tool_use_ids_async("sid", tempdir(), on_done = function(value) ids <<- value,
                              cache_root = tempfile("idx-"))
  expect_null(ids)
  expect_identical(started, ".session_tool_use_ids_full")
  expect_true(drain_later_until(function() !is.null(ids), 5))
  expect_identical(ids, c("toolu_1", "toolu_2"))
})

test_that("delete ids: a small transcript stays synchronous and still answers through later", {
  local_mocked_bindings(
    .claude_history_index_capability = function() list(ok = FALSE),
    .find_claude_session_file = function(...) NULL,
    .get_claude_session_messages = function(...) list(list(
      type = "assistant",
      message = list(content = list(list(type = "tool_use", id = "toolu_9")))
    )),
    .aui_worker_run = function(...) stop("no worker for a small transcript")
  )
  ids <- NULL
  .session_tool_use_ids_async("sid", NULL, on_done = function(value) ids <<- value)
  expect_null(ids)
  expect_true(drain_later_until(function() !is.null(ids), 5))
  expect_identical(ids, "toolu_9")
})

test_that(".session_tool_use_ids_full builds the index in memory when no sidecar exists", {
  path <- tempfile(fileext = ".jsonl")
  lines <- c(
    '{"type":"user","uuid":"u1","parentUuid":null,"sessionId":"s","message":{"role":"user","content":"hi"}}',
    '{"type":"assistant","uuid":"a1","parentUuid":"u1","sessionId":"s","message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_a","name":"Bash","input":{}}]}}'
  )
  writeLines(lines, path)
  local_mocked_bindings(
    .claude_history_index_capability = function() list(
      ok = TRUE, version = "0.3.1", finder = function(session_id, directory) path
    ),
    .get_claude_session_messages = function(...) stop("SDK not needed")
  )
  root <- tempfile("idx-")
  expect_identical(.session_tool_use_ids_full("s", NULL, cache_root = root), "toolu_a")
  expect_false(dir.exists(root))   # nothing written for a session being deleted
})

test_that(".claude_delete_session with on_done deletes after the ids arrive and reports once", {
  handler <- structure(function(...) NULL, release_session = function(session_id) character(0))
  archived <- tempfile(fileext = ".rds")
  smap <- tempfile(fileext = ".rds")
  saveRDS(list(t1 = "sid-x"), smap)
  order <- character()
  local_mocked_bindings(
    .session_tool_use_ids_async = function(session_id, directory = NULL, on_done, ...) {
      order <<- c(order, "ids")
      later::later(function() on_done("toolu_1"), 0)
    },
    .delete_claude_session = function(session_id, directory = NULL) {
      order <<- c(order, "delete")
      TRUE
    }
  )
  results <- list()
  value <- .claude_delete_session("sid-x", project = tempdir(), handler = handler,
                                  archived_path = archived, session_map_path = smap,
                                  on_done = function(ok) results[[length(results) + 1L]] <<- ok)
  expect_identical(value, NA)
  expect_identical(order, "ids")
  expect_true(drain_later_until(function() length(results) > 0L, 5))
  expect_identical(results, list(TRUE))
  expect_identical(order, c("ids", "delete"))
  expect_null(.read_claude_session_map(smap)[["t1"]])
})

test_that("the server answers a delete request with its result, later for on_done callbacks", {
  done_fn <- NULL
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL,
                      on_delete_session = function(session_id, project = NULL, on_done) {
                        done_fn <<- on_done
                        invisible(NA)
                      })
  }, {
    sent <- list()
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_delete_session = list(sessionId = "sid-1", requestId = "r1", ts = 1))
    results <- Filter(function(m) identical(m$type, "chat_input:delete-session-result"), sent)
    expect_length(results, 0L)
    done_fn(TRUE)
    done_fn(FALSE)                     # a second answer is ignored
    results <- Filter(function(m) identical(m$type, "chat_input:delete-session-result"), sent)
    expect_length(results, 1L)
    expect_identical(results[[1L]]$message$requestId, "r1")
    expect_true(results[[1L]]$message$ok)
  })
})

test_that("a delete callback without on_done answers at once; FALSE means it failed", {
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL,
                      on_delete_session = function(session_id) FALSE)
  }, {
    sent <- list()
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_delete_session = list(sessionId = "sid-1", requestId = "r2", ts = 1))
    results <- Filter(function(m) identical(m$type, "chat_input:delete-session-result"), sent)
    expect_length(results, 1L)
    expect_false(results[[1L]]$message$ok)
  })
})

test_that("loader: a failed index read of a large transcript parses in a worker and serves the page", {
  path <- tempfile(fileext = ".jsonl")
  writeLines(strrep("x", 100), path)
  page <- NULL
  statuses <- character()
  local_mocked_bindings(
    .claude_history_index_capability = function() list(
      ok = TRUE, version = "0.3.1", finder = function(session_id, directory) path
    ),
    .request_claude_history_index = function(...) stop("index unavailable"),
    .find_claude_session_file = function(...) path,
    .aui_worker_available = function() TRUE,
    .get_claude_session_messages = function(...) stop("SDK parse on the main loop"),
    .aui_worker_run = function(fn, args, on_done, timeout = 300, start = NULL) {
      expect_identical(fn, ".history_sdk_tail_messages")
      later::later(function() on_done(list(ok = TRUE, value = list(
        list(id = "m1", role = "user", content = list(list(type = "text", text = "hi")))
      ))), 0.2)
      function() invisible(NULL)
    }
  )
  withr::local_options(shinyAssistantUI.history_sdk_background_bytes = 10)
  loader <- make_claude_session_loader(session_map_path = tempfile(fileext = ".rds"))
  loader("sid-big", "t1", function(messages, cursor = NULL, has_more = FALSE) {
    page <<- messages
  }, on_status = function(status, text = NULL) statuses <<- c(statuses, status))
  expect_null(page)
  expect_identical(statuses, "history-reading")
  expect_true(drain_later_until(function() !is.null(page), 5))
  expect_length(page, 1L)
  expect_identical(utils::tail(statuses, 1L), "idle")
})

test_that("loader: a worker parse that fails reports history-read-failed", {
  path <- tempfile(fileext = ".jsonl")
  writeLines(strrep("x", 100), path)
  statuses <- character()
  local_mocked_bindings(
    .claude_history_index_capability = function() list(ok = FALSE),
    .find_claude_session_file = function(...) path,
    .aui_worker_available = function() TRUE,
    .aui_worker_run = function(fn, args, on_done, timeout = 300, start = NULL) {
      later::later(function() on_done(list(ok = FALSE, error = "timed out", timeout = TRUE)), 0)
      function() invisible(NULL)
    }
  )
  withr::local_options(shinyAssistantUI.history_sdk_background_bytes = 10)
  loader <- make_claude_session_loader(session_map_path = tempfile(fileext = ".rds"))
  sent <- FALSE
  loader("sid-fail", "t1", function(...) sent <<- TRUE,
         on_status = function(status, text = NULL) statuses <<- c(statuses, status))
  expect_true(drain_later_until(function() "history-read-failed" %in% statuses, 5))
  expect_false(sent)
})

test_that(".history_sdk_request: pending, then ready once; failures are not restarted at once", {
  key <- paste0("test-", .history_hash_text(format(Sys.time(), digits = 17)))
  on.exit(if (exists(key, envir = .history_sdk_jobs)) rm(list = key, envir = .history_sdk_jobs))
  starts <- 0L
  outcome <- list(ok = TRUE, value = list("m"))
  local_mocked_bindings(.aui_worker_run = function(fn, args, on_done, timeout = 300, start = NULL) {
    starts <<- starts + 1L
    later::later(function() on_done(outcome), 0)
    function() invisible(NULL)
  })
  woke <- 0L
  expect_identical(.history_sdk_request(key, "s", on_ready = function() woke <<- woke + 1L)$state,
                   "pending")
  expect_identical(.history_sdk_request(key, "s")$state, "pending")
  later::run_now(0.1)
  expect_identical(woke, 1L)
  ready <- .history_sdk_request(key, "s")
  expect_identical(ready$state, "ready")
  expect_identical(ready$messages, list("m"))
  outcome <- list(ok = FALSE, error = "boom")
  expect_identical(.history_sdk_request(key, "s")$state, "pending")
  later::run_now(0.1)
  expect_identical(.history_sdk_request(key, "s")$state, "failed")
  expect_identical(starts, 2L)
})

test_that("a rewritten prefix with a small size change rebuilds in the worker, not here", {
  path <- tempfile(fileext = ".jsonl")
  lines <- unlist(lapply(1:40, function(n) c(
    sprintf('{"type":"user","uuid":"u%d","parentUuid":%s,"sessionId":"s","message":{"role":"user","content":"question %d %s"}}',
            n, if (n == 1) "null" else sprintf('"a%d"', n - 1L), n, strrep("q", 200)),
    sprintf('{"type":"assistant","uuid":"a%d","parentUuid":"u%d","sessionId":"s","message":{"role":"assistant","content":[{"type":"text","text":"answer %d"}]}}',
            n, n, n)
  )))
  writeLines(lines, path)
  root <- tempfile("idx-")
  .load_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  # Rewrite the first record in place (same length), then append one line.
  text <- readLines(path)
  text[[1L]] <- sub("question 1", "QUESTION 1", text[[1L]], fixed = TRUE)
  writeLines(c(text, text[[length(text)]]), path)
  started <- NULL
  local_mocked_bindings(
    .start_history_index_worker = function(path, cache_root, sdk_version) {
      started <<- path
      list(is_alive = function() TRUE)
    },
    .history_background_available = function() TRUE,
    .build_claude_history_index = function(...) stop("full rebuild on the main loop")
  )
  withr::local_options(shinyAssistantUI.history_index_background_bytes = 1000)
  on.exit(rm(list = ls(.history_index_jobs, all.names = TRUE), envir = .history_index_jobs), add = TRUE)
  plan <- .history_index_plan(path, root)
  expect_false(plan$valid)
  expect_false(plan$extendable)
  expect_identical(plan$pending_bytes, plan$source$complete_end)
  result <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  expect_identical(result$state, "pending")
  expect_identical(started, normalizePath(path, winslash = "/"))
})

test_that("a plain append stays an in-place extension", {
  path <- tempfile(fileext = ".jsonl")
  line <- function(n) sprintf('{"type":"user","uuid":"u%d","parentUuid":null,"sessionId":"s","message":{"role":"user","content":"q%d"}}', n, n)
  writeLines(vapply(1:20, line, character(1)), path)
  root <- tempfile("idx-")
  .load_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  cat(line(21), "\n", file = path, append = TRUE, sep = "")
  plan <- .history_index_plan(path, root)
  expect_true(plan$extendable)
  expect_lt(plan$pending_bytes, 200)
  result <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  expect_identical(result$state, "ready")
  expect_length(result$index$entries, 21L)
})

test_that("@ results marked indexing are sent again for the same request when ready", {
  ready <- NULL
  built <- FALSE
  provider <- function(query = "", kinds = c("file", "folder"), limit = 50L) {
    if (built) return(list(list(kind = "file", path = "R/app.R", label = "app.R")))
    structure(list(), indexing = TRUE, when_ready = function(callback) {
      ready <<- callback
      TRUE
    })
  }
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL, workspace_search_provider = provider)
  }, {
    sent <- list()
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_workspace_search = list(requestId = "w1", query = "app", ts = 1))
    results <- Filter(function(m) identical(m$type, "chat_input:workspace-results"), sent)
    expect_length(results, 1L)
    expect_true(results[[1L]]$message$indexing)
    expect_length(results[[1L]]$message$items, 0L)
    built <<- TRUE
    ready()
    results <- Filter(function(m) identical(m$type, "chat_input:workspace-results"), sent)
    expect_length(results, 2L)
    expect_identical(results[[2L]]$message$requestId, "w1")
    expect_null(results[[2L]]$message$indexing)
    expect_identical(results[[2L]]$message$items[[1L]]$path, "R/app.R")
  })
})

test_that("reconciler fallback: a large transcript is index-pending until the worker answers", {
  path <- tempfile(fileext = ".jsonl")
  writeLines(strrep("x", 100), path)
  outcome <- list(ok = TRUE, value = list(list(id = "m1")))
  local_mocked_bindings(
    .find_claude_session_file = function(...) path,
    .aui_worker_available = function() TRUE,
    .get_claude_session_messages = function(...) stop("SDK parse on the main loop"),
    .aui_worker_run = function(fn, args, on_done, timeout = 300, start = NULL) {
      later::later(function() on_done(outcome), 0)
      function() invisible(NULL)
    }
  )
  withr::local_options(shinyAssistantUI.history_sdk_background_bytes = 10)
  thread <- paste0("t-", .history_hash_text(format(Sys.time(), digits = 17)))
  first <- tryCatch(.claude_snapshot_fallback(thread, "sid", NULL), error = function(e) e)
  expect_s3_class(first, "claude_history_index_pending")
  later::run_now(0.1)
  expect_identical(.claude_snapshot_fallback(thread, "sid", NULL), list(list(id = "m1")))
  outcome <- list(ok = FALSE, error = "boom")
  expect_s3_class(tryCatch(.claude_snapshot_fallback(thread, "sid", NULL), error = function(e) e),
                  "claude_history_index_pending")
  later::run_now(0.1)
  expect_error(.claude_snapshot_fallback(thread, "sid", NULL), "boom")
})

test_that("0.5.8.9044: an append over 4 MiB is extended in the worker, a smaller one here", {
  withr::local_options(shinyAssistantUI.history_index_background_bytes = NULL)
  expect_identical(.history_index_background_bytes(), 4 * 1024^2)
  path <- tempfile(fileext = ".jsonl")
  line <- function(n, pad = "") sprintf(
    '{"type":"user","uuid":"u%d","parentUuid":null,"sessionId":"s","message":{"role":"user","content":"q%d%s"}}',
    n, n, pad)
  writeLines(vapply(1:20, line, character(1)), path)
  root <- tempfile("idx-")
  .load_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  started <- 0L
  local_mocked_bindings(
    .start_history_index_worker = function(path, cache_root, sdk_version) {
      started <<- started + 1L
      list(is_alive = function() TRUE)
    },
    .history_background_available = function() TRUE
  )
  on.exit(rm(list = ls(.history_index_jobs, all.names = TRUE), envir = .history_index_jobs), add = TRUE)
  # 3 MiB append: below the threshold, extended synchronously.
  pad <- strrep("p", 1024 * 1024)
  cat(vapply(21:23, line, character(1), pad = pad), file = path, append = TRUE, sep = "\n")
  cat("\n", file = path, append = TRUE)
  small <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  expect_identical(small$state, "ready")
  expect_identical(started, 0L)
  # 8 MiB append (the 9042 delete-path limit is 4 MiB): handed to the worker.
  cat(vapply(24:31, line, character(1), pad = pad), file = path, append = TRUE, sep = "\n")
  cat("\n", file = path, append = TRUE)
  plan <- .history_index_plan(path, root)
  expect_true(plan$extendable)
  expect_gt(plan$pending_bytes, 4 * 1024^2)
  expect_lt(plan$pending_bytes, 16 * 1024^2)
  large <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  expect_identical(large$state, "pending")
  expect_identical(started, 1L)
})

test_that("0.5.8.9044: a stale in-memory index uses the sidecar the worker wrote", {
  withr::local_options(shinyAssistantUI.history_index_background_bytes = NULL)
  path <- tempfile(fileext = ".jsonl")
  line <- function(n, pad = "") sprintf(
    '{"type":"user","uuid":"u%d","parentUuid":null,"sessionId":"s","message":{"role":"user","content":"q%d%s"}}',
    n, n, pad)
  writeLines(vapply(1:20, line, character(1)), path)
  root <- tempfile("idx-")
  memory <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  pad <- strrep("p", 1024 * 1024)
  cat(vapply(21:28, line, character(1), pad = pad), file = path, append = TRUE, sep = "\n")
  cat("\n", file = path, append = TRUE)
  # What the worker does: extend the index and write the sidecar.
  .load_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  started <- 0L
  local_mocked_bindings(
    .start_history_index_worker = function(path, cache_root, sdk_version) {
      started <<- started + 1L
      list(is_alive = function() TRUE)
    },
    .history_background_available = function() TRUE,
    .history_parse_index_range = function(...) stop("parsed the append on the main loop")
  )
  on.exit(rm(list = ls(.history_index_jobs, all.names = TRUE), envir = .history_index_jobs), add = TRUE)
  result <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1",
                                          cached = memory)
  expect_identical(result$state, "ready")
  expect_identical(started, 0L)
  expect_length(result$index$entries, 28L)
})

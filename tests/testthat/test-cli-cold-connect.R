# 0.5.9.9015: composer prewarm of history conversations and history reads that
# defer to an initializing CLI connection.

cold_line <- function(type, uuid, parent = NULL, content = NULL) {
  as.character(jsonlite::toJSON(list(
    type = type, uuid = uuid, parentUuid = parent,
    sessionId = "22222222-2222-4222-8222-222222222222",
    message = list(role = type, content = content)
  ), auto_unbox = TRUE, null = "null"))
}

cold_write_transcript <- function(path, turns, payload = "x") {
  lines <- character()
  parent <- NULL
  for (n in seq_len(turns)) {
    lines <- c(lines,
      cold_line("user", paste0("u", n), parent, paste("question", n, payload)),
      cold_line("assistant", paste0("a", n), paste0("u", n),
                list(list(type = "text", text = paste("answer", n, payload)))))
    parent <- paste0("a", n)
  }
  writeLines(lines, path, useBytes = TRUE)
  invisible(path)
}

cold_reset <- function() {
  rm(list = ls(.aui_cold_connects, all.names = TRUE), envir = .aui_cold_connects)
}

run_later_for <- function(seconds = 0.3) {
  deadline <- Sys.time() + seconds
  repeat {
    later::run_now(0)
    if (Sys.time() >= deadline) break
    Sys.sleep(0.01)
  }
  later::run_now(0)
}

test_that("cold connect guard is active only within its window", {
  cold_reset()
  on.exit(cold_reset(), add = TRUE)
  expect_false(.aui_cold_connect_active(now = 100))
  token <- .aui_cold_connect_begin(now = 100)
  expect_true(.aui_cold_connect_active(now = 101, window = 8))
  expect_false(.aui_cold_connect_active(now = 109, window = 8))
  expect_false(.aui_cold_connect_active(now = 101, window = 0))
  .aui_cold_connect_end(token)
  expect_false(.aui_cold_connect_active(now = 101, window = 8))
  # Ending twice or an unknown token is harmless.
  .aui_cold_connect_end(token)
  .aui_cold_connect_end(NULL)
})

test_that("sidecar fast read equals readRDS, and compressed files still load", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("cold-sidecar-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  cold_write_transcript(path, 40)
  index <- .build_claude_history_index(path, sdk_version = "0.3.1")
  sidecar <- file.path(root, "history-a.rds")
  .write_history_sidecar(index, sidecar)
  expect_identical(.read_history_sidecar(sidecar), readRDS(sidecar))
  compressed <- file.path(root, "history-b.rds")
  saveRDS(index, compressed, compress = "gzip")
  expect_identical(.read_history_sidecar(compressed), readRDS(compressed))
  broken <- file.path(root, "history-c.rds")
  writeBin(as.raw(c(0x58, 0x0a, 0x00)), broken)
  expect_null(.read_history_sidecar(broken))
})

test_that("loader index requests defer large reads while a CLI connects", {
  cold_reset()
  on.exit(cold_reset(), add = TRUE)
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("cold-defer-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  cold_write_transcript(path, 60, payload = strrep("y", 200))
  withr::local_options(shinyAssistantUI.history_defer_bytes = 1024)
  baseline <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1",
                                            background = FALSE)
  expect_identical(baseline$state, "ready")

  token <- .aui_cold_connect_begin()
  deferred <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1",
                                            background = FALSE, defer_during_connect = TRUE)
  expect_identical(deferred$state, "pending")
  expect_true(isTRUE(deferred$deferred))
  expect_null(deferred$retry_at)
  # Callers that do not opt in (turn-end reconcile) are never deferred.
  direct <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1",
                                          background = FALSE)
  expect_identical(direct$state, "ready")
  # An index already in memory is served at once.
  memory <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1",
                                          background = FALSE, cached = baseline$index,
                                          defer_during_connect = TRUE)
  expect_identical(memory$state, "ready")

  .aui_cold_connect_end(token)
  after <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1",
                                         background = FALSE, defer_during_connect = TRUE)
  expect_identical(after$state, "ready")
  strip <- function(index) { index$sidecar_path <- NULL; index }
  expect_identical(strip(after$index), strip(baseline$index))
})

test_that("small histories are not deferred", {
  cold_reset()
  on.exit(cold_reset(), add = TRUE)
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("cold-small-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  cold_write_transcript(path, 2)
  token <- .aui_cold_connect_begin()
  result <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1",
                                          background = FALSE, defer_during_connect = TRUE)
  expect_identical(result$state, "ready")
  .aui_cold_connect_end(token)
})

test_that("composer prewarm warms a thread once and skips running threads", {
  calls <- character()
  running <- "busy-thread"
  handler <- function(...) NULL
  attr(handler, "warmup") <- function(thread_id, project = NULL) {
    calls <<- c(calls, thread_id)
    invisible(NULL)
  }
  attr(handler, "thread_running") <- function(thread_id) thread_id %in% running

  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = handler, prewarm = TRUE)
  }, {
    session$flushReact()
    session$setInputs(chat_input_prewarm = list(threadId = "history-1", ts = 1))
    session$flushReact()
    run_later_for(0.5)
    expect_identical(calls, "history-1")
    session$setInputs(chat_input_prewarm = list(threadId = "history-1", ts = 2))
    session$flushReact()
    run_later_for(0.5)
    expect_identical(calls, "history-1")
    session$setInputs(chat_input_prewarm = list(threadId = "busy-thread", ts = 3))
    session$flushReact()
    run_later_for(0.5)
    expect_identical(calls, "history-1")
    session$setInputs(chat_input_prewarm = list(threadId = "history-2", ts = 4))
    session$flushReact()
    run_later_for(0.5)
    expect_identical(calls, c("history-1", "history-2"))
  })

  calls <- character()
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = handler, prewarm = FALSE)
  }, {
    session$flushReact()
    session$setInputs(chat_input_prewarm = list(threadId = "history-1", ts = 1))
    session$flushReact()
    run_later_for(0.5)
    expect_length(calls, 0L)
  })
})

test_that("send timing reports prewarmed", {
  timing <- .new_send_timing(now = function() 1)
  row <- timing$take("t", reused_client = TRUE, resumed = FALSE, prewarmed = TRUE)
  expect_identical(row$prewarmed, "true")
  timing <- .new_send_timing(now = function() 1)
  expect_identical(timing$take("t", reused_client = FALSE, resumed = TRUE)$prewarmed, "false")
})

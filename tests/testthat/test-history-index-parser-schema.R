# 0.5.8.9027: history sidecars are bound to the parser schema, not to the SDK
# version; failed background builds retry with backoff instead of a synchronous
# full build; deleting a session reads tool_use ids from the sidecar.

p27_line <- function(type, uuid, parent = NULL, content = NULL) {
  as.character(jsonlite::toJSON(list(
    type = type, uuid = uuid, parentUuid = parent,
    sessionId = "11111111-1111-4111-8111-111111111111",
    message = list(role = type, content = content)
  ), auto_unbox = TRUE, null = "null"))
}

p27_turn <- function(n, parent = NULL) {
  c(
    p27_line("user", paste0("u", n), parent, paste("question", n)),
    p27_line("assistant", paste0("a", n), paste0("u", n), list(list(
      type = "tool_use", id = paste0("tool-", n), name = "Read", input = list(file_path = "x")
    ))),
    p27_line("user", paste0("r", n), paste0("a", n), list(list(
      type = "tool_result", tool_use_id = paste0("tool-", n), content = "ok"
    ))),
    p27_line("assistant", paste0("b", n), paste0("r", n), list(list(type = "text", text = "done")))
  )
}

p27_write <- function(path, lines, append = FALSE) {
  con <- file(path, open = if (append) "ab" else "wb")
  on.exit(close(con), add = TRUE)
  writeBin(charToRaw(enc2utf8(paste0(paste(lines, collapse = "\n"), "\n"))), con)
}

p27_count_parses <- function(env = parent.frame()) {
  counter <- new.env()
  counter$n <- 0L
  original <- .history_parse_index_line
  local_mocked_bindings(
    .history_parse_index_line = function(line, start, end) {
      counter$n <- counter$n + 1L
      original(line, start, end)
    },
    .env = env
  )
  counter
}

test_that("an SDK upgrade keeps the sidecar valid (no reparse)", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("p27-")
  p27_write(path, c(p27_turn(1), p27_turn(2, "b1")))
  first <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  expect_identical(first$parser, .history_index_parser_schema)
  counter <- p27_count_parses()
  upgraded <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  expect_identical(counter$n, 0L)
  expect_identical(upgraded$revision, first$revision)
  expect_identical(upgraded$entries, first$entries)
  # The revision does not depend on the SDK version either.
  source <- .claude_history_source(path)
  expect_identical(.claude_history_revision(source, "0.2.5"),
                   .claude_history_revision(source, "9.9.9"))
})

test_that("a pre-9027 sidecar (SDK-bound revision) is accepted without a rebuild", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("p27-legacy-")
  p27_write(path, p27_turn(1))
  index <- .build_claude_history_index(path, sdk_version = "0.2.5")
  legacy <- index
  legacy$parser <- NULL
  legacy$revision <- .claude_history_legacy_revision(legacy$source, "0.2.5")
  .write_history_sidecar(legacy, .claude_history_sidecar_path(path, root))
  counter <- p27_count_parses()
  loaded <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  expect_identical(counter$n, 0L)
  expect_identical(loaded$revision, index$revision)
  expect_identical(loaded$parser, .history_index_parser_schema)
  # A legacy sidecar whose revision does not check out is rebuilt.
  legacy$revision <- "tampered"
  .write_history_sidecar(legacy, .claude_history_sidecar_path(path, root))
  .load_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  expect_gt(counter$n, 0L)
})

test_that("a different parser schema invalidates the sidecar", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("p27-schema-")
  p27_write(path, p27_turn(1))
  index <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  other <- index
  other$sidecar_path <- NULL
  other$parser <- .history_index_parser_schema + 1L
  source <- .claude_history_source(path)
  expect_false(.history_index_valid(other, source))
  expect_null(.extend_claude_history_index(other, source))
  expect_true(.history_index_valid(index, source))
})

fake_process <- function(alive = FALSE, fail = TRUE) {
  list(
    is_alive = function() alive,
    get_result = function() if (fail) stop("worker crashed") else list()
  )
}

test_that("a failed worker is retried with backoff, never a synchronous full build", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("p27-retry-")
  p27_write(path, c(p27_turn(1), p27_turn(2, "b1")))
  withr::local_options(
    shinyAssistantUI.history_index_background_bytes = 1,
    shinyAssistantUI.history_index_retry_secs = c(60)
  )
  starts <- 0L
  local_mocked_bindings(
    .history_background_available = function() TRUE,
    .start_history_index_worker = function(path, cache_root, sdk_version) {
      starts <<- starts + 1L
      fake_process()
    }
  )
  counter <- p27_count_parses()
  first <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  expect_identical(first$state, "pending")
  expect_identical(starts, 1L)
  failed <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  expect_identical(failed$state, "pending")        # worker died: back off, do not build here
  expect_true(is.numeric(failed$retry_at))
  expect_identical(failed$failures, 1L)
  again <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  expect_identical(again$state, "pending")
  expect_identical(starts, 1L)                     # still inside the backoff window
  expect_identical(counter$n, 0L)

  # After the delay the next request starts a new worker.
  sidecar <- .claude_history_sidecar_path(path, root)
  record <- get(sidecar, envir = .history_index_failures)
  record$next_at <- 0
  assign(sidecar, record, envir = .history_index_failures)
  retried <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  expect_identical(retried$state, "pending")
  expect_identical(starts, 2L)
  expect_identical(counter$n, 0L)
  rm(list = sidecar, envir = .history_index_jobs)
  rm(list = sidecar, envir = .history_index_failures)
})

test_that("a worker that cannot start backs off; small appends stay synchronous", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("p27-nostart-")
  p27_write(path, p27_turn(1))
  withr::local_options(shinyAssistantUI.history_index_retry_secs = c(60))
  local_mocked_bindings(
    .history_background_available = function() TRUE,
    .start_history_index_worker = function(path, cache_root, sdk_version) stop("no fork")
  )
  # Small work (below the threshold) is built in place.
  ready <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  expect_identical(ready$state, "ready")
  # Large pending work with no worker: pending, no parse.
  p27_write(path, p27_turn(2, "b1"), append = TRUE)
  withr::local_options(shinyAssistantUI.history_index_background_bytes = 1)
  counter <- p27_count_parses()
  result <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  expect_identical(result$state, "pending")
  expect_identical(result$failures, 1L)
  expect_identical(counter$n, 0L)
  rm(list = .claude_history_sidecar_path(path, root), envir = .history_index_failures)
})

test_that("deleting a session reads tool_use ids from the sidecar", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("p27-delete-")
  p27_write(path, c(p27_turn(1), p27_turn(2, "b1")))
  withr::local_options(shinyAssistantUI.history_index_dir = root)
  sdk_calls <- 0L
  local_mocked_bindings(
    .claude_history_index_capability = function() list(
      ok = TRUE, version = "0.3.1", finder = function(session_id, directory) path
    ),
    .get_claude_session_messages = function(...) {
      sdk_calls <<- sdk_calls + 1L
      list(list(type = "assistant", message = list(content = list(
        list(type = "tool_use", id = "tool-sdk")
      ))))
    }
  )
  # No sidecar yet: the SDK parse still answers.
  expect_identical(.session_tool_use_ids("s", "/proj"), "tool-sdk")
  expect_identical(sdk_calls, 1L)
  .load_claude_history_index(path, cache_root = root, sdk_version = "0.3.1")
  expect_identical(.session_tool_use_ids("s", "/proj"), c("tool-1", "tool-2"))
  # Appended lines extend the sidecar copy in memory.
  p27_write(path, p27_turn(3, "b2"), append = TRUE)
  expect_identical(.session_tool_use_ids("s", "/proj"), c("tool-1", "tool-2", "tool-3"))
  expect_identical(sdk_calls, 1L)
})

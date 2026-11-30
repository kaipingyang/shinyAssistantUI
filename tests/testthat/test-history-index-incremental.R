# Plan 173 / OPT-002: incremental Claude history index, index-backed reconciler
# snapshots, and background first builds.

plan173_line <- function(type, uuid, parent = NULL, content = NULL, ...) {
  entry <- list(
    type = type, uuid = uuid, parentUuid = parent,
    sessionId = "11111111-1111-4111-8111-111111111111",
    message = list(role = type, content = content)
  )
  entry <- modifyList(entry, list(...))
  as.character(jsonlite::toJSON(entry, auto_unbox = TRUE, null = "null"))
}

plan173_turn <- function(n, parent = NULL, payload = "tool result") {
  c(
    plan173_line("user", paste0("u", n), parent, paste("question", n, "é中文")),
    plan173_line("assistant", paste0("a", n), paste0("u", n), list(list(
      type = "tool_use", id = paste0("tool-", n), name = "Read",
      input = list(file_path = "R/x.R")
    ))),
    plan173_line("user", paste0("r", n), paste0("a", n), list(list(
      type = "tool_result", tool_use_id = paste0("tool-", n), content = payload,
      is_error = FALSE
    ))),
    plan173_line("assistant", paste0("b", n), paste0("r", n), list(list(
      type = "text", text = paste("answer", n, "✓")
    )))
  )
}

plan173_write <- function(path, lines, append = FALSE, eol = "\n", trailing = TRUE) {
  text <- paste(lines, collapse = eol)
  if (trailing && length(lines)) text <- paste0(text, eol)
  con <- file(path, open = if (append) "ab" else "wb")
  on.exit(close(con), add = TRUE)
  writeBin(charToRaw(enc2utf8(text)), con)
}

plan173_count_parses <- function(env = parent.frame()) {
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

plan173_uuids <- function(index) vapply(index$entries, `[[`, character(1), "uuid")

plan173_strip <- function(index) {
  lapply(index$entries, function(entry) entry[setdiff(names(entry), character())])
}


test_that("appending a turn parses only the new complete lines", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("inc-index-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  plan173_write(path, c(plan173_turn(1), plan173_turn(2, "b1")))
  first <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  expect_identical(first$schema, 3L)
  expect_length(first$entries, 8L)

  plan173_write(path, plan173_turn(3, "b2"), append = TRUE)
  counter <- plan173_count_parses()
  second <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")

  expect_identical(counter$n, 4L)
  full <- .build_claude_history_index(path, sdk_version = "0.2.5")
  expect_identical(plan173_uuids(second), plan173_uuids(full))
  expect_identical(second$entries, full$entries)
  expect_identical(second$revision, full$revision)
  expect_identical(second$source, full$source)
  expect_identical(readRDS(second$sidecar_path)$revision, full$revision)
})


test_that("a changed prefix triggers a full rebuild", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("rewrite-index-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  plan173_write(path, c(plan173_turn(1), plan173_turn(2, "b1")))
  .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")

  # Compact-style rewrite: different early content, file grows.
  plan173_write(path, c(
    plan173_turn(1, payload = "rewritten payload that is longer than before"),
    plan173_turn(2, "b1"), plan173_turn(3, "b2")
  ))
  counter <- plan173_count_parses()
  rebuilt <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  expect_identical(counter$n, 12L)
  expect_identical(rebuilt$entries, .build_claude_history_index(path, "0.2.5")$entries)
})


test_that("a rewrite that only changes the middle of a long prefix is rebuilt", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("middle-index-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  big <- strrep("y", 40000L)
  lines <- unlist(lapply(1:12, function(n) plan173_turn(n, if (n > 1) paste0("b", n - 1), big)))
  plan173_write(path, lines)
  .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  text <- rawToChar(readBin(path, "raw", file.info(path)$size))
  middle <- nchar(text, type = "bytes") %/% 2
  # Insert bytes mid-file (a rewrite that changes length but keeps the head).
  text <- paste0(substr(text, 1L, middle), "zz", substr(text, middle + 1L, nchar(text)))
  writeBin(charToRaw(text), path)
  plan173_write(path, plan173_turn(13, "b12"), append = TRUE)

  counter <- plan173_count_parses()
  .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  expect_identical(counter$n, 52L)
})


test_that("a shrinking transcript is rebuilt rather than appended", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("shrink-index-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  plan173_write(path, c(plan173_turn(1), plan173_turn(2, "b1")))
  .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  plan173_write(path, plan173_turn(1))
  rebuilt <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  expect_identical(plan173_uuids(rebuilt), c("u1", "a1", "r1", "b1"))
})


test_that("a partial trailing line is consumed only once it is complete", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("partial-index-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  turn2 <- plan173_turn(2, "b1")
  plan173_write(path, plan173_turn(1))
  # Split a multibyte UTF-8 character across the two writes.
  raw_line <- charToRaw(enc2utf8(turn2[[1L]]))
  cut <- which(raw_line >= as.raw(0xC0))[[1L]]
  con <- file(path, open = "ab"); writeBin(raw_line[seq_len(cut)], con); close(con)

  partial <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  expect_identical(plan173_uuids(partial), c("u1", "a1", "r1", "b1"))
  expect_lt(partial$source$complete_end, file.info(path)$size)

  con <- file(path, open = "ab")
  writeBin(c(raw_line[-seq_len(cut)], as.raw(10L)), con)
  close(con)
  plan173_write(path, turn2[-1L], append = TRUE)
  counter <- plan173_count_parses()
  completed <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  expect_identical(counter$n, 4L)
  full <- .build_claude_history_index(path, "0.2.5")
  expect_identical(completed$entries, full$entries)
  page <- .claude_index_page(completed, limit = 50L, traversal_id = "t")
  texts <- unlist(lapply(page$messages, function(message) {
    vapply(message$content, function(part) part$text %||% "", character(1))
  }))
  expect_true(any(grepl("question 2 é中文", texts, fixed = TRUE)))
})


test_that("CRLF transcripts append incrementally with exact offsets", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("crlf-index-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  plan173_write(path, plan173_turn(1), eol = "\r\n")
  .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  plan173_write(path, plan173_turn(2, "b1"), append = TRUE, eol = "\r\n")
  counter <- plan173_count_parses()
  incremental <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  expect_identical(counter$n, 4L)
  expect_identical(incremental$entries, .build_claude_history_index(path, "0.2.5")$entries)
  page <- .claude_index_page(incremental, limit = 50L, traversal_id = "t")
  expect_identical(length(page$messages) > 0L, TRUE)
})


test_that("an old-format sidecar is treated as stale and rebuilt once", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("legacy-index-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  plan173_write(path, plan173_turn(1))
  first <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  legacy <- readRDS(first$sidecar_path)
  legacy$schema <- 2L
  legacy$source$prefix_probe <- NULL
  saveRDS(legacy, first$sidecar_path)
  plan173_write(path, plan173_turn(2, "b1"), append = TRUE)

  counter <- plan173_count_parses()
  rebuilt <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  expect_identical(counter$n, 8L)
  expect_identical(readRDS(rebuilt$sidecar_path)$schema, 3L)

  counter$n <- 0L
  .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  expect_identical(counter$n, 0L)
})


test_that("index chain selection is linear and matches the legacy rules", {
  path <- tempfile(fileext = ".jsonl")
  on.exit(unlink(path, force = TRUE), add = TRUE)
  lines <- c(
    plan173_turn(1),
    plan173_line("progress", "p1", "b1"),
    plan173_line("user", "side", "b1", "side question", isSidechain = TRUE),
    plan173_turn(2, "b1")
  )
  plan173_write(path, lines)
  index <- .build_claude_history_index(path, "0.2.5")
  chain <- .claude_index_chain(index$entries)
  expect_identical(
    vapply(chain, `[[`, character(1), "uuid"),
    c("u1", "a1", "r1", "b1", "u2", "a2", "r2", "b2")
  )
  # A parent cycle terminates.
  cyclic <- index$entries[1:2]
  cyclic[[1L]]$parent <- "a1"
  expect_true(length(.claude_index_chain(cyclic)) <= 2L)
})


test_that("tail snapshot honours the byte budget and keeps at least one unit", {
  path <- tempfile(fileext = ".jsonl")
  on.exit(unlink(path, force = TRUE), add = TRUE)
  plan173_write(path, c(plan173_turn(1), plan173_turn(2, "b1"), plan173_turn(3, "b2")))
  index <- .build_claude_history_index(path, "0.2.5")
  all <- .claude_index_tail_messages(index, max_bytes = Inf)
  one <- .claude_index_tail_messages(index, max_bytes = 1)
  ids <- function(messages) vapply(messages, `[[`, character(1), "id")
  expect_identical(ids(all)[[1L]], "h-u1")
  expect_true(all(c("h-u3", "h-b3") %in% ids(one)))
  expect_false(any(c("h-u1", "h-u2") %in% ids(one)))
})


test_that("snapshot reader reuses the last snapshot while the transcript is unchanged", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("reader-index-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  plan173_write(path, plan173_turn(1))
  conversions <- 0L
  original <- .claude_msgs_to_thread
  local_mocked_bindings(.claude_msgs_to_thread = function(...) {
    conversions <<- conversions + 1L
    original(...)
  })
  reader <- .new_claude_history_snapshot_reader(
    capability = function() list(ok = TRUE, version = "0.2.5",
                                 finder = function(session_id, directory) path),
    cache_root = root,
    decisions = function() list(),
    metadata = function() list(),
    stamp_paths = function() character(),
    fallback = function(...) stop("SDK full parse must not run")
  )
  first <- reader("thread", "session", NULL)
  counter <- plan173_count_parses()
  second <- reader("thread", "session", NULL)
  expect_identical(counter$n, 0L)
  expect_identical(conversions, 1L)
  expect_identical(.claude_transcript_fingerprint(first), .claude_transcript_fingerprint(second))

  plan173_write(path, plan173_turn(2, "b1"), append = TRUE)
  third <- reader("thread", "session", NULL)
  expect_identical(counter$n, 4L)
  expect_true("h-b2" %in% vapply(third, `[[`, character(1), "id"))
})


test_that("snapshot reader falls back to the SDK parse when the index is unavailable", {
  calls <- 0L
  reader <- .new_claude_history_snapshot_reader(
    capability = function() list(ok = FALSE, reason = "unsupported-sdk-version"),
    cache_root = tempfile(),
    decisions = function() list(),
    metadata = function() list(),
    stamp_paths = function() character(),
    fallback = function(thread_id, session_id, project) {
      calls <<- calls + 1L
      list(list(id = "h-x", role = "user", content = list()))
    }
  )
  expect_length(reader("thread", "session", NULL), 1L)
  expect_identical(calls, 1L)
})


test_that("snapshot reader surfaces a pending background index as a retryable error", {
  path <- tempfile(fileext = ".jsonl")
  on.exit(unlink(path, force = TRUE), add = TRUE)
  plan173_write(path, plan173_turn(1))
  local_mocked_bindings(.request_claude_history_index = function(...) {
    list(state = "pending")
  })
  reader <- .new_claude_history_snapshot_reader(
    capability = function() list(ok = TRUE, version = "0.2.5",
                                 finder = function(session_id, directory) path),
    cache_root = tempfile(),
    decisions = function() list(),
    metadata = function() list(),
    stamp_paths = function() character(),
    fallback = function(...) stop("fallback must not run while indexing")
  )
  error <- tryCatch(reader("thread", "session", NULL), error = identity)
  expect_s3_class(error, "claude_history_index_pending")
})


plan173_clock <- function() {
  env <- new.env()
  env$time <- 0
  env$queue <- list()
  env$schedule <- function(callback, delay) {
    env$queue[[length(env$queue) + 1L]] <- list(at = env$time + delay, fn = callback)
    function() invisible(NULL)
  }
  env$run <- function(max_steps = 10000L) {
    steps <- 0L
    while (length(env$queue) && steps < max_steps) {
      times <- vapply(env$queue, `[[`, numeric(1), "at")
      next_index <- which.min(times)
      item <- env$queue[[next_index]]
      env$queue[[next_index]] <- NULL
      env$time <- max(env$time, item$at)
      item$fn()
      steps <- steps + 1L
    }
  }
  env
}


test_that("an index-pending read does not hit the 30 second history timeout", {
  clock <- plan173_clock()
  final <- list(list(id = "h-1", role = "assistant",
                     content = list(list(type = "text", text = "done"))))
  read_snapshot <- function(...) {
    if (clock$time < 45) {
      stop(structure(simpleError("indexing"),
                     class = c("claude_history_index_pending", "error", "condition")))
    }
    final
  }
  published <- list()
  completions <- list()
  reconciler <- .new_claude_transcript_reconciler(
    read_snapshot = read_snapshot,
    publish = function(thread_id, messages, revision, after_run_id) {
      published[[length(published) + 1L]] <<- messages
    },
    schedule = clock$schedule,
    now = function() clock$time
  )
  reconciler$reconcile(
    "thread", "session", NULL, "run-1", must_advance = TRUE,
    on_complete = function(ok, reason = NULL) {
      completions[[length(completions) + 1L]] <<- list(ok = ok, reason = reason)
    }
  )
  clock$run()
  expect_length(published, 1L)
  expect_identical(published[[1L]], final)
})


test_that("ordinary read errors still hit the 30 second history timeout", {
  clock <- plan173_clock()
  reasons <- list()
  reconciler <- .new_claude_transcript_reconciler(
    read_snapshot = function(...) stop("disk error"),
    publish = function(...) stop("must not publish"),
    schedule = clock$schedule,
    now = function() clock$time,
    on_deferred = function(thread_id, after_run_id, status, reason = NULL) {
      reasons[[length(reasons) + 1L]] <<- list(status = status, reason = reason)
    }
  )
  reconciler$reconcile("thread", "session", NULL, "run-1", must_advance = TRUE)
  clock$run()
  statuses <- vapply(reasons, `[[`, character(1), "status")
  expect_true("error" %in% statuses)
  expect_lt(clock$time, 40)
})


test_that("large first builds run in a background worker and become ready", {
  skip_on_cran()
  skip_if_not_installed("callr")
  skip_if_not_installed("pkgload")
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("bg-index-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  plan173_write(path, c(plan173_turn(1), plan173_turn(2, "b1")))
  withr::local_options(shinyAssistantUI.history_index_background_bytes = 1)

  counter <- plan173_count_parses()
  first <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.2.5",
                                         background = TRUE)
  expect_identical(first$state, "pending")
  expect_identical(counter$n, 0L)
  # A second request reuses the same worker.
  again <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.2.5",
                                         background = TRUE)
  expect_identical(again$state, "pending")
  expect_identical(.history_index_job_count(), 1L)

  deadline <- Sys.time() + 90
  result <- again
  while (identical(result$state, "pending") && Sys.time() < deadline) {
    Sys.sleep(0.25)
    result <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.2.5",
                                            background = TRUE)
  }
  expect_identical(result$state, "ready")
  expect_identical(counter$n, 0L)
  expect_identical(result$index$entries, .build_claude_history_index(path, "0.2.5")$entries)
  expect_identical(.history_index_job_count(), 0L)
})


test_that("without callr the first build stays synchronous", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("sync-index-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  plan173_write(path, plan173_turn(1))
  withr::local_options(shinyAssistantUI.history_index_background_bytes = 1)
  local_mocked_bindings(.history_background_available = function() FALSE)
  result <- .request_claude_history_index(path, cache_root = root, sdk_version = "0.2.5",
                                          background = TRUE)
  expect_identical(result$state, "ready")
  expect_length(result$index$entries, 4L)
})


test_that("loader reports indexing status and delivers the page when the worker finishes", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("loader-bg-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  plan173_write(path, plan173_turn(1))
  withr::local_options(shinyAssistantUI.history_index_dir = root)
  state <- new.env()
  state$requests <- 0L
  local_mocked_bindings(
    .claude_history_index_capability = function() list(
      ok = TRUE, version = "0.2.5", finder = function(session_id, directory) path
    ),
    .get_claude_session_messages = function(...) stop("public parser must not run"),
    .request_claude_history_index = function(path, cache_root, sdk_version, background = TRUE) {
      state$requests <- state$requests + 1L
      if (state$requests < 3L) return(list(state = "pending"))
      list(state = "ready", index = .load_claude_history_index(path, cache_root, sdk_version))
    },
    .history_index_schedule = function(callback, delay) {
      state$scheduled <- callback
      invisible(NULL)
    }
  )
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  pages <- list()
  statuses <- list()
  capture <- function(messages, cursor = NULL, has_more = FALSE, ...) {
    pages[[length(pages) + 1L]] <<- messages
  }
  status <- function(status, text = NULL) {
    statuses[[length(statuses) + 1L]] <<- list(status = status, text = text)
  }
  .call_history_callback(loader, list(
    session_id = "s", thread_id = "t", send_thread = capture, on_status = status,
    cursor = NULL, limit = 50L
  ))
  expect_length(pages, 0L)
  expect_identical(statuses[[1L]]$status, "history-indexing")
  state$scheduled()
  expect_length(pages, 0L)
  state$scheduled()
  expect_length(pages, 1L)
  expect_true(length(pages[[1L]]) > 0L)
  expect_identical(statuses[[length(statuses)]]$status, "idle")
})


test_that("loaders without on_status keep the existing signature contract", {
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  expect_true(all(c("session_id", "thread_id", "send_thread", "cursor", "limit", "project") %in%
                    names(formals(loader))))
})


test_that("appending one turn to a ~100 MB transcript updates the index in < 2 s", {
  skip_on_cran()
  skip_if_not(identical(Sys.getenv("AUI_HISTORY_PERF"), "1"), "set AUI_HISTORY_PERF=1")
  path <- file.path(tempdir(), "plan173-perf.jsonl")
  root <- tempfile("perf-index-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  turns <- as.integer(Sys.getenv("AUI_HISTORY_PERF_TURNS", "5000"))
  payload <- strrep("x", 20000L)
  con <- file(path, open = "wb")
  parent <- NULL
  for (chunk in split(seq_len(turns), ceiling(seq_len(turns) / 500))) {
    lines <- unlist(lapply(chunk, function(n) {
      out <- plan173_turn(n, parent, payload)
      parent <<- paste0("b", n)
      out
    }))
    writeBin(charToRaw(paste0(paste(lines, collapse = "\n"), "\n")), con)
  }
  close(con)
  message("perf transcript MB: ", round(file.info(path)$size / 1e6, 1))
  reader <- .new_claude_history_snapshot_reader(
    capability = function() list(ok = TRUE, version = "0.2.5",
                                 finder = function(session_id, directory) path),
    cache_root = root,
    decisions = function() list(),
    metadata = function() list(),
    stamp_paths = function() character(),
    fallback = function(...) stop("SDK full parse must not run")
  )
  withr::local_options(shinyAssistantUI.history_index_background_bytes = Inf)
  build <- system.time(reader("thread", "session", NULL))[["elapsed"]]
  message("first build + snapshot s: ", round(build, 2))
  stable <- system.time(reader("thread", "session", NULL))[["elapsed"]]
  message("unchanged re-read s: ", round(stable, 2))
  expect_lt(stable, 0.5)

  plan173_write(path, plan173_turn(turns + 1L, parent, payload), append = TRUE)
  elapsed <- system.time(tail <- reader("thread", "session", NULL))[["elapsed"]]
  message("incremental append + snapshot s: ", round(elapsed, 2))
  expect_true(paste0("h-b", turns + 1L) %in% vapply(tail, `[[`, character(1), "id"))
  expect_lt(elapsed, 2)

  index <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  page <- system.time(.claude_index_page(index, limit = 50L, traversal_id = "t"))[["elapsed"]]
  message("first page s: ", round(page, 2))
  expect_lt(page, 2)
})


test_that("tail snapshot honours the unit cap", {
  path <- tempfile(fileext = ".jsonl")
  on.exit(unlink(path, force = TRUE), add = TRUE)
  plan173_write(path, c(plan173_turn(1), plan173_turn(2, "b1"), plan173_turn(3, "b2")))
  index <- .build_claude_history_index(path, "0.2.5")
  ids <- function(messages) vapply(messages, `[[`, character(1), "id")
  two <- .claude_index_tail_messages(index, max_bytes = Inf, max_units = 2)
  expect_false("h-u1" %in% ids(two))
  expect_true(all(c("h-u2", "h-b3") %in% ids(two)))
  cached <- .claude_index_tail_messages(index, max_bytes = Inf, max_units = 2, cache = new.env())
  expect_identical(cached, two)
})

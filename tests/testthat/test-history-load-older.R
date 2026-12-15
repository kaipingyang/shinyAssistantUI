# 0.5.8.9036: "Load older" on a large conversation that is still being written.
# Older pages must keep working when the transcript grows between pages, after
# an old sidecar is upgraded, during a worker backoff, across compaction, and
# down to the earliest page. A page that cannot be read says why.

lo_session <- "36363636-3636-4363-8363-363636363636"

lo_line <- function(type, uuid, parent = NULL, content = NULL, ...) {
  as.character(jsonlite::toJSON(c(list(
    type = type, uuid = uuid, parentUuid = parent, sessionId = lo_session,
    message = list(role = type, content = content)
  ), list(...)), auto_unbox = TRUE, null = "null"))
}

lo_turn <- function(n, parent = NULL) {
  c(
    lo_line("user", paste0("u", n), parent, paste("question", n)),
    lo_line("assistant", paste0("a", n), paste0("u", n), list(list(
      type = "tool_use", id = paste0("tool-", n), name = "Bash",
      input = list(command = paste("echo", n))
    ))),
    lo_line("user", paste0("r", n), paste0("a", n), list(list(
      type = "tool_result", tool_use_id = paste0("tool-", n),
      content = strrep("x", 2000), is_error = FALSE
    )), toolUseResult = list(stdout = paste("out", n), stderr = "", interrupted = FALSE)),
    lo_line("assistant", paste0("b", n), paste0("r", n), list(list(
      type = "text", text = paste("answer", n)
    )))
  )
}

lo_turns <- function(turns, first_parent = NULL) {
  parent <- first_parent
  unlist(lapply(turns, function(n) {
    out <- lo_turn(n, parent)
    parent <<- paste0("b", n)
    out
  }))
}

lo_write <- function(path, lines, append = FALSE) {
  con <- file(path, open = if (append) "ab" else "wb")
  on.exit(close(con), add = TRUE)
  writeBin(charToRaw(enc2utf8(paste0(paste(lines, collapse = "\n"), "\n"))), con)
  # Same-second appends must still change the mtime the revision hashes.
  Sys.setFileTime(path, Sys.time() + stats::runif(1, 1, 100))
}

lo_env <- function(path, env = parent.frame()) {
  local_mocked_bindings(
    .claude_history_index_capability = function() list(
      ok = TRUE, version = "0.3.1", finder = function(session_id, directory) path
    ),
    .get_claude_session_messages = function(...) stop("public parser must not run"),
    .env = env
  )
}

lo_capture <- function() {
  out <- new.env()
  out$pages <- list()
  out$send <- function(messages, cursor = NULL, has_more = FALSE, error = NULL, ...) {
    out$pages[[length(out$pages) + 1L]] <- list(
      messages = messages, cursor = cursor, has_more = has_more, error = error
    )
  }
  out$last <- function() out$pages[[length(out$pages)]]
  out
}

lo_load <- function(loader, sink, cursor = NULL, limit = 8L) {
  .call_history_callback(loader, list(
    session_id = lo_session, thread_id = "thread", send_thread = sink$send,
    cursor = cursor, limit = limit
  ))
  sink$last()
}

lo_ids <- function(page) vapply(page$messages, `[[`, character(1), "id")

# Follows cursors to the end; `between` runs before each older page.
lo_page_all <- function(loader, sink, first, between = function(i) NULL, max_pages = 50L) {
  ids <- lo_ids(first)
  page <- first
  i <- 0L
  while (isTRUE(page$has_more) && is.null(page$error) && i < max_pages) {
    i <- i + 1L
    between(i)
    page <- lo_load(loader, sink, page$cursor)
    ids <- c(lo_ids(page), ids)
  }
  list(ids = ids, last = page, pages = i)
}

lo_setup <- function(env = parent.frame(), turns = 1:12) {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("lo-root-")
  withr::defer(unlink(c(path, root), recursive = TRUE, force = TRUE), envir = env)
  withr::local_options(shinyAssistantUI.history_index_dir = root, .local_envir = env)
  lo_write(path, lo_turns(turns))
  lo_env(path, env)
  list(path = path, root = root)
}

lo_expected <- function(turns) {
  paste0("h-", unlist(lapply(turns, function(n) paste0(c("u", "a", "b"), n))))
}


test_that("older pages keep working while the transcript grows between pages", {
  setup <- lo_setup()
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  sink <- lo_capture()
  first <- lo_load(loader, sink)
  expect_true(isTRUE(first$has_more))
  grown <- 12L
  result <- lo_page_all(loader, sink, first, between = function(i) {
    grown <<- grown + 1L
    lo_write(setup$path, lo_turn(grown, paste0("b", grown - 1L)), append = TRUE)
  })
  expect_null(result$last$error)
  expect_false(isTRUE(result$last$has_more))
  expect_null(result$last$cursor)
  # Every original message exactly once, oldest first; nothing from the growth.
  original <- result$ids[result$ids %in% lo_expected(1:12)]
  expect_identical(original, lo_expected(1:12))
  expect_identical(result$ids, unique(result$ids))
  expect_identical(result$ids[[1L]], "h-u1")
  expect_true(all(lo_expected(1:12) %in% result$ids))
  expect_false(any(lo_expected(13:grown) %in% result$ids))
})


test_that("a tail cursor from the reconciler still pages after the transcript grows", {
  setup <- lo_setup()
  withr::local_options(shinyAssistantUI.history_reconcile_units = 2L)
  reader <- .new_claude_history_snapshot_reader(
    capability = function() list(ok = TRUE, version = "0.3.1",
                                 finder = function(session_id, directory) setup$path),
    cache_root = setup$root,
    fallback = function(...) stop("SDK full parse must not run")
  )
  snapshot <- reader("thread", lo_session, NULL)
  history <- attr(snapshot, "history_page")
  expect_true(isTRUE(history$has_more))
  expect_false(is.null(.decode_history_cursor(history$cursor)$a))
  lo_write(setup$path, lo_turn(13, "b12"), append = TRUE)
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  sink <- lo_capture()
  page <- lo_load(loader, sink, history$cursor)
  expect_null(page$error)
  expect_gt(length(page$messages), 0L)
  result <- lo_page_all(loader, sink, page)
  ids <- c(result$ids, vapply(snapshot, `[[`, character(1), "id"))
  expect_true(all(lo_expected(1:12) %in% ids))
  expect_identical(result$ids[[1L]], "h-u1")
  expect_false(isTRUE(result$last$has_more))
})


test_that("an old sidecar upgraded in memory pages to the earliest page", {
  setup <- lo_setup()
  index <- .build_claude_history_index(setup$path, sdk_version = "0.3.1")
  legacy <- index
  legacy$parser <- NULL
  legacy$revision <- .claude_history_legacy_revision(legacy$source, "0.3.1")
  .write_history_sidecar(legacy, .claude_history_sidecar_path(setup$path, setup$root))
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  sink <- lo_capture()
  first <- lo_load(loader, sink)
  # Grow once so the legacy sidecar is extended, not just relabelled.
  result <- lo_page_all(loader, sink, first, between = function(i) {
    if (i == 1L) lo_write(setup$path, lo_turn(13, "b12"), append = TRUE)
  })
  expect_null(result$last$error)
  expect_identical(result$ids[[1L]], "h-u1")
  expect_true(all(lo_expected(1:12) %in% result$ids))
  expect_false(isTRUE(result$last$has_more))
})


test_that("during a worker backoff a valid sidecar or small append is still served", {
  setup <- lo_setup()
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  sink <- lo_capture()
  first <- lo_load(loader, sink)
  sidecar <- .claude_history_sidecar_path(setup$path, setup$root)
  assign(sidecar, list(count = 2L, next_at = as.numeric(Sys.time()) + 300),
         envir = .history_index_failures)
  withr::defer(if (exists(sidecar, envir = .history_index_failures, inherits = FALSE))
    rm(list = sidecar, envir = .history_index_failures))
  result <- lo_page_all(loader, sink, first, between = function(i) {
    if (i == 1L) lo_write(setup$path, lo_turn(13, "b12"), append = TRUE)
  })
  expect_null(result$last$error)
  expect_identical(result$ids[[1L]], "h-u1")
  expect_false(isTRUE(result$last$has_more))
})


test_that("an index that cannot be built during a backoff ends the page with an error", {
  setup <- lo_setup()
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  sink <- lo_capture()
  first <- lo_load(loader, sink)
  sidecar <- .claude_history_sidecar_path(setup$path, setup$root)
  unlink(sidecar)
  # 0.5.8.9042: the loader keeps its index in memory; rewrite the prefix so
  # that copy cannot be extended either.
  lines <- readLines(setup$path)
  lines[[1L]] <- sub("\\}$", ",\"rewritten\":true}", lines[[1L]])
  lo_write(setup$path, lines)
  withr::local_options(shinyAssistantUI.history_index_background_bytes = 1)
  local_mocked_bindings(.history_background_available = function() TRUE)
  assign(sidecar, list(count = 1L, next_at = as.numeric(Sys.time()) + 300),
         envir = .history_index_failures)
  withr::defer(rm(list = sidecar, envir = .history_index_failures))
  page <- lo_load(loader, sink, first$cursor)
  expect_identical(page$error, "index-failed")
  expect_true(isTRUE(page$has_more))
  expect_identical(page$cursor, first$cursor)   # Retry asks for the same page
  expect_length(page$messages, 0L)
})


test_that("an older page waits for a running build, then times out with an error", {
  setup <- lo_setup()
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  sink <- lo_capture()
  first <- lo_load(loader, sink)
  state <- new.env()
  state$ready <- FALSE
  state$scheduled <- list()
  real_request <- .request_claude_history_index
  local_mocked_bindings(
    .request_claude_history_index = function(path, ...) {
      if (!isTRUE(state$ready)) return(list(state = "pending", started = Sys.time()))
      real_request(path, ...)
    },
    .history_index_schedule = function(callback, delay) {
      state$scheduled <- c(state$scheduled, callback)
      invisible(NULL)
    }
  )
  run <- function() {
    callbacks <- state$scheduled
    state$scheduled <- list()
    for (callback in callbacks) callback()
  }
  before <- length(sink$pages)
  .call_history_callback(loader, list(
    session_id = lo_session, thread_id = "thread", send_thread = sink$send,
    cursor = first$cursor, limit = 8L
  ))
  expect_length(sink$pages, before)           # nothing yet: waiting
  expect_length(state$scheduled, 1L)
  run()
  expect_length(sink$pages, before)
  state$ready <- TRUE
  run()
  expect_length(sink$pages, before + 1L)
  expect_null(sink$last()$error)
  expect_gt(length(sink$last()$messages), 0L)

  # A build that never finishes ends with an explicit timeout.
  withr::local_options(shinyAssistantUI.history_older_max_wait = 0)
  state$ready <- FALSE
  next_cursor <- sink$last()$cursor
  .call_history_callback(loader, list(
    session_id = lo_session, thread_id = "thread", send_thread = sink$send,
    cursor = next_cursor, limit = 8L
  ))
  expect_identical(sink$last()$error, "index-timeout")
  expect_identical(sink$last()$cursor, next_cursor)
  expect_length(state$scheduled, 0L)
})


test_that("paging crosses a compact summary and survives a compaction mid-paging", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("lo-compact-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  withr::local_options(shinyAssistantUI.history_index_dir = root)
  # Turns 1-6, a compact summary record continuing the chain, then turns 7-12.
  lines <- c(
    lo_turns(1:6),
    lo_line("user", "cs1", "b6", "Summary of the conversation so far", isCompactSummary = TRUE),
    lo_turns(7:12, first_parent = "cs1")
  )
  lo_write(path, lines)
  lo_env(path)
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  sink <- lo_capture()
  first <- lo_load(loader, sink)
  result <- lo_page_all(loader, sink, first, between = function(i) {
    # Auto-compact while the user pages: a new boundary with no parent starts a
    # new latest chain that no longer contains the earlier records.
    if (i == 1L) lo_write(path, c(
      lo_line("system", "cb2", NULL, NULL, subtype = "compact_boundary",
              logicalParentUuid = "b12"),
      lo_line("user", "cs2", "cb2", "Second summary", isCompactSummary = TRUE),
      lo_turn(13, "cs2")
    ), append = TRUE)
  })
  expect_null(result$last$error)
  expect_true(all(lo_expected(1:12) %in% result$ids))
  expect_true("h-cs1" %in% result$ids)
  expect_identical(result$ids[[1L]], "h-u1")
  expect_identical(result$ids, unique(result$ids))
  expect_false(isTRUE(result$last$has_more))
})


test_that("the earliest page ends paging without an error", {
  setup <- lo_setup(turns = 1:3)
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  sink <- lo_capture()
  first <- lo_load(loader, sink, limit = 3L)
  result <- lo_page_all(loader, sink, first)
  expect_identical(result$ids, lo_expected(1:3))
  expect_false(isTRUE(result$last$has_more))
  expect_null(result$last$cursor)
  expect_null(result$last$error)
})


test_that("a rewritten transcript makes the older page stale, and says so", {
  setup <- lo_setup()
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  sink <- lo_capture()
  first <- lo_load(loader, sink)
  # Different records (new uuids): the anchor is gone.
  lines <- gsub('"uuid":"([uabr])', '"uuid":"x\\1', lo_turns(1:12))
  lines <- gsub('"parentUuid":"([uabr])', '"parentUuid":"x\\1', lines)
  lo_write(setup$path, lines)
  page <- lo_load(loader, sink, first$cursor)
  expect_identical(page$error, "stale")
  expect_length(page$messages, 0L)
  expect_false(isTRUE(page$has_more))
})

test_that("0.5.8.9042: older pages reuse the loader's index instead of reading the sidecar", {
  path <- tempfile(fileext = ".jsonl")
  lo_write(path, lo_turns(1:12))
  lo_env(path)
  withr::local_options(shinyAssistantUI.history_index_dir = tempfile("idx-"))
  reads <- 0L
  original <- .read_history_sidecar
  local_mocked_bindings(.read_history_sidecar = function(sidecar) {
    reads <<- reads + 1L
    original(sidecar)
  })
  loader <- make_claude_session_loader(session_map_path = tempfile(fileext = ".rds"))
  sink <- lo_capture()
  page <- lo_load(loader, sink)
  expect_true(page$has_more)
  before <- reads
  seen <- lo_ids(page)
  while (isTRUE(page$has_more)) {
    page <- lo_load(loader, sink, cursor = page$cursor)
    seen <- c(lo_ids(page), seen)
  }
  expect_identical(reads, before)
  expect_false(anyDuplicated(seen) > 0L)
  # A grown transcript extends the kept index (still no sidecar read).
  lo_write(path, lo_turns(13, first_parent = "b12"), append = TRUE)
  page <- lo_load(loader, sink)
  expect_identical(reads, before)
  expect_true("u13" %in% unlist(lapply(page$messages, function(m) m$id)) ||
                any(grepl("13", lo_ids(page))))
})

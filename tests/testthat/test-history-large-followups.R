# OPT-012: large-session history follow-ups.
# (1) A bounded authoritative tail carries the paging cursor for the units
#     before it, and the session loader accepts that cursor.
# (2) A first index build that outlives the loader's wait still delivers the
#     page to the waiting request, unless a newer request superseded it.

opt012_line <- function(type, uuid, parent = NULL, content = NULL) {
  as.character(jsonlite::toJSON(list(
    type = type, uuid = uuid, parentUuid = parent,
    sessionId = "12121212-1212-4121-8121-121212121212",
    message = list(role = type, content = content)
  ), auto_unbox = TRUE, null = "null"))
}

opt012_turn <- function(n, parent = NULL) {
  c(
    opt012_line("user", paste0("u", n), parent, paste("question", n)),
    opt012_line("assistant", paste0("a", n), paste0("u", n), list(list(
      type = "tool_use", id = paste0("tool-", n), name = "Read",
      input = list(file_path = "R/x.R")
    ))),
    opt012_line("user", paste0("r", n), paste0("a", n), list(list(
      type = "tool_result", tool_use_id = paste0("tool-", n), content = "result",
      is_error = FALSE
    ))),
    opt012_line("assistant", paste0("b", n), paste0("r", n), list(list(
      type = "text", text = paste("answer", n)
    )))
  )
}

opt012_write <- function(path, turns, append = FALSE, first_parent = NULL) {
  parent <- first_parent
  lines <- unlist(lapply(turns, function(n) {
    out <- opt012_turn(n, parent)
    parent <<- paste0("b", n)
    out
  }))
  con <- file(path, open = if (append) "ab" else "wb")
  on.exit(close(con), add = TRUE)
  writeBin(charToRaw(paste0(paste(lines, collapse = "\n"), "\n")), con)
}

opt012_ids <- function(messages) vapply(messages, `[[`, character(1), "id")

opt012_reader <- function(path, root) {
  .new_claude_history_snapshot_reader(
    capability = function() list(ok = TRUE, version = "0.2.5",
                                 finder = function(session_id, directory) path),
    cache_root = root,
    fallback = function(...) stop("SDK full parse must not run")
  )
}


test_that("a full snapshot carries no paging cursor (small sessions unchanged)", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("opt012-full-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  opt012_write(path, 1:3)
  snapshot <- opt012_reader(path, root)("thread", "session", NULL)
  expect_identical(opt012_ids(snapshot)[[1L]], "h-u1")
  expect_null(attr(snapshot, "history_page"))
})


test_that("a bounded tail carries the loader cursor for the units before it", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("opt012-tail-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  opt012_write(path, 1:6)
  withr::local_options(shinyAssistantUI.history_reconcile_units = 2L)
  snapshot <- opt012_reader(path, root)("thread", "session", NULL)
  expect_false("h-u4" %in% opt012_ids(snapshot))
  expect_true(all(c("h-u5", "h-b6") %in% opt012_ids(snapshot)))
  page <- attr(snapshot, "history_page")
  expect_true(isTRUE(page$has_more))
  decoded <- .decode_history_cursor(page$cursor)
  index <- .load_claude_history_index(path, cache_root = root, sdk_version = "0.2.5")
  expect_identical(decoded$r, index$revision)
  expect_identical(decoded$t, .history_tail_traversal_id(index$revision))
  expect_identical(decoded$u, 4L)
})


test_that("a bounded tail is capped to one history page of records", {
  path <- tempfile(fileext = ".jsonl")
  on.exit(unlink(path, force = TRUE), add = TRUE)
  opt012_write(path, 1:6)
  index <- .build_claude_history_index(path, "0.2.5")
  # Bounded (5 of 6 units) and the page cap keeps only the newest 2 units (8 records).
  capped <- .claude_index_tail_messages(index, max_bytes = Inf, max_units = 5, max_page = 8)
  expect_identical(attr(capped, "tail_lower"), 5L)
  expect_false("h-u4" %in% opt012_ids(capped))
  expect_true(all(c("h-u5", "h-b6") %in% opt012_ids(capped)))
  # Not bounded: the page cap never applies to a full snapshot.
  full <- .claude_index_tail_messages(index, max_bytes = Inf, max_units = 200, max_page = 8)
  expect_identical(attr(full, "tail_lower"), 1L)
  expect_identical(opt012_ids(full)[[1L]], "h-u1")
  cached <- .claude_index_tail_messages(index, max_bytes = Inf, max_units = 5, max_page = 8,
                                        cache = new.env())
  expect_identical(cached, capped)
})


opt012_loader_env <- function(path, env = parent.frame(), finder = NULL) {
  local_mocked_bindings(
    .claude_history_index_capability = function() list(
      ok = TRUE, version = "0.2.5",
      finder = finder %||% function(session_id, directory) path
    ),
    .get_claude_session_messages = function(...) stop("public parser must not run"),
    .env = env
  )
}


test_that("the loader pages from a tail cursor and keeps paging with its own cursors", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("opt012-loader-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  opt012_write(path, 1:6)
  withr::local_options(
    shinyAssistantUI.history_index_dir = root,
    shinyAssistantUI.history_reconcile_units = 2L
  )
  opt012_loader_env(path)
  snapshot <- opt012_reader(path, root)("thread", "session", NULL)
  cursor <- attr(snapshot, "history_page")$cursor

  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  pages <- list()
  capture <- function(messages, cursor = NULL, has_more = FALSE, ...) {
    pages[[length(pages) + 1L]] <<- list(messages = messages, cursor = cursor, has_more = has_more)
  }
  .call_history_callback(loader, list(
    session_id = "session", thread_id = "thread", send_thread = capture,
    cursor = cursor, limit = 8L
  ))
  expect_length(pages, 1L)
  expect_identical(opt012_ids(pages[[1L]]$messages)[[1L]], "h-u3")
  expect_true("h-b4" %in% opt012_ids(pages[[1L]]$messages))
  expect_true(isTRUE(pages[[1L]]$has_more))

  .call_history_callback(loader, list(
    session_id = "session", thread_id = "thread", send_thread = capture,
    cursor = pages[[1L]]$cursor, limit = 8L
  ))
  expect_length(pages, 2L)
  expect_identical(opt012_ids(pages[[2L]]$messages)[[1L]], "h-u1")
  expect_false(isTRUE(pages[[2L]]$has_more))
})


test_that("a tail cursor survives an append and is stale when forged", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("opt012-stale-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  opt012_write(path, 1:6)
  withr::local_options(
    shinyAssistantUI.history_index_dir = root,
    shinyAssistantUI.history_reconcile_units = 2L
  )
  opt012_loader_env(path)
  snapshot <- opt012_reader(path, root)("thread", "session", NULL)
  cursor <- attr(snapshot, "history_page")$cursor
  decoded <- .decode_history_cursor(cursor)
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  pages <- list()
  capture <- function(messages, cursor = NULL, has_more = FALSE, ...) {
    pages[[length(pages) + 1L]] <<- list(messages = messages, has_more = has_more)
  }
  forged <- .encode_history_cursor(.history_tail_traversal_id("other"), "other", 4L)
  .call_history_callback(loader, list(
    session_id = "session", thread_id = "thread", send_thread = capture, cursor = forged
  ))
  expect_length(pages[[1L]]$messages, 0L)
  expect_false(isTRUE(pages[[1L]]$has_more))

  Sys.sleep(1.1)
  opt012_write(path, 7, append = TRUE, first_parent = "b6")
  .call_history_callback(loader, list(
    session_id = "session", thread_id = "thread", send_thread = capture, cursor = cursor
  ))
  # 0.5.8.9036: appending (a reply in progress) keeps the anchored cursor usable.
  expect_identical(opt012_ids(pages[[2L]]$messages)[[1L]], "h-u1")
  expect_false("h-u7" %in% opt012_ids(pages[[2L]]$messages))
  expect_true(nzchar(decoded$t))
})


test_that("a tail cursor for a new browser thread resolves through the session map", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("opt012-map-")
  map <- tempfile(fileext = ".rds")
  on.exit(unlink(c(path, root, map), recursive = TRUE, force = TRUE), add = TRUE)
  opt012_write(path, 1:6)
  withr::local_options(
    shinyAssistantUI.history_index_dir = root,
    shinyAssistantUI.history_reconcile_units = 2L
  )
  opt012_loader_env(path, finder = function(session_id, directory) {
    if (identical(session_id, "real-session")) path else stop("unknown session")
  })
  .update_claude_session_map(map, "local-thread", "real-session")
  snapshot <- opt012_reader(path, root)("local-thread", "real-session", NULL)
  loader <- make_claude_session_loader(map)
  pages <- list()
  capture <- function(messages, ...) pages[[length(pages) + 1L]] <<- messages
  .call_history_callback(loader, list(
    session_id = "local-thread", thread_id = "local-thread", send_thread = capture,
    cursor = attr(snapshot, "history_page")$cursor, limit = 50L
  ))
  expect_identical(opt012_ids(pages[[1L]])[[1L]], "h-u1")
})


test_that("assistantUIServer forwards a tail cursor with the proactive replacement", {
  sent <- list()
  callbacks <- new.env(parent = emptyenv())
  transcript <- list(list(
    id = "h-tail", role = "assistant",
    content = list(list(type = "text", text = "tail"))
  ))
  attr(transcript, "history_page") <- list(cursor = "tail-cursor", has_more = TRUE)
  handler <- function(message, on_proactive_messages, on_done) {
    callbacks$messages <- on_proactive_messages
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
      text = "start", threadId = "thread-tail", runId = "run-1",
      attachments = list(), ts = 1
    ))
    for (i in seq_len(200L)) {
      later::run_now(0.01)
      session$flushReact()
      if (is.function(callbacks$messages)) break
    }
    expect_true(is.function(callbacks$messages))
    callbacks$messages(messages = transcript, revision = 2L, after_run_id = "run-1")
    session$flushReact()
    proactive <- Filter(
      function(item) identical(item$type, "chat_input:proactive-messages"), sent
    )
    expect_length(proactive, 1L)
    payload <- proactive[[1L]]$message
    expect_identical(payload$cursor, "tail-cursor")
    expect_true(isTRUE(payload$hasMore))
    expect_null(attr(payload$messages, "history_page"))
    expect_identical(payload$messages[[1L]]$id, "h-tail")
  })
})


opt012_pending_loader <- function(path, state, env = parent.frame()) {
  local_mocked_bindings(
    .claude_history_index_capability = function() list(
      ok = TRUE, version = "0.2.5", finder = function(session_id, directory) path
    ),
    .get_claude_session_messages = function(...) stop("public parser must not run"),
    .request_claude_history_index = function(path, cache_root, sdk_version, background = TRUE) {
      state$requests <- state$requests + 1L
      if (!isTRUE(state$ready)) return(list(state = "pending"))
      list(state = "ready", index = .load_claude_history_index(path, cache_root, sdk_version))
    },
    .history_index_schedule = function(callback, delay) {
      state$scheduled <- c(state$scheduled, callback)
      invisible(NULL)
    },
    .env = env
  )
}

opt012_run_scheduled <- function(state) {
  callbacks <- state$scheduled
  state$scheduled <- list()
  for (callback in callbacks) callback()
}


test_that("a build finishing after the wait budget still delivers the page to its request", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("opt012-late-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  opt012_write(path, 1)
  withr::local_options(
    shinyAssistantUI.history_index_dir = root,
    shinyAssistantUI.history_index_wait = 0
  )
  state <- new.env()
  state$requests <- 0L
  state$scheduled <- list()
  opt012_pending_loader(path, state)
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  pages <- list()
  statuses <- character()
  .call_history_callback(loader, list(
    session_id = "s", thread_id = "t",
    send_thread = function(messages, ...) pages[[length(pages) + 1L]] <<- messages,
    on_status = function(status, text = NULL) statuses <<- c(statuses, status)
  ))
  expect_identical(statuses, "history-indexing")
  Sys.sleep(0.05)
  opt012_run_scheduled(state)
  expect_length(pages, 0L)
  state$ready <- TRUE
  opt012_run_scheduled(state)
  expect_length(pages, 1L)
  expect_true(length(pages[[1L]]) > 0L)
  expect_false(any(c("history-indexed", "history-index-timeout") %in% statuses))
  expect_identical(utils::tail(statuses, 1L), "idle")
})


test_that("a newer request for the same session supersedes the waiting one", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("opt012-super-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  opt012_write(path, 1)
  withr::local_options(shinyAssistantUI.history_index_dir = root)
  state <- new.env()
  state$requests <- 0L
  state$scheduled <- list()
  opt012_pending_loader(path, state)
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  first <- list()
  second <- list()
  .call_history_callback(loader, list(
    session_id = "s", thread_id = "t",
    send_thread = function(messages, ...) first[[length(first) + 1L]] <<- messages,
    on_status = function(...) NULL
  ))
  .call_history_callback(loader, list(
    session_id = "s", thread_id = "t",
    send_thread = function(messages, ...) second[[length(second) + 1L]] <<- messages,
    on_status = function(...) NULL
  ))
  state$ready <- TRUE
  opt012_run_scheduled(state)
  expect_length(first, 0L)
  expect_length(second, 1L)
})


test_that("the waiting request ends with a timeout status after the maximum wait", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("opt012-max-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  opt012_write(path, 1)
  withr::local_options(
    shinyAssistantUI.history_index_dir = root,
    shinyAssistantUI.history_index_wait = 0,
    shinyAssistantUI.history_index_max_wait = 0
  )
  state <- new.env()
  state$requests <- 0L
  state$scheduled <- list()
  opt012_pending_loader(path, state)
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  pages <- list()
  statuses <- character()
  .call_history_callback(loader, list(
    session_id = "s", thread_id = "t",
    send_thread = function(messages, ...) pages[[length(pages) + 1L]] <<- messages,
    on_status = function(status, text = NULL) statuses <<- c(statuses, status)
  ))
  Sys.sleep(0.05)
  opt012_run_scheduled(state)
  expect_length(pages, 0L)
  expect_identical(utils::tail(statuses, 1L), "history-index-timeout")
})


test_that("the worker honours the build-delay test seam", {
  captured <- NULL
  local_mocked_bindings(
    r_bg = function(func, args, ...) {
      captured <<- args
      structure(list(), class = "fake_process")
    },
    .package = "callr"
  )
  withr::local_options(shinyAssistantUI.history_index_worker_delay = 3)
  .start_history_index_worker("x.jsonl", tempdir(), "0.2.5")
  expect_identical(captured$delay, 3)
})


test_that("a late indexed page is routed to its own thread and request id", {
  sent <- list()
  deliver <- new.env(parent = emptyenv())
  loader <- function(session_id, thread_id, send_thread, cursor = NULL, limit = 50L,
                     project = NULL, on_status = NULL) {
    if (identical(thread_id, "huge")) {
      on_status("history-indexing", "Indexing large conversation history…")
      deliver$late <- function() send_thread(list(list(
        id = "h-late", role = "user", content = list(list(type = "text", text = "late"))
      )))
    } else {
      send_thread(list(list(
        id = "h-small", role = "user", content = list(list(type = "text", text = "small"))
      )))
    }
  }
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(message, on_done) on_done(),
                      on_session_load = loader)
  }, {
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input = list(
      type = "load_session", sessionId = "huge", threadId = "huge", requestId = "req-huge"
    ))
    session$setInputs(chat_input = list(
      type = "load_session", sessionId = "small", threadId = "small", requestId = "req-small"
    ))
    deliver$late()
    loads <- Filter(function(item) identical(item$type, "chat_input:load-thread"), sent)
    expect_length(loads, 2L)
    expect_identical(loads[[1L]]$message$threadId, "small")
    expect_identical(loads[[2L]]$message$threadId, "huge")
    expect_identical(loads[[2L]]$message$requestId, "req-huge")
    expect_false(isTRUE(loads[[2L]]$message$prepend))
    status <- Filter(function(item) identical(item$type, "chat_input:status"), sent)
    expect_identical(status[[1L]]$message$threadId, "huge")
    expect_identical(status[[1L]]$message$status, "history-indexing")
  })
})


test_that("Plan 193: a large transcript reports history-reading before the blocking index request", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("plan193-reading-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  opt012_write(path, 1)
  withr::local_options(
    shinyAssistantUI.history_index_dir = root,
    shinyAssistantUI.history_index_wait = 0,
    # Treat the small fixture as "large" for this check.
    shinyAssistantUI.history_index_background_bytes = 1
  )
  state <- new.env()
  state$requests <- 0L
  state$scheduled <- list()
  state$ready <- TRUE
  events <- character()
  opt012_pending_loader(path, state)
  local_mocked_bindings(
    .request_claude_history_index = function(path, cache_root, sdk_version, background = TRUE) {
      events <<- c(events, "request")
      list(state = "ready", index = .load_claude_history_index(path, cache_root, sdk_version))
    }
  )
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  pages <- list()
  .call_history_callback(loader, list(
    session_id = "s", thread_id = "t",
    send_thread = function(messages, ...) pages[[length(pages) + 1L]] <<- messages,
    on_status = function(status, text = NULL) events <<- c(events, status)
  ))
  expect_identical(events[1:2], c("history-reading", "request"))
  expect_length(pages, 1L)
})

test_that("Plan 193: a small transcript does not report history-reading", {
  path <- tempfile(fileext = ".jsonl")
  root <- tempfile("plan193-small-")
  on.exit(unlink(c(path, root), recursive = TRUE, force = TRUE), add = TRUE)
  opt012_write(path, 1)
  withr::local_options(shinyAssistantUI.history_index_dir = root)
  state <- new.env()
  state$requests <- 0L
  state$scheduled <- list()
  state$ready <- TRUE
  opt012_pending_loader(path, state)
  loader <- make_claude_session_loader(tempfile(fileext = ".rds"))
  statuses <- character()
  .call_history_callback(loader, list(
    session_id = "s", thread_id = "t", send_thread = function(...) NULL,
    on_status = function(status, text = NULL) statuses <<- c(statuses, status)
  ))
  expect_false("history-reading" %in% statuses)
})

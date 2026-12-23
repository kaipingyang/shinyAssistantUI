# Plan 203: a Background Job keeps a running reply when its page goes away.
# The page's callbacks become sinks, the turn is never cancelled by the page
# leaving, and pending approvals wait for the next page that opens the thread.

kept_handler <- function() {
  handler <- make_claude_handler(session_map_path = tempfile(fileext = ".rds"))
  withr::defer(attr(handler, "cleanup")(), envir = parent.frame())
  handler
}

test_that("the Claude handler advertises keeping runs and its controls", {
  handler <- kept_handler()
  expect_true(isTRUE(attr(handler, "keep_runs_on_disconnect")))
  expect_true("keep_active" %in% names(formals(attr(handler, "detach_ui_owner"))))
  for (name in c("adopt_pending_approval", "cancel_kept_turn", "thread_running"))
    expect_true(is.function(attr(handler, name)), info = name)
})

test_that("a kept turn is not cancelled and its streaming goes nowhere", {
  handler <- kept_handler()
  attach <- attr(handler, "attach_ui_owner"); detach <- attr(handler, "detach_ui_owner")
  set_active <- attr(handler, ".set_active_turn"); bind <- attr(handler, ".bind_turn_callback")
  chunks <- character()
  expect_true(attach("t1", "page-a", list(on_chunk = function(...) chunks <<- c(chunks, "a"))))
  set_active("t1", "page-a")
  is_cancelled <- bind("t1", "is_cancelled", function(...) TRUE)
  on_chunk <- bind("t1", "on_chunk")
  expect_true(attr(handler, "thread_running")("t1"))

  expect_true(detach("page-a", keep_active = TRUE))
  expect_false(is_cancelled())                 # the page left: the turn goes on
  expect_null(on_chunk(text = "x"))            # dropped, no error
  expect_length(chunks, 0L)
})

test_that("without keep_active the page leaving still cancels (embedded widgets)", {
  handler <- kept_handler()
  attach <- attr(handler, "attach_ui_owner"); detach <- attr(handler, "detach_ui_owner")
  set_active <- attr(handler, ".set_active_turn"); bind <- attr(handler, ".bind_turn_callback")
  expect_true(attach("t2", "page-a", list(on_chunk = function(...) NULL)))
  set_active("t2", "page-a")
  is_cancelled <- bind("t2", "is_cancelled", function(...) TRUE)
  expect_true(detach("page-a"))
  expect_true(is_cancelled())
})

test_that("a pending approval waits for the next page and its decision settles the turn", {
  handler <- kept_handler()
  attach <- attr(handler, "attach_ui_owner"); detach <- attr(handler, "detach_ui_owner")
  set_active <- attr(handler, ".set_active_turn")
  attr(handler, ".remember_approval_card")("t3", list(
    tool_call_id = "tool-1", tool_name = "Bash", args = list(command = "ls"),
    annotations = list(requiresApproval = TRUE)
  ))
  expect_true(attach("t3", "page-a", list(on_chunk = function(...) NULL)))
  set_active("t3", "page-a")
  expect_true(detach("page-a", keep_active = TRUE))

  # The old page's approval promise is handed over instead of being refused.
  decision <- NULL
  expect_true(attr(handler, "adopt_pending_approval")("t3", "tool-1", function(value) decision <<- value))
  expect_null(decision)                         # no page yet: it waits

  # A second page opens the thread: the card is shown again and asks there.
  cards <- list(); resolvers <- list()
  expect_true(attach("t3", "page-b", list(
    on_tool_call = function(...) cards[[length(cards) + 1L]] <<- list(...),
    wait_for_approval = function(tool_id) promises::promise(function(resolve, reject) {
      resolvers[[tool_id]] <<- resolve
    })
  ), history_only = TRUE))
  expect_length(cards, 1L)
  expect_identical(cards[[1L]]$tool_call_id, "tool-1")
  expect_true(isTRUE(cards[[1L]]$annotations$requiresApproval))
  resolvers[["tool-1"]](list(approved = TRUE, toolCallId = "tool-1"))
  for (i in 1:5) later::run_now(0.05)
  expect_true(isTRUE(decision$approved))
})

test_that("an approval asked after the page left is held, then answered by the next page", {
  handler <- kept_handler()
  attach <- attr(handler, "attach_ui_owner"); detach <- attr(handler, "detach_ui_owner")
  set_active <- attr(handler, ".set_active_turn"); bind <- attr(handler, ".bind_turn_callback")
  expect_true(attach("t4", "page-a", list(
    on_chunk = function(...) NULL,
    wait_for_approval = function(tool_id) promises::promise_resolve(list(approved = FALSE))
  )))
  set_active("t4", "page-a")
  wait <- bind("t4", "wait_for_approval")
  expect_true(detach("page-a", keep_active = TRUE))
  attr(handler, ".remember_approval_card")("t4", list(
    tool_call_id = "tool-2", tool_name = "Edit", args = list(),
    annotations = list(requiresApproval = TRUE)
  ))
  decision <- NULL
  promises::then(wait("tool-2"), function(value) decision <<- value)
  for (i in 1:3) later::run_now(0.05)
  expect_null(decision)                          # nobody to ask: it waits
  expect_true(attach("t4", "page-b", list(
    on_tool_call = function(...) NULL,
    wait_for_approval = function(tool_id) promises::promise_resolve(list(approved = TRUE))
  ), history_only = TRUE))
  for (i in 1:5) later::run_now(0.05)
  expect_true(isTRUE(decision$approved))
})

test_that("Stop from the page now showing the thread ends a kept turn", {
  handler <- kept_handler()
  attach <- attr(handler, "attach_ui_owner"); detach <- attr(handler, "detach_ui_owner")
  set_active <- attr(handler, ".set_active_turn"); bind <- attr(handler, ".bind_turn_callback")
  expect_true(attach("t5", "page-a", list(on_chunk = function(...) NULL)))
  set_active("t5", "page-a")
  is_cancelled <- bind("t5", "is_cancelled", function(...) TRUE)
  expect_true(detach("page-a", keep_active = TRUE))
  expect_false(is_cancelled())
  expect_true(attr(handler, "cancel_kept_turn")("t5"))
  expect_true(is_cancelled())
  expect_false(attr(handler, "cancel_kept_turn")("no-such-thread"))
})

test_that("history of a still-running reply has no interrupted-turn mark", {
  msgs <- list(
    list(id = "u", role = "user", content = list()),
    list(id = "a", role = "assistant", content = list(),
         metadata = list(custom = list(endedAt = "2026-12-06T08:00:00Z", other = 1)))
  )
  out <- shinyAssistantUI:::.mark_last_still_running(msgs)
  expect_null(out[[2L]]$metadata$custom$endedAt)
  expect_true(isTRUE(out[[2L]]$metadata$custom$stillRunning))
  expect_identical(out[[2L]]$metadata$custom$other, 1)
  expect_null(out[[1L]]$metadata)
  expect_identical(shinyAssistantUI:::.mark_last_still_running(list()), list())
})

# ── server: closing the page of a Background Job keeps the reply running ───────
keep_fixture <- function(keep_attr = TRUE) {
  state <- new.env(parent = emptyenv())
  state$cancelled <- character(); state$resolvers <- list(); state$settled <- character()
  state$detached <- list(); state$adopted <- character(); state$approval <- NULL
  handler <- function(thread_id, register_cancel, wait_for_approval, ...) {
    promise <- promises::promise(function(resolve, reject) {
      state$resolvers[[thread_id]] <- resolve
      register_cancel(function() { state$cancelled <- c(state$cancelled, thread_id); resolve(NULL) })
    })
    state$approval <- wait_for_approval("tool-x")
    promises::then(promise, function(value) { state$settled <- c(state$settled, thread_id); NULL })
  }
  attr(handler, "keep_runs_on_disconnect") <- keep_attr
  attr(handler, "detach_ui_owner") <- function(ui_owner, keep_active = FALSE) {
    state$detached[[length(state$detached) + 1L]] <- keep_active
    invisible(TRUE)
  }
  attr(handler, "adopt_pending_approval") <- function(thread_id, tool_id, resolve) {
    state$adopted <- c(state$adopted, tool_id); TRUE
  }
  list(state = state, handler = handler)
}
start_turn <- function(session, state, thread) {
  session$flushReact()
  session$setInputs(chat_input = list(text = "long reply", threadId = thread,
                                      runId = paste0("run-", thread), ts = 1))
  deadline <- Sys.time() + 5
  while (is.null(state$resolvers[[thread]])) {
    session$flushReact(); later::run_now(0.01)
    if (Sys.time() > deadline) stop("turn did not start")
  }
}
finish <- function(state) {
  for (resolve in state$resolvers) resolve(NULL)
  deadline <- Sys.time() + 2
  while (length(state$settled) < length(state$resolvers) && Sys.time() < deadline) later::run_now(0.01)
}

test_that("a Background Job page closing keeps the reply and hands approvals over", {
  f <- keep_fixture()
  withr::defer(finish(f$state))
  session <- shiny::MockShinySession$new()
  shiny::withReactiveDomain(session, assistantUIServer("chat", f$handler, keep_runs_on_disconnect = TRUE))
  start_turn(session, f$state, "kept")
  session$close()
  expect_length(f$state$cancelled, 0L)               # not cancelled
  expect_identical(f$state$adopted, "tool-x")        # approval handed over, not refused
  expect_true(isTRUE(f$state$detached[[1L]]))        # detached with keep_active
})

test_that("an embedded widget (no keep option) still cancels when its page closes", {
  f <- keep_fixture()
  withr::defer(finish(f$state))
  session <- shiny::MockShinySession$new()
  shiny::withReactiveDomain(session, assistantUIServer("chat", f$handler))
  start_turn(session, f$state, "embedded")
  session$close()
  expect_identical(f$state$cancelled, "embedded")
  expect_length(f$state$adopted, 0L)
  expect_false(isTRUE(f$state$detached[[1L]]))
})

test_that("keep is ignored for handlers that cannot keep runs", {
  f <- keep_fixture(keep_attr = FALSE)
  withr::defer(finish(f$state))
  session <- shiny::MockShinySession$new()
  shiny::withReactiveDomain(session, assistantUIServer("chat", f$handler, keep_runs_on_disconnect = TRUE))
  start_turn(session, f$state, "legacy")
  session$close()
  expect_identical(f$state$cancelled, "legacy")
})

test_that("a tool-free transcript reconciles through the index (no rep() error)", {
  config <- withr::local_tempdir()
  project <- withr::local_tempdir()
  withr::local_envvar(CLAUDE_CONFIG_DIR = config)
  sid <- "aaaaaaaa-1111-4111-8111-111111111111"
  dir <- file.path(config, "projects", gsub("[^a-zA-Z0-9]", "-", normalizePath(project)))
  dir.create(dir, recursive = TRUE)
  rec <- function(role, content, id, parent) as.character(jsonlite::toJSON(list(
    type = role, uuid = id, parentUuid = parent, sessionId = sid, cwd = normalizePath(project),
    timestamp = "2026-12-06T00:00:00Z", message = list(role = role, content = content)
  ), auto_unbox = TRUE, null = "null"))
  writeLines(c(rec("user", "hello", "u1", NULL),
               rec("assistant", list(list(type = "text", text = "TOOL_FREE_REPLY")), "a1", "u1")),
             file.path(dir, paste0(sid, ".jsonl")))
  supported <- shinyAssistantUI:::.claude_history_index_capability()
  skip_if_not(isTRUE(supported$ok), "history index not available")
  reader <- shinyAssistantUI:::.new_claude_history_snapshot_reader(
    cache_root = withr::local_tempdir(),
    fallback = function(...) stop("the index path must handle a tool-free transcript")
  )
  messages <- reader("t", sid, normalizePath(project))
  texts <- unlist(lapply(messages, function(m) vapply(m$content, function(p) p$text %||% "", "")))
  expect_true("TOOL_FREE_REPLY" %in% texts)
})

# ── Plan 207: the page that reopens a kept thread takes the live reply over ────
test_that("a reopened page receives the kept reply's live events (Plan 207)", {
  handler <- kept_handler()
  attach <- attr(handler, "attach_ui_owner"); detach <- attr(handler, "detach_ui_owner")
  set_active <- attr(handler, ".set_active_turn"); bind <- attr(handler, ".bind_turn_callback")
  expect_true(attach("t7", "page-a", list(on_chunk = function(...) NULL)))
  set_active("t7", "page-a")
  on_chunk <- bind("t7", "on_chunk"); on_done <- bind("t7", "on_done")
  on_tool_call <- bind("t7", "on_tool_call"); on_tool_result <- bind("t7", "on_tool_result")
  on_error <- bind("t7", "on_error"); is_cancelled <- bind("t7", "is_cancelled", function(...) TRUE)
  expect_true(detach("page-a", keep_active = TRUE))
  expect_null(on_chunk(text = "lost"))                       # nobody shows the thread yet

  seen <- list()
  record <- function(name) function(...) { seen[[length(seen) + 1L]] <<- list(name = name, args = list(...)); invisible(NULL) }
  expect_true(attach("t7", "page-b", list(
    on_chunk = record("chunk"), on_done = record("done"), on_error_fn = record("error"),
    on_tool_call = record("tool_call"), on_tool_result = record("tool_result")
  ), history_only = TRUE))
  on_chunk(text = "live")
  on_tool_call(tool_call_id = "tc1", tool_name = "Bash", arguments = list())
  on_tool_result(tool_call_id = "tc1", result = "ok")
  expect_false(is_cancelled())                               # taking over never cancels
  on_done(suggestions = list())
  expect_identical(vapply(seen, `[[`, "", "name"), c("chunk", "tool_call", "tool_result", "done"))
  expect_identical(seen[[1L]]$args$text, "live")
  on_error("boom")                                           # on_error falls back to on_error_fn
  expect_identical(seen[[5L]]$name, "error")
})

test_that("forwarding follows the page: a reload pauses it, the next page resumes it", {
  handler <- kept_handler()
  attach <- attr(handler, "attach_ui_owner"); detach <- attr(handler, "detach_ui_owner")
  set_active <- attr(handler, ".set_active_turn"); bind <- attr(handler, ".bind_turn_callback")
  expect_true(attach("t8", "page-a", list(on_chunk = function(...) NULL)))
  set_active("t8", "page-a")
  on_chunk <- bind("t8", "on_chunk"); is_cancelled <- bind("t8", "is_cancelled", function(...) TRUE)
  expect_true(detach("page-a", keep_active = TRUE))
  got_b <- character(); got_c <- character()
  expect_true(attach("t8", "page-b", list(on_chunk = function(text) got_b <<- c(got_b, text)), history_only = TRUE))
  on_chunk(text = "1")
  expect_true(detach("page-b", keep_active = TRUE))           # page-b reloads
  on_chunk(text = "2")                                        # nobody: dropped
  expect_false(is_cancelled())
  expect_true(attr(handler, "thread_running")("t8"))
  expect_true(attach("t8", "page-c", list(on_chunk = function(text) got_c <<- c(got_c, text)), history_only = TRUE))
  on_chunk(text = "3")
  expect_identical(got_b, "1"); expect_identical(got_c, "3")
})

test_that("opening the history of a kept thread announces the background reply (Plan 207)", {
  running <- new.env(); running$t <- TRUE
  handler <- function(...) NULL
  attr(handler, "attach_ui_owner") <- function(thread_id, ui_owner, callbacks, ...) {
    running$callbacks <- callbacks; TRUE
  }
  attr(handler, "thread_running") <- function(thread_id) isTRUE(running$t)
  loader <- function(session_id, thread_id, send_thread, ...) send_thread(list())
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = handler, on_session_load = loader)
  }, {
    sent <- list()
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input = list(type = "load_session", sessionId = "s", threadId = "kept-t",
                                        requestId = "r1"))
    session$flushReact(); later::run_now(0.02)
    types <- vapply(sent, `[[`, "", "type")
    expect_true(all(c("chat_input:load-thread", "chat_input:background-run") %in% types))
    expect_lt(which(types == "chat_input:load-thread")[1L], which(types == "chat_input:background-run")[1L])
    frame <- sent[[which(types == "chat_input:background-run")[1L]]]$message
    expect_identical(frame$threadId, "kept-t"); expect_true(isTRUE(frame$running))
    # The kept reply's end reaches this page although it never started a run here.
    sent <- list()
    running$callbacks$on_done(list())
    running$callbacks$on_chunk("tail")
    types <- vapply(sent, `[[`, "", "type")
    expect_true("chat_input:done" %in% types)
    expect_true("chat_input:chunk" %in% types)
    done <- sent[[which(types == "chat_input:done")[1L]]]$message
    expect_identical(done$threadId, "kept-t"); expect_null(done$runId)

    running$t <- FALSE; sent <- list()
    session$setInputs(chat_input = list(type = "load_session", sessionId = "s", threadId = "idle-t",
                                        requestId = "r2"))
    session$flushReact(); later::run_now(0.02)
    expect_false("chat_input:background-run" %in% vapply(sent, `[[`, "", "type"))
  })
})

test_that("history opened during a CLI-initiated turn is not marked interrupted and shows it running", {
  handler <- function(...) NULL
  attr(handler, "attach_ui_owner") <- function(...) TRUE
  attr(handler, "thread_running") <- function(thread_id) FALSE
  attr(handler, "thread_background_turn") <- function(thread_id) identical(thread_id, "cli-t")
  history <- list(
    list(id = "h-u1", role = "user", content = list(list(type = "text", text = "q"))),
    list(id = "h-a1", role = "assistant",
         content = list(list(type = "tool-call", toolCallId = "c1", toolName = "Bash")),
         metadata = list(custom = list(endedAt = "2026-12-16T18:16:10Z")))
  )
  loader <- function(session_id, thread_id, send_thread, ...) send_thread(history)
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = handler, on_session_load = loader)
  }, {
    sent <- list()
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    load_thread <- function(thread_id, request_id) {
      sent <<- list()
      session$setInputs(chat_input = list(type = "load_session", sessionId = "s",
                                          threadId = thread_id, requestId = request_id))
      session$flushReact(); later::run_now(0.02)
      types <- vapply(sent, `[[`, "", "type")
      run_frames <- which(types == "chat_input:background-run")
      if (identical(thread_id, "cli-t")) {
        # 0.5.9.9009: the page shows the CLI's own turn as running (with Stop),
        # after the history it reads.
        expect_length(run_frames, 1L)
        expect_lt(which(types == "chat_input:load-thread")[1L], run_frames[[1L]])
        frame <- sent[[run_frames[[1L]]]]$message
        expect_identical(frame$threadId, "cli-t")
        expect_true(isTRUE(frame$running))
        expect_identical(frame$source, "cli")
      } else {
        expect_length(run_frames, 0L)
      }
      msgs <- sent[[which(types == "chat_input:load-thread")[1L]]]$message$messages
      msgs[[length(msgs)]]$metadata$custom
    }
    custom <- load_thread("cli-t", "r1")
    expect_true(isTRUE(custom$stillRunning))
    expect_null(custom$endedAt)
    custom <- load_thread("other-t", "r2")
    expect_null(custom$stillRunning)
    expect_identical(custom$endedAt, "2026-12-16T18:16:10Z")
  })
})


test_that("the handler's CLI-turn signal reaches the page as background-run", {
  captured <- NULL
  handler <- function(message, thread_id, on_background_run = NULL, on_done, ...) {
    captured <<- on_background_run
    on_done()
    invisible(NULL)
  }
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = handler)
  }, {
    sent <- list()
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input = list(text = "hi", threadId = "t1", runId = "run-1", ts = 1))
    session$flushReact(); later::run_now(0.05)
    expect_true(is.function(captured))
    sent <- list()
    captured(TRUE); captured(FALSE)
    frames <- Filter(function(x) identical(x$type, "chat_input:background-run"), sent)
    expect_length(frames, 2L)
    expect_identical(frames[[1L]]$message, list(threadId = "t1", running = TRUE, source = "cli"))
    expect_identical(frames[[2L]]$message, list(threadId = "t1", running = FALSE, source = "cli"))
  })
})

test_that("Stop with no foreground run reaches the handler for a CLI turn", {
  stopped <- character(0)
  handler <- function(...) NULL
  attr(handler, "cancel_kept_turn") <- function(thread_id) {
    stopped <<- c(stopped, thread_id)
    TRUE
  }
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = handler)
  }, {
    session$flushReact()
    session$setInputs(chat_input_cancel = list(threadId = "cli-t", runId = "run-page-1", ts = 1))
    session$flushReact()
    expect_identical(stopped, "cli-t")
  })
})

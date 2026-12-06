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

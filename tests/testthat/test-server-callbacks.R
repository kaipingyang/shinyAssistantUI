# .new_run_callbacks() (R/server-callbacks.R, 0.5.9.9031): the per-run callbacks
# moved out of assistantUIServer(). A small ctx with a recording session.

fake_callback_ctx <- function(threshold = 10) {
  log <- new.env()
  log$sent <- list()
  log$states <- list()
  log$diag <- list()
  session <- list(sendCustomMessage = function(type, message) {
    log$sent[[length(log$sent) + 1L]] <- list(type = type, message = message)
  })
  ctx <- list2env(list(
    session = session,
    input_id = "chat_input",
    handler = function(...) NULL,
    working_dir = NULL,
    on_edits = NULL,
    on_open_file = NULL,
    send_run_state = function(thread_id, run_id, phase, queue_position = NULL,
                              stage = NULL) {
      log$states[[length(log$states) + 1L]] <- c(phase, stage %||% "")
      invisible(TRUE)
    },
    refresh_git_branch = function(project = NULL) invisible(FALSE),
    forget_run_project = function(run_id) invisible(NULL),
    diagnostics_emit = function(event, metrics = list(), thread_id = NULL,
                                run_id = NULL, ...) {
      log$diag[[length(log$diag) + 1L]] <- list(event = event, metrics = metrics)
      invisible(TRUE)
    },
    diagnostics_owned = TRUE,
    diagnostics_service = NULL,
    diagnostics_writer = NULL,
    normalize_continuation_kind = function(value) NULL,
    prepare_lazy_history_results = function(messages, thread_id) messages,
    lazy_tool_results = NULL,
    lazy_tool_full = NULL,
    lazy_full_threshold = threshold,
    tool_delta_bytes = new.env(parent = emptyenv()),
    tool_result_annotations = new.env(parent = emptyenv()),
    tool_result_key = function(thread_id, tool_call_id) paste0(thread_id, "\u001f", tool_call_id),
    a2ui_transport = NULL,
    active_run_ids = new.env(parent = emptyenv()),
    is_finalized = function() FALSE
  ), parent = emptyenv())
  list(ctx = ctx, log = log)
}

test_that(".new_run_callbacks sends literal messages with the thread id", {
  f <- fake_callback_ctx()
  cbs <- .new_run_callbacks(f$ctx, "t1", "r1", NULL, 0)
  cbs$on_chunk("hello")
  cbs$on_thinking("hmm")
  types <- vapply(f$log$sent, `[[`, "", "type")
  expect_identical(types, c("chat_input:chunk", "chat_input:thinking"))
  expect_identical(f$log$sent[[1]]$message, list(text = "hello", threadId = "t1"))
  expect_identical(f$log$states[[1]], c("running", "streaming"))
})

test_that(".new_run_callbacks settles a run once", {
  f <- fake_callback_ctx()
  cbs <- .new_run_callbacks(f$ctx, "t1", "r1", NULL, 0)
  cbs$on_done(list())
  cbs$on_done(list())
  cbs$on_error_fn("late")
  types <- vapply(f$log$sent, `[[`, "", "type")
  expect_identical(types, "chat_input:done")
  expect_identical(f$log$sent[[1]]$message$runId, "r1")
  expect_identical(f$log$states[[1]][[1]], "complete")
  # Settled: later activity does not reopen the run state.
  n_states <- length(f$log$states)
  cbs$on_chunk("after")
  expect_length(f$log$states, n_states)
})

test_that(".new_run_callbacks fills queuedMs and stops tool deltas at the threshold", {
  f <- fake_callback_ctx(threshold = 10)
  cbs <- .new_run_callbacks(f$ctx, "t1", "r1", NULL, queued_ms = 42)
  cbs$on_diagnostics("send_timing", list(queuedMs = 0, sendingMs = 1))
  expect_identical(f$log$diag[[1]]$metrics$queuedMs, 42)
  cbs$on_tool_call_delta("tc", "0123456789AB")
  cbs$on_tool_call_delta("tc", "more")
  deltas <- Filter(function(x) identical(x$type, "chat_input:tool-call-delta"), f$log$sent)
  expect_length(deltas, 1L)
})

test_that(".new_run_callbacks closures keep the ctx, not a server frame", {
  f <- fake_callback_ctx()
  cbs <- .new_run_callbacks(f$ctx, "t1", "r1", NULL, 0)
  frame <- environment(cbs$on_chunk)
  expect_identical(parent.env(frame), asNamespace("shinyAssistantUI"))
  expect_identical(get("ctx", envir = frame), f$ctx)
  # Per-run values stay arguments; the ctx holds no run state.
  expect_false(any(c("thread_id", "run_id", "settled") %in% ls(f$ctx)))
})

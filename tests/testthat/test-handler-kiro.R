skip_if_not_installed("processx")
skip_if_not_installed("later")
skip_if_not_installed("promises")
skip_if_not_installed("coro")

kiro_peer_script <- function() {
  path <- test_path("fixtures", "fake_kiro_peer.R")
  skip_if_not(file.exists(path))
  normalizePath(path)
}

kiro_pump_until <- function(condition, seconds = 10) {
  deadline <- Sys.time() + seconds
  while (!isTRUE(condition()) && Sys.time() < deadline) later::run_now(0.01)
  isTRUE(condition())
}

new_test_kiro_handler <- function(approval = TRUE, client_factory = shinyAssistantUI:::.acp_client,
                                  envir = parent.frame()) {
  handler <- make_kiro_handler(
    command = file.path(R.home("bin"), "Rscript"),
    args = c("--vanilla", kiro_peer_script()),
    cwd = tempdir(),
    env = c(R_LIBS = paste(.libPaths(), collapse = ":")),
    approval = approval,
    client_factory = client_factory
  )
  withr::defer(attr(handler, "teardown")(), envir = envir)
  handler
}

start_kiro_turn <- function(handler, message, thread_id = paste0("thread-", message),
                            wait_for_approval = function(id) {
                              promises::promise_resolve(list(approved = TRUE))
                            }) {
  state <- new.env(parent = emptyenv())
  state$chunks <- character()
  state$chunk_times <- numeric()
  state$thinking <- character()
  state$tool_calls <- list()
  state$tool_results <- list()
  state$done <- FALSE
  state$error <- NULL
  state$settled <- FALSE
  state$cancel <- NULL
  promise <- handler(
    message = message,
    thread_id = thread_id,
    attachments = list(),
    on_chunk = function(text) {
      state$chunks <- c(state$chunks, text)
      state$chunk_times <- c(state$chunk_times, as.numeric(Sys.time()))
    },
    on_done = function(...) {
      state$done <- TRUE
      state$done_at <- as.numeric(Sys.time())
    },
    on_error = function(message) {
      state$error <- message
    },
    on_tool_call = function(tool_call_id, tool_name, args, annotations) {
      state$tool_calls[[length(state$tool_calls) + 1L]] <- list(
        id = tool_call_id, name = tool_name, args = args, annotations = annotations
      )
    },
    on_tool_result = function(tool_call_id, result, is_error) {
      state$tool_results[[length(state$tool_results) + 1L]] <- list(
        id = tool_call_id, result = result, is_error = is_error
      )
    },
    on_thinking = function(text) state$thinking <- c(state$thinking, text),
    is_cancelled = function() FALSE,
    wait_for_approval = wait_for_approval,
    register_cancel = function(fn) state$cancel <- fn
  )
  promises::then(
    promise,
    function(value) state$settled <- TRUE,
    function(error) {
      state$promise_error <- error
      state$settled <- TRUE
    }
  )
  state
}

wait_kiro_turn <- function(state, seconds = 10) {
  expect_true(kiro_pump_until(function() isTRUE(state$settled), seconds))
  expect_null(state$promise_error)
  state
}

test_that("make_kiro_handler exposes the widget handler lifecycle contract", {
  handler <- new_test_kiro_handler()
  expect_true(all(c(
    "message", "thread_id", "attachments", "on_chunk", "on_done", "on_error",
    "on_tool_call", "on_tool_result", "on_thinking", "is_cancelled",
    "wait_for_approval", "register_cancel"
  ) %in% names(formals(handler))))
  expect_true(is.function(attr(handler, "teardown")))
  expect_true(isTRUE(attr(handler, "supports_concurrent_threads")))
})

test_that("text and thinking stream immediately instead of waiting for turn end", {
  handler <- new_test_kiro_handler()
  state <- wait_kiro_turn(start_kiro_turn(handler, "stream"))
  expect_true(state$done)
  expect_identical(state$thinking, "thinking now")
  expect_length(state$chunks, 5L)

  emitted <- as.numeric(sub("^\\[c[0-9]+@([0-9.]+)\\]$", "\\1", state$chunks))
  lag <- state$chunk_times - emitted
  expect_lt(stats::median(lag), 0.2)
  expect_gte(state$done_at - state$chunk_times[[1L]], 0.6)
  expect_gt(diff(range(state$chunk_times)), 0.6)
})

test_that("tool calls and completed results map to widget callbacks", {
  handler <- new_test_kiro_handler()
  state <- wait_kiro_turn(start_kiro_turn(handler, "tool"))
  expect_true(state$done)
  expect_length(state$tool_calls, 1L)
  expect_identical(state$tool_calls[[1L]]$name, "Read file")
  expect_identical(state$tool_calls[[1L]]$args$path, "fixture.txt")
  expect_length(state$tool_results, 1L)
  expect_identical(state$tool_results[[1L]]$result, "fixture output")
  expect_false(state$tool_results[[1L]]$is_error)
})

test_that("permission requests select allow-once or reject-once without duplicate cards", {
  run_decision <- function(approved) {
    handler <- new_test_kiro_handler()
    wait_kiro_turn(start_kiro_turn(
      handler,
      if (approved) "approve" else "deny",
      wait_for_approval = function(id) promises::promise_resolve(list(approved = approved))
    ))
  }

  approved <- run_decision(TRUE)
  # One card (same id): announced without approval, then updated in place when
  # the permission request arrives.
  expect_length(unique(vapply(approved$tool_calls, `[[`, "", "id")), 1L)
  expect_false(isTRUE(approved$tool_calls[[1L]]$annotations$requiresApproval))
  expect_true(isTRUE(approved$tool_calls[[length(approved$tool_calls)]]$annotations$requiresApproval))
  expect_match(approved$tool_results[[1L]]$result, "permission:allow-once", fixed = TRUE)
  expect_false(approved$tool_results[[1L]]$is_error)

  denied <- run_decision(FALSE)
  expect_length(unique(vapply(denied$tool_calls, `[[`, "", "id")), 1L)
  expect_match(denied$tool_results[[1L]]$result, "permission:reject-once", fixed = TRUE)
  expect_true(denied$tool_results[[1L]]$is_error)

  fallback_handler <- new_test_kiro_handler()
  fallback <- wait_kiro_turn(start_kiro_turn(fallback_handler, "permission-only"))
  expect_length(fallback$tool_calls, 1L)
  expect_identical(fallback$tool_calls[[1L]]$name, "Run command")
  expect_true(isTRUE(fallback$tool_calls[[1L]]$annotations$requiresApproval))
})

test_that("approval FALSE auto-allows while a missing approval callback denies", {
  called <- FALSE
  automatic <- new_test_kiro_handler(approval = FALSE)
  auto <- wait_kiro_turn(start_kiro_turn(
    automatic, "auto-allow",
    wait_for_approval = function(id) {
      called <<- TRUE
      promises::promise_resolve(list(approved = FALSE))
    }
  ))
  expect_false(called)
  expect_match(auto$tool_results[[1L]]$result, "permission:allow-once", fixed = TRUE)

  guarded <- new_test_kiro_handler(approval = TRUE)
  missing <- wait_kiro_turn(start_kiro_turn(
    guarded, "missing-approval", wait_for_approval = NULL
  ))
  expect_match(missing$tool_results[[1L]]$result, "permission:reject-once", fixed = TRUE)
  expect_true(missing$tool_results[[1L]]$is_error)
})

test_that("Stop cancels an active stream and still completes the turn", {
  handler <- new_test_kiro_handler()
  state <- start_kiro_turn(handler, "long")
  expect_true(kiro_pump_until(function() length(state$chunks) >= 3L))
  expect_true(is.function(state$cancel))
  state$cancel()
  wait_kiro_turn(state)
  expect_true(state$done)
  expect_lt(length(state$chunks), 100L)
})

test_that("Stop resolves a pending permission as cancelled", {
  handler <- new_test_kiro_handler()
  never <- function(id) promises::promise(function(resolve, reject) NULL)
  state <- start_kiro_turn(handler, "permission-stop", wait_for_approval = never)
  # The permission is pending once a card asks for approval.
  expect_true(kiro_pump_until(function() any(vapply(state$tool_calls, function(call) {
    isTRUE(call$annotations$requiresApproval)
  }, logical(1)))))
  state$cancel()
  wait_kiro_turn(state)
  expect_true(state$done)
})

test_that("concurrent threads route updates only by ACP session id", {
  handler <- new_test_kiro_handler()
  first <- start_kiro_turn(handler, "alpha", thread_id = "thread-a")
  second <- start_kiro_turn(handler, "beta", thread_id = "thread-b")
  wait_kiro_turn(first)
  wait_kiro_turn(second)
  expect_true(all(startsWith(first$chunks, "alpha-")))
  expect_true(all(startsWith(second$chunks, "beta-")))
  expect_length(first$chunks, 3L)
  expect_length(second$chunks, 3L)
})

test_that("one lazy process is shared and each thread reuses its ACP session", {
  factory_calls <- 0L
  counting_factory <- function(...) {
    factory_calls <<- factory_calls + 1L
    shinyAssistantUI:::.acp_client(...)
  }
  handler <- new_test_kiro_handler(client_factory = counting_factory)
  first <- wait_kiro_turn(start_kiro_turn(handler, "session-id", thread_id = "same"))
  second <- wait_kiro_turn(start_kiro_turn(handler, "session-id", thread_id = "same"))
  other <- wait_kiro_turn(start_kiro_turn(handler, "session-id", thread_id = "other"))
  expect_identical(factory_calls, 1L)
  expect_identical(first$chunks, second$chunks)
  expect_false(identical(first$chunks, other$chunks))
})

test_that("peer exit during a turn surfaces on_error", {
  handler <- new_test_kiro_handler()
  state <- wait_kiro_turn(start_kiro_turn(handler, "exit"))
  expect_false(state$done)
  expect_match(state$error, "exited|not running", ignore.case = TRUE)
})

test_that("Kiro extension notifications are ignored safely", {
  handler <- new_test_kiro_handler()
  state <- wait_kiro_turn(start_kiro_turn(handler, "ignore"))
  expect_true(state$done)
  expect_identical(state$chunks, "extensions ignored")
  expect_null(state$error)
})

test_that("teardown closes the single child process", {
  pid <- NULL
  capture_factory <- function(...) {
    client <- shinyAssistantUI:::.acp_client(...)
    pid <<- client$pid()
    client
  }
  handler <- new_test_kiro_handler(client_factory = capture_factory)
  state <- wait_kiro_turn(start_kiro_turn(handler, "alpha"))
  expect_true(state$done)
  expect_true(is.numeric(pid) && length(pid) == 1L)
  expect_true(isTRUE(tryCatch(tools::pskill(pid, 0L), error = function(e) FALSE)))
  attr(handler, "teardown")()
  expect_true(kiro_pump_until(function() {
    !isTRUE(tryCatch(tools::pskill(pid, 0L), error = function(e) FALSE))
  }, 5))
})

# ---- Plan 174: deterministic in-memory ACP client (no child process) --------

kiro_memory_client <- function() {
  peer <- new.env(parent = emptyenv())
  peer$prompts <- list()
  peer$notified <- list()
  factory <- function(on_notification, on_request, ...) {
    peer$notify_update <- function(session_id, update) {
      on_notification("session/update", list(sessionId = session_id, update = update))
    }
    peer$ask <- function(session_id, tool_call) {
      on_request("session/request_permission", list(
        sessionId = session_id, toolCall = tool_call,
        options = list(list(optionId = "allow-once", kind = "allow_once"),
                       list(optionId = "reject-once", kind = "reject_once"))
      ))
    }
    sessions <- 0L
    list(
      request = function(method, params = NULL, on_response = NULL) {
        if (identical(method, "initialize")) return(promises::promise_resolve(list()))
        if (identical(method, "session/new")) {
          sessions <<- sessions + 1L
          return(promises::promise_resolve(list(sessionId = paste0("mem-", sessions))))
        }
        promises::promise(function(resolve, reject) {
          peer$prompts[[params$sessionId]] <- function(stop_reason = "end_turn") {
            message <- list(id = 1L, result = list(stopReason = stop_reason))
            if (is.function(on_response)) on_response(message)
            resolve(message$result)
          }
        })
      },
      notify = function(method, params = NULL) {
        peer$notified[[length(peer$notified) + 1L]] <- list(method = method, params = params)
        invisible(TRUE)
      },
      close = function() invisible(TRUE)
    )
  }
  list(peer = peer, factory = factory)
}

kiro_memory_turn <- function(mem, message = "hi", thread_id = "t1",
                             wait_for_approval = function(id) promises::promise_resolve(list(approved = TRUE)),
                             envir = parent.frame()) {
  handler <- make_kiro_handler(command = "unused", client_factory = mem$factory)
  withr::defer(attr(handler, "teardown")(), envir = envir)
  state <- start_kiro_turn(handler, message, thread_id, wait_for_approval = wait_for_approval)
  expect_true(kiro_pump_until(function() length(mem$peer$prompts) >= 1L, 5))
  state
}

test_that("updates after the prompt response never reach the finished turn (KIRO-LATE-UPDATE)", {
  mem <- kiro_memory_client()
  state <- kiro_memory_turn(mem)
  mem$peer$notify_update("mem-1", list(sessionUpdate = "agent_message_chunk",
                                       content = list(type = "text", text = "answer")))
  # Response and a late update in the same synchronous dispatch sequence.
  mem$peer$prompts[["mem-1"]]()
  mem$peer$notify_update("mem-1", list(sessionUpdate = "agent_message_chunk",
                                       content = list(type = "text", text = "late")))
  mem$peer$notify_update("mem-1", list(sessionUpdate = "tool_call", toolCallId = "late-tool",
                                       title = "Late", status = "in_progress"))
  wait_kiro_turn(state, 5)
  expect_identical(state$chunks, "answer")
  expect_length(state$tool_calls, 0L)
  expect_true(state$done)
})

test_that("Stop gives every open tool card one Interrupted result before done (KIRO-STOP-CARD)", {
  mem <- kiro_memory_client()
  state <- kiro_memory_turn(mem, "long")
  for (id in c("run-a", "run-b", "run-c")) {
    mem$peer$notify_update("mem-1", list(sessionUpdate = "tool_call", toolCallId = id,
                                         title = id, status = "in_progress"))
  }
  mem$peer$notify_update("mem-1", list(sessionUpdate = "tool_call_update", toolCallId = "run-b",
                                       status = "completed",
                                       content = list(list(content = list(type = "text", text = "ok")))))
  state$cancel()
  expect_identical(mem$peer$notified[[1L]]$method, "session/cancel")
  mem$peer$prompts[["mem-1"]]("cancelled")
  wait_kiro_turn(state, 5)
  results <- state$tool_results
  ids <- vapply(results, `[[`, "", "id")
  expect_identical(sort(ids), c("run-a", "run-b", "run-c"))
  interrupted <- Filter(function(r) identical(r$result, "Interrupted"), results)
  expect_identical(sort(vapply(interrupted, `[[`, "", "id")), c("run-a", "run-c"))
  expect_true(all(vapply(interrupted, `[[`, TRUE, "is_error")))
  expect_true(state$done)
})

test_that("a normal end_turn does not invent results for cards", {
  mem <- kiro_memory_client()
  state <- kiro_memory_turn(mem)
  mem$peer$notify_update("mem-1", list(sessionUpdate = "tool_call", toolCallId = "bg",
                                       title = "Background", status = "in_progress"))
  mem$peer$prompts[["mem-1"]]()
  wait_kiro_turn(state, 5)
  expect_length(state$tool_results, 0L)
})

test_that("Stop settles only this turn's pending permission and expires its approval", {
  mem <- kiro_memory_client()
  expired <- character()
  never <- function(id) {
    p <- promises::promise(function(resolve, reject) NULL)
    attr(p, "cancel") <- function() { expired <<- c(expired, id); invisible(TRUE) }
    p
  }
  handler <- make_kiro_handler(command = "unused", client_factory = mem$factory)
  withr::defer(attr(handler, "teardown")())
  stopped <- start_kiro_turn(handler, "a", "thread-a", wait_for_approval = never)
  other <- start_kiro_turn(handler, "b", "thread-b", wait_for_approval = never)
  expect_true(kiro_pump_until(function() length(mem$peer$prompts) == 2L, 5))
  answers <- list()
  for (sid in c("mem-1", "mem-2")) local({
    s <- sid
    promises::then(mem$peer$ask(s, list(toolCallId = paste0("perm-", s), title = "Run",
                                         rawInput = list(command = "x"))),
                   function(value) answers[[s]] <<- value$outcome$outcome)
  })
  stopped$cancel()
  expect_true(kiro_pump_until(function() length(answers) >= 1L, 5))
  expect_length(answers, 1L)
  expect_identical(answers[[1L]], "cancelled")
  stopped_sid <- names(answers)[[1L]]
  expect_identical(expired, paste0("perm-", stopped_sid))
  mem$peer$prompts[[stopped_sid]]("cancelled")
  wait_kiro_turn(stopped, 5)
  expect_identical(vapply(stopped$tool_results, `[[`, "", "result"), "Interrupted")
  expect_false(other$settled)
  expect_length(other$tool_results, 0L)
})

test_that("permission args update the same card without overwriting known keys (KIRO-PERM-ARGS)", {
  mem <- kiro_memory_client()
  state <- kiro_memory_turn(mem)
  mem$peer$notify_update("mem-1", list(sessionUpdate = "tool_call", toolCallId = "late-args",
                                       title = "Run command", status = "pending"))
  expect_length(state$tool_calls, 1L)
  expect_length(state$tool_calls[[1L]]$args, 0L)
  mem$peer$ask("mem-1", list(toolCallId = "late-args",
                             rawInput = list(command = "printf full", cwd = "/tmp")))
  expect_length(state$tool_calls, 2L)
  card <- state$tool_calls[[2L]]
  expect_identical(card$id, "late-args")
  expect_identical(card$name, "Run command")
  expect_identical(card$args, list(command = "printf full", cwd = "/tmp"))
  expect_true(isTRUE(card$annotations$requiresApproval))

  # A later partial snapshot neither overwrites nor re-emits.
  mem$peer$ask("mem-1", list(toolCallId = "late-args", rawInput = list(command = "partial")))
  expect_length(state$tool_calls, 2L)
  mem$peer$prompts[["mem-1"]]()
  wait_kiro_turn(state, 5)
})

test_that("a pending tool_call asks for approval only when Kiro requests permission (KIRO-REAL-PENDING)", {
  # Real kiro-cli 3.7.1 announces calls as "pending" that it never asks about
  # (a trusted read that then fails, tool loading). Marking them for approval
  # showed buttons whose decision had no resolver yet; a click before the real
  # permission request was dropped and that request then waited forever.
  mem <- kiro_memory_client()
  asked <- character()
  state <- kiro_memory_turn(mem, wait_for_approval = function(id) {
    asked <<- c(asked, id)
    promises::promise_resolve(list(approved = TRUE))
  })
  mem$peer$notify_update("mem-1", list(sessionUpdate = "tool_call", toolCallId = "never-asked",
                                       title = "Read File", kind = "read", status = "pending",
                                       rawInput = list(path = "x/mcp.json")))
  mem$peer$notify_update("mem-1", list(sessionUpdate = "tool_call", toolCallId = "asked",
                                       title = "@r_session/run_r", kind = "other", status = "pending",
                                       rawInput = list(code = "1 + 1")))
  expect_length(state$tool_calls, 2L)
  expect_false(any(vapply(state$tool_calls, function(call) {
    isTRUE(call$annotations$requiresApproval)
  }, logical(1))))
  mem$peer$notify_update("mem-1", list(sessionUpdate = "tool_call_update", toolCallId = "never-asked",
                                       status = "failed", rawOutput = "ENOENT"))
  answer <- NULL
  promises::then(mem$peer$ask("mem-1", list(toolCallId = "asked", title = "@r_session/run_r",
                                            rawInput = list(code = "1 + 1"))),
                 function(value) answer <<- value$outcome)
  expect_true(kiro_pump_until(function() !is.null(answer), 5))
  expect_identical(asked, "asked")
  expect_identical(answer$optionId, "allow-once")
  last <- state$tool_calls[[length(state$tool_calls)]]
  expect_identical(last$id, "asked")
  expect_true(isTRUE(last$annotations$requiresApproval))
  expect_identical(sum(vapply(state$tool_calls, function(call) {
    isTRUE(call$annotations$requiresApproval)
  }, logical(1))), 1L)
  mem$peer$prompts[["mem-1"]]()
  wait_kiro_turn(state, 5)
  expect_true(state$done)
})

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

# --- OPT-015: pin the injected MCP tools so Kiro never defers them -----------

kiro_recording_client <- function() {
  log <- new.env(parent = emptyenv())
  log$requests <- list()
  log$spawned <- 0L
  factory <- function(on_notification = NULL, ...) {
    log$notify <- on_notification
    log$spawned <- log$spawned + 1L
    sessions <- 0L
    list(
      request = function(method, params = NULL, on_response = NULL) {
        log$requests[[length(log$requests) + 1L]] <- list(method = method, params = params)
        if (identical(method, "session/new")) {
          sessions <<- sessions + 1L
          return(promises::promise_resolve(list(sessionId = paste0("rec-", log$spawned, "-", sessions))))
        }
        if (identical(method, "session/prompt")) {
          if (is.function(on_response)) on_response(list(result = list(stopReason = "end_turn")))
          return(promises::promise_resolve(list(stopReason = "end_turn")))
        }
        promises::promise_resolve(list())
      },
      notify = function(method, params = NULL) invisible(TRUE),
      close = function() invisible(TRUE)
    )
  }
  list(log = log, factory = factory)
}

kiro_requests <- function(log, method) {
  Filter(function(r) identical(r$method, method), log$requests)
}

test_that("pin_tools sends neverDefer once per ACP process in initialize (OPT-015)", {
  rec <- kiro_recording_client()
  pins <- c("r_session::run_r", "ui::AskUserForm")
  handler <- make_kiro_handler(command = "unused", client_factory = rec$factory,
                               pin_tools = pins)
  withr::defer(attr(handler, "teardown")())
  a <- start_kiro_turn(handler, "first", "thread-a")
  wait_kiro_turn(a, 5)
  b <- start_kiro_turn(handler, "second", "thread-b")
  wait_kiro_turn(b, 5)
  loaded <- NULL
  promises::then(attr(handler, "load_session")("old-session", "thread-c", tempdir()),
                 function(value) loaded <<- TRUE)
  expect_true(kiro_pump_until(function() isTRUE(loaded), 5))

  inits <- kiro_requests(rec$log, "initialize")
  expect_length(inits, 1L)
  setting <- inits[[1L]]$params$clientCapabilities[["_meta"]]$kiro$settings$toolSearch
  expect_identical(setting$neverDefer, as.list(pins))
  expect_true(isTRUE(setting$enabled))
  # Still the standard ACP capabilities next to the Kiro metadata.
  expect_false(inits[[1L]]$params$clientCapabilities$terminal)
  # JSON shape: neverDefer is an array even for a single pin.
  json <- shinyAssistantUI:::.acp_json(inits[[1L]]$params)
  expect_match(json, '"neverDefer":["r_session::run_r","ui::AskUserForm"]', fixed = TRUE)

  # Without `steering`, nothing is added to session/new or session/load.
  for (r in c(kiro_requests(rec$log, "session/new"), kiro_requests(rec$log, "session/load"))) {
    expect_null(r$params[["_meta"]])
  }
  prompts <- kiro_requests(rec$log, "session/prompt")
  expect_identical(vapply(prompts, function(r) r$params$prompt[[1L]]$text, ""),
                   c("first", "second"))
})

test_that("a single pin is still a JSON array (OPT-015)", {
  rec <- kiro_recording_client()
  handler <- make_kiro_handler(command = "unused", client_factory = rec$factory,
                               pin_tools = "r_session::run_r")
  withr::defer(attr(handler, "teardown")())
  state <- start_kiro_turn(handler, "one", "thread-one")
  wait_kiro_turn(state, 5)
  json <- shinyAssistantUI:::.acp_json(kiro_requests(rec$log, "initialize")[[1L]]$params)
  expect_match(json, '"neverDefer":["r_session::run_r"]', fixed = TRUE)
})

test_that("without pin_tools initialize carries no Kiro settings (OPT-015)", {
  rec <- kiro_recording_client()
  handler <- make_kiro_handler(command = "unused", client_factory = rec$factory)
  withr::defer(attr(handler, "teardown")())
  state <- start_kiro_turn(handler, "plain", "thread-plain")
  wait_kiro_turn(state, 5)
  init <- kiro_requests(rec$log, "initialize")[[1L]]
  expect_null(init$params$clientCapabilities[["_meta"]])
})

test_that("pin_tools is validated (OPT-015)", {
  expect_error(make_kiro_handler(pin_tools = 1), "pin_tools")
  expect_error(make_kiro_handler(pin_tools = c("run_r")), "server::tool")
  expect_error(make_kiro_handler(pin_tools = NA_character_), "pin_tools")
})

test_that("a re-created handler pins again on its own process (OPT-015)", {
  rec <- kiro_recording_client()
  first <- make_kiro_handler(command = "unused", client_factory = rec$factory,
                             pin_tools = "r_session::run_r")
  state <- start_kiro_turn(first, "one", "thread-x")
  wait_kiro_turn(state, 5)
  attr(first, "teardown")()
  second <- make_kiro_handler(command = "unused", client_factory = rec$factory,
                              pin_tools = "r_session::run_r")
  withr::defer(attr(second, "teardown")())
  state <- start_kiro_turn(second, "two", "thread-x")
  wait_kiro_turn(state, 5)
  inits <- kiro_requests(rec$log, "initialize")
  expect_length(inits, 2L)
  expect_identical(rec$log$spawned, 2L)
  for (init in inits) {
    expect_identical(init$params$clientCapabilities[["_meta"]]$kiro$settings$toolSearch$neverDefer,
                     list("r_session::run_r"))
  }
})

test_that("the fake Kiro peer process receives the pins once (OPT-015)", {
  handler <- make_kiro_handler(
    command = file.path(R.home("bin"), "Rscript"),
    args = c("--vanilla", kiro_peer_script()),
    cwd = tempdir(),
    env = c(R_LIBS = paste(.libPaths(), collapse = ":")),
    pin_tools = c("r_session::run_r", "ui::AskUserForm")
  )
  withr::defer(attr(handler, "teardown")())
  a <- start_kiro_turn(handler, "pinned-tools", "thread-p1")
  wait_kiro_turn(a, 10)
  b <- start_kiro_turn(handler, "pinned-tools", "thread-p2")
  wait_kiro_turn(b, 10)
  expect_identical(paste(a$chunks, collapse = ""), "init=1 pins=r_session::run_r,ui::AskUserForm")
  expect_identical(paste(b$chunks, collapse = ""), "init=1 pins=r_session::run_r,ui::AskUserForm")
})

test_that("steering is a per-session Kiro steering doc, never prompt text (OPT-015)", {
  rec <- kiro_recording_client()
  handler <- make_kiro_handler(
    command = "unused", client_factory = rec$factory,
    steering = function(thread_id) paste("Use run_r for", thread_id)
  )
  withr::defer(attr(handler, "teardown")())
  a <- start_kiro_turn(handler, "first", "thread-a")
  wait_kiro_turn(a, 5)
  again <- start_kiro_turn(handler, "again", "thread-a")
  wait_kiro_turn(again, 5)
  loaded <- NULL
  promises::then(attr(handler, "load_session")("old-session", "thread-c", tempdir()),
                 function(value) loaded <<- TRUE)
  expect_true(kiro_pump_until(function() isTRUE(loaded), 5))

  news <- kiro_requests(rec$log, "session/new")
  expect_length(news, 1L)   # one session per thread: the doc is sent once
  doc <- news[[1L]]$params[["_meta"]]$kiro$steering
  expect_length(doc, 1L)
  expect_identical(doc[[1L]]$name, "shinyassistantui-tools")
  expect_identical(doc[[1L]]$inclusion, "always")
  expect_identical(doc[[1L]]$content, "Use run_r for thread-a")
  loads <- kiro_requests(rec$log, "session/load")
  expect_identical(loads[[1L]]$params[["_meta"]]$kiro$steering[[1L]]$content,
                   "Use run_r for thread-c")
  # The user's text goes to Kiro unchanged (no preamble in prompts or history).
  prompts <- kiro_requests(rec$log, "session/prompt")
  expect_identical(vapply(prompts, function(r) r$params$prompt[[1L]]$text, ""),
                   c("first", "again"))
  json <- shinyAssistantUI:::.acp_json(news[[1L]]$params)
  expect_match(json, '"steering":[{', fixed = TRUE)
})

test_that("empty or NULL steering adds no metadata; bad steering is rejected (OPT-015)", {
  rec <- kiro_recording_client()
  handler <- make_kiro_handler(command = "unused", client_factory = rec$factory,
                               steering = function(thread_id) "")
  withr::defer(attr(handler, "teardown")())
  state <- start_kiro_turn(handler, "x", "thread-empty")
  wait_kiro_turn(state, 5)
  expect_null(kiro_requests(rec$log, "session/new")[[1L]]$params[["_meta"]])
  expect_error(make_kiro_handler(steering = 1), "steering")
  expect_error(make_kiro_handler(steering = c("a", "b")), "steering")
})

kiro_wait_servers <- list(list(name = "r_session", command = "Rscript", args = list(), env = list()),
                          list(name = "ui", command = "Rscript", args = list(), env = list()))

test_that("the first turn waits for injected MCP servers to initialize (OPT-015)", {
  rec <- kiro_recording_client()
  handler <- make_kiro_handler(command = "unused", client_factory = rec$factory,
                               mcp_servers = kiro_wait_servers, mcp_ready_timeout = 30)
  withr::defer(attr(handler, "teardown")())
  state <- start_kiro_turn(handler, "first", "thread-w")
  expect_true(kiro_pump_until(function() length(kiro_requests(rec$log, "session/new")) == 1L, 5))
  # Another server of the user (not injected) does not count; ours are pending.
  rec$log$notify("_kiro.dev/mcp/server_initialized", list(sessionId = "rec-1-1", serverName = "codegraph"))
  rec$log$notify("_kiro.dev/mcp/server_initialized", list(sessionId = "rec-1-1", serverName = "r_session"))
  for (i in 1:30) later::run_now(0.01)
  expect_length(kiro_requests(rec$log, "session/prompt"), 0L)
  # A notification for another session does not count either.
  rec$log$notify("_kiro.dev/mcp/server_initialized", list(sessionId = "other", serverName = "ui"))
  for (i in 1:30) later::run_now(0.01)
  expect_length(kiro_requests(rec$log, "session/prompt"), 0L)
  rec$log$notify("_kiro.dev/mcp/server_initialized", list(sessionId = "rec-1-1", serverName = "ui"))
  wait_kiro_turn(state, 5)
  expect_true(state$done)
  expect_length(kiro_requests(rec$log, "session/prompt"), 1L)
  # Later turns of the session never wait again.
  again <- start_kiro_turn(handler, "again", "thread-w")
  wait_kiro_turn(again, 2)
  expect_true(again$done)
})

test_that("servers announced before session/new answers count (OPT-015)", {
  rec <- kiro_recording_client()
  handler <- make_kiro_handler(command = "unused", client_factory = rec$factory,
                               mcp_servers = kiro_wait_servers, mcp_ready_timeout = 30)
  withr::defer(attr(handler, "teardown")())
  # Real Kiro often reports server_initialized before the session/new response.
  state <- start_kiro_turn(handler, "early", "thread-e")
  rec$log$notify("_kiro.dev/mcp/server_initialized", list(sessionId = "rec-1-1", serverName = "r_session"))
  rec$log$notify("_kiro.dev/mcp/server_initialized", list(sessionId = "rec-1-1", serverName = "ui"))
  wait_kiro_turn(state, 5)
  expect_true(state$done)
  expect_length(kiro_requests(rec$log, "session/prompt"), 1L)
})

test_that("the wait is bounded: a server that never starts does not block (OPT-015)", {
  rec <- kiro_recording_client()
  handler <- make_kiro_handler(command = "unused", client_factory = rec$factory,
                               mcp_servers = kiro_wait_servers, mcp_ready_timeout = 0.3)
  withr::defer(attr(handler, "teardown")())
  started <- Sys.time()
  state <- start_kiro_turn(handler, "slow", "thread-slow")
  wait_kiro_turn(state, 5)
  expect_true(state$done)
  expect_gte(as.numeric(Sys.time() - started, units = "secs"), 0.25)
  expect_length(kiro_requests(rec$log, "session/prompt"), 1L)
})

test_that("Stop during the wait sends no prompt and ends the turn (OPT-015)", {
  rec <- kiro_recording_client()
  handler <- make_kiro_handler(command = "unused", client_factory = rec$factory,
                               mcp_servers = kiro_wait_servers, mcp_ready_timeout = 30)
  withr::defer(attr(handler, "teardown")())
  state <- start_kiro_turn(handler, "stopped", "thread-stop")
  expect_true(kiro_pump_until(function() is.function(state$cancel), 5))
  state$cancel()
  wait_kiro_turn(state, 5)
  expect_true(state$done)
  expect_length(kiro_requests(rec$log, "session/prompt"), 0L)
})

test_that("mcp_ready_timeout is validated (OPT-015)", {
  expect_error(make_kiro_handler(mcp_ready_timeout = -1), "mcp_ready_timeout")
  expect_error(make_kiro_handler(mcp_ready_timeout = NA_real_), "mcp_ready_timeout")
})

# ---- OPT-016: v2 MCP status, connect phase, prewarm, lazy history load ----------

kiro_hold_client <- function() {
  log <- new.env(parent = emptyenv())
  log$requests <- list()
  log$spawned <- 0L
  log$hold <- list()
  factory <- function(on_notification = NULL, ...) {
    log$notify <- on_notification
    log$spawned <- log$spawned + 1L
    list(
      request = function(method, params = NULL, on_response = NULL) {
        log$requests[[length(log$requests) + 1L]] <- list(method = method, params = params)
        if (identical(method, "session/new") && isTRUE(log$hold_new)) {
          return(promises::promise(function(resolve, reject) {
            log$hold[[length(log$hold) + 1L]] <- function() resolve(list(sessionId = "held-1"))
          }))
        }
        if (identical(method, "session/new")) {
          return(promises::promise_resolve(list(sessionId = paste0("new-", length(log$requests)))))
        }
        if (identical(method, "session/prompt")) {
          if (is.function(on_response)) on_response(list(result = list(stopReason = "end_turn")))
          return(promises::promise_resolve(list(stopReason = "end_turn")))
        }
        promises::promise_resolve(list())
      },
      notify = function(method, params = NULL) invisible(TRUE),
      close = function() invisible(TRUE)
    )
  }
  list(log = log, factory = factory)
}

start_kiro_turn_phases <- function(handler, message, thread_id, log) {
  events <- character()
  state <- new.env(parent = emptyenv())
  state$settled <- FALSE
  state$done <- FALSE
  state$cancel <- NULL
  mark <- function(what) state$events <- c(state$events, sprintf("%s@%d", what, length(log$requests)))
  state$events <- character()
  promise <- handler(
    message = message, thread_id = thread_id, attachments = list(),
    on_chunk = function(text) NULL, on_done = function(...) state$done <- TRUE,
    on_error = function(message) state$error <- message,
    on_tool_call = function(...) NULL, on_tool_result = function(...) NULL,
    is_cancelled = function() FALSE, register_cancel = function(fn) state$cancel <- fn,
    on_warming = function(active, resuming = FALSE) {
      mark(paste0("warming:", tolower(as.character(isTRUE(active))),
                  if (isTRUE(resuming)) ":resuming" else ""))
    },
    on_run_phase = function(stage) mark(paste0("phase:", stage))
  )
  promises::then(promise, function(value) state$settled <- TRUE,
                 function(error) { state$promise_error <- error; state$settled <- TRUE })
  state
}

test_that("v2 `_kiro/mcp/status` settles the MCP wait (OPT-016)", {
  rec <- kiro_recording_client()
  handler <- make_kiro_handler(command = "unused", client_factory = rec$factory,
                               mcp_servers = kiro_wait_servers, mcp_ready_timeout = 30)
  withr::defer(attr(handler, "teardown")())
  state <- start_kiro_turn(handler, "v2", "thread-v2")
  expect_true(kiro_pump_until(function() length(kiro_requests(rec$log, "session/new")) == 1L, 5))
  status <- function(r, u) rec$log$notify("_kiro/mcp/status", list(
    sessionId = "rec-1-1",
    servers = list(list(name = "codegraph", status = "connected"),
                   list(name = "r_session", status = r), list(name = "ui", status = u))))
  status("connecting", "connecting")
  status("connected", "connecting")
  for (i in 1:30) later::run_now(0.01)
  expect_length(kiro_requests(rec$log, "session/prompt"), 0L)
  # A failed server is settled too: waiting longer cannot add its tools.
  status("connected", "failed")
  wait_kiro_turn(state, 5)
  expect_true(state$done)
  expect_length(kiro_requests(rec$log, "session/prompt"), 1L)
})

test_that("the default MCP wait is 10 seconds (OPT-016)", {
  expect_identical(formals(make_kiro_handler)$mcp_ready_timeout, 10)
})

test_that("a cold first turn reports connecting, then running once the prompt is sent (OPT-016)", {
  rec <- kiro_hold_client()
  handler <- make_kiro_handler(command = "unused", client_factory = rec$factory)
  withr::defer(attr(handler, "teardown")())
  state <- start_kiro_turn_phases(handler, "hi", "thread-p", rec$log)
  expect_true(kiro_pump_until(function() isTRUE(state$settled), 5))
  expect_true(state$done)
  # warming on before session/new (request 2), off after it, running after the prompt (3).
  expect_identical(state$events, c("warming:true@1", "warming:false@2", "phase:streaming@3"))
  # A warm thread does not report connecting again.
  again <- start_kiro_turn_phases(handler, "again", "thread-p", rec$log)
  expect_true(kiro_pump_until(function() isTRUE(again$settled), 5))
  expect_identical(again$events, "phase:streaming@4")
})

test_that("Stop while connecting settles at once and never sends the prompt (OPT-016)", {
  rec <- kiro_hold_client()
  rec$log$hold_new <- TRUE
  handler <- make_kiro_handler(command = "unused", client_factory = rec$factory)
  withr::defer(attr(handler, "teardown")())
  state <- start_kiro_turn_phases(handler, "hi", "thread-s", rec$log)
  expect_true(kiro_pump_until(function() length(rec$log$hold) == 1L && is.function(state$cancel), 5))
  state$cancel()
  expect_true(kiro_pump_until(function() isTRUE(state$settled), 2))
  expect_true(state$done)
  expect_true("warming:false@2" %in% state$events)
  # The session finishes in the background and is reused, still without a prompt.
  rec$log$hold[[1L]]()
  for (i in 1:30) later::run_now(0.01)
  expect_length(kiro_requests(rec$log, "session/prompt"), 0L)
  rec$log$hold_new <- FALSE
  next_turn <- start_kiro_turn_phases(handler, "next", "thread-s", rec$log)
  expect_true(kiro_pump_until(function() isTRUE(next_turn$settled), 5))
  prompts <- kiro_requests(rec$log, "session/prompt")
  expect_length(prompts, 1L)
  expect_identical(prompts[[1L]]$params$sessionId, "held-1")
  expect_length(kiro_requests(rec$log, "session/new"), 1L)
})

test_that("prewarm starts the process and initialize once, without a session (OPT-016)", {
  rec <- kiro_hold_client()
  handler <- make_kiro_handler(command = "unused", client_factory = rec$factory)
  withr::defer(attr(handler, "teardown")())
  expect_true(attr(handler, "prewarm")())
  expect_identical(vapply(rec$log$requests, `[[`, "", "method"), "initialize")
  attr(handler, "prewarm")()
  state <- start_kiro_turn(handler, "after", "thread-w2")
  wait_kiro_turn(state, 5)
  expect_identical(rec$log$spawned, 1L)
  expect_length(kiro_requests(rec$log, "initialize"), 1L)
  attr(handler, "teardown")()
  expect_false(attr(handler, "prewarm")())
})

test_that("a history thread is bound lazily: session/load runs on the first send (OPT-016)", {
  rec <- kiro_hold_client()
  handler <- make_kiro_handler(command = "unused", client_factory = rec$factory,
                               mcp_servers = list(list(name = "ui", command = "x", args = list(), env = list())),
                               mcp_ready_timeout = 0)
  withr::defer(attr(handler, "teardown")())
  expect_true(attr(handler, "bind_session")("old-7", "thread-h", "/tmp/proj-h"))
  expect_length(rec$log$requests, 0L)   # binding spawns nothing
  state <- start_kiro_turn_phases(handler, "continue", "thread-h", rec$log)
  expect_true(kiro_pump_until(function() isTRUE(state$settled), 5))
  expect_identical(vapply(rec$log$requests, `[[`, "", "method"),
                   c("initialize", "session/load", "session/prompt"))
  load <- kiro_requests(rec$log, "session/load")[[1L]]$params
  expect_identical(load$sessionId, "old-7")
  expect_identical(load$cwd, "/tmp/proj-h")
  expect_length(load$mcpServers, 1L)
  expect_identical(kiro_requests(rec$log, "session/prompt")[[1L]]$params$sessionId, "old-7")
  expect_true("warming:true:resuming@1" %in% state$events)
  # Re-binding the same session is a no-op; the next turn loads nothing.
  expect_false(attr(handler, "bind_session")("old-7", "thread-h"))
  again <- start_kiro_turn_phases(handler, "more", "thread-h", rec$log)
  expect_true(kiro_pump_until(function() isTRUE(again$settled), 5))
  expect_length(kiro_requests(rec$log, "session/load"), 1L)
})

test_that("v2 available_commands_update feeds commands() (OPT-016)", {
  rec <- kiro_recording_client()
  handler <- make_kiro_handler(command = "unused", client_factory = rec$factory)
  withr::defer(attr(handler, "teardown")())
  wait_kiro_turn(start_kiro_turn(handler, "x", "thread-cmd"), 5)
  rec$log$notify("session/update", list(sessionId = "rec-1-1", update = list(
    sessionUpdate = "available_commands_update",
    availableCommands = list(list(name = "compact", description = "Compact")))))
  expect_identical(attr(handler, "commands")()[[1L]]$name, "compact")
})

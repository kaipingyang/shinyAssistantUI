# Backend-neutral handler contract harness (OPT-003, spec addin-backend-decoupling 0.3)
#
# The contract suites (test-contract-terminal.R, test-contract-approval-stop.R,
# test-contract-ask-args.R) only talk to the public handler contract documented
# in R/handler-contract.R: handler(message, thread_id, on_chunk, on_done,
# on_error, on_tool_call*, on_tool_result, on_thinking, wait_for_approval,
# register_cancel, ...). They never reach into backend internals.
#
# `contract_backends()` returns a named list of factories, one per backend.
# Calling a factory (`backend$new()`) builds a handler wired to a FAKE peer
# (no network, no model) and returns a harness:
#   caps                     capability flags; suites skip with a reason when FALSE
#   start(scenario, thread)  run one turn; the scenario name is the user message
#   stop(thread)             what the server does on Stop: call the registered
#                            cancel fn, then deny that thread's pending approvals
#   decide(id, approved)     resolve a pending approval like the UI would
#   wait(pred, seconds)      pump the later event loop until pred() is TRUE
#   executed(turn)           TRUE when the fake peer actually ran the tool
#   approvals                shared registry: tool_call_id -> list(thread, state)
# Scenarios understood by every fake peer: text, thinking_only, tool_only, error,
# late_status, approval, approval_stop, approval_args, approval_args_late, long.
#
# Backends:
#   claude  make_claude_handler() + scripted in-process SDK client (mocked
#           .new_claude_client seam, same as test-claude-long-tasks.R).
#   kiro    make_kiro_handler() + fixtures/fake_acp_contract_peer.R over the real
#           .acp_client JSON-RPC stdio transport (Rscript child process).
# Add a backend by adding a factory that honours the same harness shape.

contract_full_input <- function() list(
  command = "printf contract", cwd = "/tmp/contract",
  questions = list(list(question = "Proceed?", options = list("yes", "no")))
)

contract_pump <- function(predicate, seconds = 8) {
  deadline <- Sys.time() + seconds
  while (!isTRUE(predicate()) && Sys.time() < deadline) later::run_now(0.01)
  isTRUE(predicate())
}

# Call a handler with only the arguments it declares, as assistantUIServer() does.
contract_call_handler <- function(handler, args) {
  declared <- names(formals(handler))
  if (!"..." %in% declared) args <- args[intersect(names(args), declared)]
  do.call(handler, args)
}

contract_new_turn <- function(thread_id) {
  turn <- new.env(parent = emptyenv())
  turn$thread <- thread_id
  turn$events <- character()
  turn$chunks <- character()
  turn$thinking <- character()
  turn$done <- 0L
  turn$errors <- character()
  turn$cards <- list()
  turn$card_ids <- character()
  turn$results <- list()
  turn$after_terminal <- character()
  turn$settled <- FALSE
  turn$promise_error <- NULL
  turn$cancel <- NULL
  turn
}

contract_record <- function(turn, kind) {
  if (turn$done > 0L || length(turn$errors)) {
    turn$after_terminal <- c(turn$after_terminal, kind)
  }
  turn$events <- c(turn$events, kind)
}

contract_harness <- function(handler, caps, executed) {
  approvals <- new.env(parent = emptyenv())
  turns <- list()

  make_wait <- function(thread_id) {
    force(thread_id)
    function(tool_call_id) {
      entry <- new.env(parent = emptyenv())
      entry$thread <- thread_id
      entry$state <- "pending"
      promise <- promises::promise(function(resolve, reject) entry$resolve <- resolve)
      attr(promise, "cancel") <- function() {
        if (!identical(entry$state, "pending")) return(invisible(FALSE))
        entry$state <- "cancelled"
        entry$resolve(list(approved = FALSE, expired = TRUE, toolCallId = tool_call_id))
        invisible(TRUE)
      }
      assign(tool_call_id, entry, envir = approvals)
      promise
    }
  }

  start <- function(scenario, thread_id = paste0("thread-", scenario)) {
    turn <- contract_new_turn(thread_id)
    turns[[thread_id]] <<- turn
    card <- function(id, name, args = NULL, annotations = list()) {
      id <- as.character(id)
      if (!id %in% turn$card_ids) turn$card_ids <- c(turn$card_ids, id)
      if (!is.null(args) || is.null(turn$cards[[id]])) {
        turn$cards[[id]] <- list(name = name, args = args, annotations = annotations)
      }
    }
    args <- list(
      message = scenario, thread_id = thread_id, attachments = list(),
      is_reload = FALSE,
      on_chunk = function(text) {
        contract_record(turn, "chunk")
        turn$chunks <- c(turn$chunks, text)
      },
      on_done = function(...) {
        contract_record(turn, "done")
        turn$done <- turn$done + 1L
      },
      on_error = function(message) {
        contract_record(turn, "error")
        turn$errors <- c(turn$errors, message)
      },
      on_thinking = function(text) {
        contract_record(turn, "thinking")
        turn$thinking <- c(turn$thinking, text)
      },
      on_tool_call_start = function(tool_call_id, tool_name, annotations = list()) {
        contract_record(turn, "tool_start")
        card(tool_call_id, tool_name, annotations = annotations)
      },
      on_tool_call_delta = function(tool_call_id, delta) invisible(NULL),
      on_tool_call = function(tool_call_id, tool_name, args, annotations = list()) {
        contract_record(turn, "tool_call")
        card(tool_call_id, tool_name, args %||% list(), annotations %||% list())
      },
      on_tool_result = function(tool_call_id, result, is_error = FALSE) {
        contract_record(turn, "tool_result")
        turn$results[[length(turn$results) + 1L]] <- list(
          id = as.character(tool_call_id), result = result, is_error = isTRUE(is_error)
        )
      },
      is_cancelled = function() FALSE,
      wait_for_approval = make_wait(thread_id),
      register_cancel = function(fn) turn$cancel <- fn
    )
    promise <- contract_call_handler(handler, args)
    promises::then(
      promises::as.promise(promise),
      function(value) turn$settled <- TRUE,
      function(error) {
        turn$promise_error <- error
        turn$settled <- TRUE
      }
    )
    turn
  }

  pending_for <- function(thread_id) {
    ids <- ls(approvals)
    ids[vapply(ids, function(id) {
      entry <- approvals[[id]]
      identical(entry$thread, thread_id) && identical(entry$state, "pending")
    }, logical(1))]
  }

  decide <- function(tool_call_id, approved) {
    entry <- approvals[[tool_call_id]]
    stopifnot(!is.null(entry), identical(entry$state, "pending"))
    entry$state <- if (isTRUE(approved)) "approved" else "denied"
    entry$resolve(list(approved = isTRUE(approved)))
    invisible(TRUE)
  }

  stop_turn <- function(thread_id) {
    turn <- turns[[thread_id]]
    stopifnot(is.function(turn$cancel))
    turn$cancel()
    for (id in pending_for(thread_id)) {
      entry <- approvals[[id]]
      entry$state <- "denied_by_stop"
      entry$resolve(list(approved = FALSE))
    }
    invisible(TRUE)
  }

  list(
    caps = caps, handler = handler, start = start, stop = stop_turn,
    decide = decide, pending_for = pending_for, approvals = approvals,
    wait = contract_pump, executed = executed
  )
}

# Did the turn end exactly once and does every card have a terminal result?
contract_terminal_count <- function(turn) turn$done + length(turn$errors)
contract_cards_without_result <- function(turn) {
  answered <- vapply(turn$results, `[[`, "", "id")
  setdiff(turn$card_ids, answered)
}

# ---- Claude: scripted in-process SDK client ---------------------------------

contract_claude_messages <- function(index) {
  sid <- paste0("contract-session-", index)
  tool_id <- paste0("toolu_contract_", index)
  stream <- function(event) ClaudeAgentSDK::StreamEvent(
    uuid = paste0("ev-", sample.int(1e8, 1L)), session_id = sid, event = event
  )
  text <- function(value, idx = 0) stream(list(
    type = "content_block_delta", index = idx,
    delta = list(type = "text_delta", text = value)
  ))
  tool_start <- function(name, idx = 0) stream(list(
    type = "content_block_start", index = idx,
    content_block = list(type = "tool_use", id = tool_id, name = name)
  ))
  tool_delta <- function(input, idx = 0) stream(list(
    type = "content_block_delta", index = idx,
    delta = list(type = "input_json_delta",
                 partial_json = as.character(jsonlite::toJSON(input, auto_unbox = TRUE)))
  ))
  block_stop <- function(idx = 0) stream(list(type = "content_block_stop", index = idx))
  assistant <- function(value) ClaudeAgentSDK::AssistantMessage(
    content = list(ClaudeAgentSDK::TextBlock(value)), model = "mock-model", session_id = sid
  )
  result <- function(is_error = FALSE, value = NULL, stop_reason = "end_turn") {
    ClaudeAgentSDK::ResultMessage(
      subtype = if (is_error) "error_during_execution" else "success",
      duration_ms = 1, duration_api_ms = 1, is_error = is_error, num_turns = 1,
      session_id = sid, result = value, stop_reason = stop_reason
    )
  }
  tool_result <- function(value, is_error = FALSE) structure(
    list(content = list(structure(
      list(tool_use_id = tool_id, content = value, is_error = is_error),
      class = "ToolResultBlock"
    ))),
    class = "UserMessage"
  )
  permission <- function(name, input) ClaudeAgentSDK::PermissionRequestMessage(
    request_id = paste0("perm-", tool_id), tool_name = name,
    tool_input = input, tool_use_id = tool_id
  )
  list(sid = sid, tool_id = tool_id, text = text, tool_start = tool_start,
       tool_delta = tool_delta, block_stop = block_stop, assistant = assistant,
       result = result, tool_result = tool_result, permission = permission,
       thinking = function(value) stream(list(
         type = "content_block_delta", index = 1,
         delta = list(type = "thinking_delta", thinking = value)
       )))
}

contract_claude_script <- function(scenario, m) {
  full <- contract_full_input()
  approval_batch <- function(streamed, permission_input, name = "Bash") {
    batch <- list(m$tool_start(name))
    if (!is.null(streamed)) batch <- c(batch, list(m$tool_delta(streamed)))
    c(batch, list(m$block_stop(), m$permission(name, permission_input)))
  }
  switch(scenario,
    text = list(list(m$text("Hello "), m$text("world."),
                     m$assistant("Hello world."), m$result(value = "Hello world."))),
    late_status = list(
      list(m$assistant("Visible answer."), m$result(value = "Visible answer.")),
      list(m$text("late text after done"), m$tool_start("Read"), m$block_stop(),
           m$tool_result("late result"))
    ),
    thinking_only = list(list(m$thinking("Only thinking."), m$result())),
    tool_only = list(list(
      m$tool_start("Read"), m$tool_delta(list(file_path = "a.txt")), m$block_stop(),
      m$tool_result("file body"), m$result()
    )),
    error = list(list(m$result(is_error = TRUE, value = "synthetic provider failure",
                               stop_reason = NULL))),
    approval = , approval_stop = , approval_args =
      list(approval_batch(full, list(command = "printf contract"))),
    approval_args_late = list(approval_batch(NULL, full)),
    ask_user_question = list(approval_batch(
      list(questions = full$questions), list(), name = "AskUserQuestion"
    )),
    long = list(list(m$text("tick0 "), m$tool_start("Bash", idx = 0),
                     m$tool_delta(list(command = "sleep 600")), m$block_stop())),
    list(list(m$assistant(paste("unknown scenario", scenario)), m$result()))
  )
}

contract_claude_backend <- function(.env = parent.frame()) {
  skip_if_not_installed("ClaudeAgentSDK")
  state <- new.env(parent = emptyenv())
  state$clients <- list()
  new_client <- function(options) {
    index <- length(state$clients) + 1L
    m <- contract_claude_messages(index)
    client <- new.env(parent = emptyenv())
    client$index <- index
    client$alive <- TRUE
    client$batches <- list()
    client$scenario <- NULL
    client$approved <- client$denied <- character()
    client$interrupts <- 0L
    client$ticks <- 0L
    push <- function(...) client$batches <- c(client$batches, list(list(...)))
    client$connect <- function() invisible(NULL)
    client$is_alive <- function() client$alive
    client$disconnect <- function() client$alive <- FALSE
    client$get_server_info <- function() list()
    client$send <- function(content) {
      text <- trimws(paste(unlist(content), collapse = " "))
      scenario <- sub("^.*?\\b([a-z_]+)\\s*$", "\\1", text, perl = TRUE)
      client$scenario <- scenario
      if (identical(scenario, "ask_user_form")) {
        payload <- as.character(jsonlite::toJSON(contract_full_input(), auto_unbox = TRUE))
        cut <- floor(nchar(payload) / 2)
        frag <- function(x) ClaudeAgentSDK::StreamEvent(
          uuid = paste0("ev-", sample.int(1e8, 1L)), session_id = m$sid,
          event = list(type = "content_block_delta", index = 0,
                       delta = list(type = "input_json_delta", partial_json = x))
        )
        client$batches <- list(list(
          m$tool_start("mcp__ui__AskUserForm"),
          frag(substr(payload, 1L, cut)), frag(substr(payload, cut + 1L, nchar(payload))),
          m$block_stop(), m$tool_result("submitted"), m$assistant("Thanks."),
          m$result(value = "Thanks.")
        ))
        return(invisible(NULL))
      }
      client$batches <- contract_claude_script(scenario, m)
      invisible(NULL)
    }
    client$approve_tool <- function(request_id, ...) {
      client$approved <- c(client$approved, request_id)
      push(m$tool_result("executed"), m$assistant("Tool ran."),
           m$result(value = "Tool ran."))
    }
    client$deny_tool <- function(request_id, message = "", interrupt = TRUE, ...) {
      client$denied <- c(client$denied, request_id)
      if (isTRUE(interrupt)) {
        push(m$tool_result(message, is_error = TRUE),
             m$result(is_error = TRUE, value = "Denied", stop_reason = NULL))
      }
    }
    client$interrupt <- function(...) {
      client$interrupts <- client$interrupts + 1L
      client$scenario <- "interrupted"
      push(m$result(is_error = TRUE, value = "Interrupted", stop_reason = NULL))
    }
    client$poll_messages <- function() {
      if (length(client$batches)) {
        batch <- client$batches[[1L]]
        client$batches <- client$batches[-1L]
        return(batch)
      }
      if (identical(client$scenario, "long")) {
        client$ticks <- client$ticks + 1L
        return(list(m$text(paste0("tick", client$ticks, " "), idx = 1)))
      }
      list()
    }
    state$clients[[index]] <- client
    client
  }
  testthat::local_mocked_bindings(
    .new_claude_options = function(...) list(...),
    .new_claude_client = function(options) new_client(options),
    .get_claude_session_messages = function(...) list(),
    .claude_drain_timeout_seconds = function() 2,
    .package = "shinyAssistantUI", .env = .env
  )
  withr::local_options(list(shinyAssistantUI.claude_idle_start_delay = 0), .local_envir = .env)
  handler <- make_claude_handler(
    options = list(permission_mode = "default", permission_prompt_tool_name = "stdio",
                   include_partial_messages = TRUE),
    session_map_path = tempfile(fileext = ".rds")
  )
  withr::defer(attr(handler, "cleanup")(), envir = .env)
  contract_harness(
    handler,
    caps = list(name = "claude", ask_user_question = TRUE, ask_user_form = TRUE),
    executed = function(turn) {
      any(vapply(turn$results, function(r) identical(r$result, "executed") && !r$is_error,
                 logical(1)))
    }
  )
}

# ---- Kiro: fake ACP peer over the real stdio JSON-RPC client ----------------

contract_kiro_backend <- function(.env = parent.frame()) {
  skip_if_not_installed("processx")
  peer <- testthat::test_path("fixtures", "fake_acp_contract_peer.R")
  skip_if_not(file.exists(peer), "fake ACP contract peer missing")
  handler <- make_kiro_handler(
    command = file.path(R.home("bin"), "Rscript"),
    args = c("--vanilla", normalizePath(peer)),
    cwd = tempdir(),
    env = c(R_LIBS = paste(.libPaths(), collapse = ":")),
    approval = TRUE
  )
  withr::defer(attr(handler, "teardown")(), envir = .env)
  contract_harness(
    handler,
    # Kiro has no AskUserQuestion; AskUserForm over mcpServers is spec task 2.1.
    caps = list(name = "kiro", ask_user_question = FALSE, ask_user_form = FALSE),
    executed = function(turn) {
      any(vapply(turn$results, function(r) identical(r$result, "executed") && !r$is_error,
                 logical(1)))
    }
  )
}

contract_backends <- function() {
  list(
    claude = list(new = contract_claude_backend),
    kiro = list(new = contract_kiro_backend)
  )
}

# Run `body(backend_name, harness)` once per backend inside its own test_that().
contract_each_backend <- function(description, body) {
  for (name in names(contract_backends())) {
    local({
      backend_name <- name
      testthat::test_that(sprintf("[%s] %s", backend_name, description), {
        skip_if_not_installed("later")
        skip_if_not_installed("promises")
        skip_if_not_installed("coro")
        harness <- contract_backends()[[backend_name]]$new()
        body(backend_name, harness)
      })
    })
  }
}

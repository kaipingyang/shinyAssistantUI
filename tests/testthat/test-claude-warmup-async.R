# 0.5.8.9053: warmup connects the CLI with connect_async(). A wall-clock Rprof
# of a user Job showed the old synchronous connect() holding the main loop for
# 8.5 s while a large session resumed.

warmup_drain <- function(predicate, seconds = 2, session = NULL) {
  deadline <- Sys.time() + seconds
  while (!isTRUE(predicate()) && Sys.time() < deadline) {
    later::run_now(0.01)
    if (!is.null(session)) session$flushReact()
    Sys.sleep(0.005)
  }
  isTRUE(predicate())
}

# A fake SDK client whose initialization finishes `delay` seconds later on the
# event loop (like the real CLI handshake), or fails when `fail` is TRUE.
warmup_fake_factory <- function(delay = 0.3, fail = function(index) FALSE) {
  state <- new.env(parent = emptyenv())
  state$created <- list()
  state$aborts <- 0L
  state$sends <- 0L
  state$blocking <- 0L
  state$factory <- function(options) {
    index <- length(state$created) + 1L
    client <- new.env(parent = emptyenv())
    client$alive <- FALSE
    client$queue <- list()
    client$connect <- function() state$blocking <- state$blocking + 1L
    client$is_alive <- function() client$alive
    client$disconnect <- function() client$alive <- FALSE
    client$interrupt <- function() invisible(NULL)
    client$get_server_info <- function() list(commands = list(list(name = "review")),
                                              output_styles = list())
    client$poll_messages <- function() {
      out <- client$queue
      client$queue <- list()
      out
    }
    client$send <- function(...) {
      state$sends <- state$sends + 1L
      m <- contract_claude_messages(index)
      client$queue <- list(m$assistant("Hi."), m$result(value = "Hi."))
      invisible(NULL)
    }
    client$connect_async <- function(on_fulfilled, on_rejected, timeout_ms = NULL) {
      settled <- FALSE
      cancel_timer <- later::later(function() {
        if (settled) return(invisible(NULL))
        settled <<- TRUE
        if (isTRUE(fail(index))) {
          on_rejected(simpleError("CLI initialization failed"))
        } else {
          client$alive <- TRUE
          on_fulfilled(client)
        }
      }, delay)
      function() {
        if (settled) return(FALSE)
        settled <<- TRUE
        cancel_timer()
        state$aborts <- state$aborts + 1L
        reason <- simpleError("Initialization cancelled")
        class(reason) <- c("claude_connection_cancelled", class(reason))
        on_rejected(reason)
        TRUE
      }
    }
    state$created[[index]] <- client
    client
  }
  state
}

warmup_handler <- function(state, env = parent.frame()) {
  testthat::local_mocked_bindings(
    .new_claude_options = function(...) list(...),
    .new_claude_client = state$factory,
    .claude_idle_start_delay_seconds = function() 3600,
    .env = env
  )
  handler <- make_claude_handler(session_map_path = tempfile(fileext = ".rds"))
  withr::defer(attr(handler, "cleanup")(), envir = env)
  handler
}

warmup_send <- function(handler, thread_id = "t1") {
  turn <- new.env(parent = emptyenv())
  turn$done <- 0L
  turn$errors <- character()
  turn$settled <- FALSE
  result <- handler(
    message = "hello", thread_id = thread_id, attachments = list(),
    on_chunk = function(...) NULL,
    on_done = function(...) turn$done <- turn$done + 1L,
    on_error = function(message) turn$errors <- c(turn$errors, message),
    on_tool_call = function(...) NULL, on_tool_result = function(...) NULL,
    on_thinking = function(...) NULL, is_cancelled = function() FALSE,
    wait_for_approval = function(...) NULL
  )
  promises::then(result, function(value) turn$settled <- TRUE,
                 function(error) turn$settled <- TRUE)
  turn
}

test_that("warmup returns a promise and never calls the blocking connect()", {
  state <- warmup_fake_factory(delay = 0.3)
  handler <- warmup_handler(state)
  commands <- NULL
  started <- proc.time()[["elapsed"]]
  result <- attr(handler, "warmup")("t1", on_commands = function(commands, output_styles) {
    commands <<- commands
  })
  returned_after <- proc.time()[["elapsed"]] - started
  expect_s3_class(result, "promise")
  expect_true(is.function(attr(result, "cancel")))
  expect_lt(returned_after, 0.2)
  expect_identical(state$blocking, 0L)
  # Commands (the model list) wait for the connection.
  expect_null(commands)
  settled <- FALSE
  promises::then(result, function(value) settled <<- TRUE)
  expect_true(warmup_drain(function() settled))
  expect_identical(vapply(commands, `[[`, "", "name"), "review")
  expect_identical(attr(handler, "performance_snapshot")()$coordinators, 1L)
})

test_that("the main loop keeps running while a warmup connects", {
  state <- warmup_fake_factory(delay = 0.6)
  handler <- warmup_handler(state)
  # Let the handler's own start-up timers (memory guard) run first.
  warmup_drain(function() FALSE, 0.5)
  beats <- numeric()
  # Beats count only while the CLI is still initializing; the settle callback
  # afterwards may byte-compile handler closures under load_all().
  connecting <- function() length(state$created) && !isTRUE(state$created[[1L]]$alive)
  beat <- function() {
    if (length(state$created) && !connecting()) return(invisible(NULL))
    beats <<- c(beats, proc.time()[["elapsed"]])
    if (length(beats) < 200L) later::later(beat, 0.05)
  }
  beat()
  result <- attr(handler, "warmup")("t1")
  settled <- FALSE
  promises::then(result, function(value) settled <<- TRUE)
  expect_true(warmup_drain(function() settled, 3))
  expect_gt(length(beats), 8L)
  expect_lt(max(diff(beats)), 0.3)
})

test_that("a send during warmup reuses the pending connection", {
  state <- warmup_fake_factory(delay = 0.3)
  handler <- warmup_handler(state)
  warm <- attr(handler, "warmup")("t1")
  turn <- warmup_send(handler)
  # Cancelling the warmup after the send joined must not stop that connection.
  expect_false(attr(warm, "cancel")())
  expect_true(warmup_drain(function() turn$settled, 3))
  expect_length(state$created, 1L)
  expect_identical(state$aborts, 0L)
  expect_identical(state$sends, 1L)
  expect_identical(turn$done, 1L)
  expect_identical(turn$errors, character())
})

test_that("a warmup started after a send waits for it and cannot cancel it", {
  state <- warmup_fake_factory(delay = 0.3)
  handler <- warmup_handler(state)
  turn <- warmup_send(handler)
  expect_true(warmup_drain(function() length(state$created) == 1L, 1))
  warm <- attr(handler, "warmup")("t1")
  expect_s3_class(warm, "promise")
  expect_false(attr(warm, "cancel")())
  expect_true(warmup_drain(function() turn$settled, 3))
  expect_length(state$created, 1L)
  expect_identical(state$aborts, 0L)
  expect_identical(turn$done, 1L)
})

test_that("cancelling a warmup stops its connection and a later send starts fresh", {
  state <- warmup_fake_factory(delay = 0.3)
  handler <- warmup_handler(state)
  warm <- attr(handler, "warmup")("t1")
  reason <- NULL
  promises::then(warm, onRejected = function(error) reason <<- error)
  expect_true(attr(warm, "cancel")())
  expect_true(warmup_drain(function() !is.null(reason)))
  expect_identical(state$aborts, 1L)
  expect_false(state$created[[1L]]$alive)
  expect_identical(attr(handler, "performance_snapshot")()$coordinators, 0L)
  turn <- warmup_send(handler)
  expect_true(warmup_drain(function() turn$settled, 3))
  expect_length(state$created, 2L)
  expect_identical(turn$done, 1L)
})

test_that("a failed warmup does not affect the next send", {
  state <- warmup_fake_factory(delay = 0.1, fail = function(index) index == 1L)
  handler <- warmup_handler(state)
  warm <- attr(handler, "warmup")("t1")
  reason <- NULL
  promises::then(warm, onRejected = function(error) reason <<- error)
  expect_true(warmup_drain(function() !is.null(reason)))
  expect_match(conditionMessage(reason), "CLI initialization failed")
  turn <- warmup_send(handler)
  expect_true(warmup_drain(function() turn$settled, 3))
  expect_length(state$created, 2L)
  expect_identical(turn$done, 1L)
  expect_identical(turn$errors, character())
})

# ---- server pump --------------------------------------------------------------

pump_handler <- function(log) {
  handler <- function(message, thread_id, ...) invisible(NULL)
  attr(handler, "warmup") <- function(thread_id, project = NULL) {
    entry <- new.env(parent = emptyenv())
    entry$thread_id <- thread_id
    entry$cancelled <- FALSE
    result <- promises::promise(function(resolve, reject) {
      entry$resolve <- resolve
      entry$reject <- reject
    })
    attr(result, "cancel") <- function() {
      entry$cancelled <- TRUE
      entry$reject(simpleError("cancelled"))
      invisible(TRUE)
    }
    log$entries[[length(log$entries) + 1L]] <- entry
    result
  }
  handler
}

test_that("the server pump waits for a promise warmup before finishing it", {
  log <- new.env(parent = emptyenv())
  log$entries <- list()
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = pump_handler(log), prewarm = TRUE)
  }, {
    warming <- list()
    session$sendCustomMessage <- function(type, message) {
      if (grepl(":warming$", type)) warming[[length(warming) + 1L]] <<- message
    }
    session$flushReact()
    session$setInputs(chat_input_warmup = list(threadId = "t1"))
    expect_true(warmup_drain(function() length(log$entries) == 1L, session = session))
    expect_identical(log$entries[[1L]]$thread_id, "t1")
    # Still connecting: the indicator stays on.
    warmup_drain(function() FALSE, 0.2, session = session)
    expect_false(any(vapply(warming, function(m) identical(m$active, FALSE), logical(1))))
    log$entries[[1L]]$resolve(NULL)
    expect_true(warmup_drain(function() any(vapply(
      warming, function(m) identical(m$active, FALSE), logical(1)
    )), session = session))
    expect_false(log$entries[[1L]]$cancelled)
  })
})

test_that("opening another conversation cancels a warmup still connecting", {
  log <- new.env(parent = emptyenv())
  log$entries <- list()
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = pump_handler(log), prewarm = TRUE,
                      on_session_load = function(session_id, thread_id, send_thread) NULL)
  }, {
    session$flushReact()
    session$setInputs(chat_input_warmup = list(threadId = "t1"))
    expect_true(warmup_drain(function() length(log$entries) == 1L, session = session))
    session$setInputs(chat_input = list(type = "load_session", threadId = "t1",
                                        sessionId = "t1"))
    expect_false(log$entries[[1L]]$cancelled)
    session$setInputs(chat_input = list(type = "load_session", threadId = "t2",
                                        sessionId = "t2"))
    expect_true(log$entries[[1L]]$cancelled)
  })
})

test_that("session teardown cancels a warmup still connecting", {
  log <- new.env(parent = emptyenv())
  log$entries <- list()
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = pump_handler(log), prewarm = TRUE)
  }, {
    session$flushReact()
    session$setInputs(chat_input_warmup = list(threadId = "t1"))
    expect_true(warmup_drain(function() length(log$entries) == 1L, session = session))
    session$close()
    expect_true(log$entries[[1L]]$cancelled)
  })
})

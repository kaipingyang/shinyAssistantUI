# Plan 192: "Quit addin" acknowledges first, then stops the app exactly once.

test_that(".bind_addin_quit acknowledges, then stops the app once", {
  skip_if_not_installed("shiny")
  bind <- getFromNamespace(".bind_addin_quit", "shinyAssistantUI")
  sent <- list()
  events <- character()
  scheduled <- list()
  config <- NULL
  shiny::testServer(function(input, output, session) {
    config <<- bind(
      session, "chat_input",
      stop_app = function() events <<- c(events, "stop"),
      schedule = function(callback, delay) scheduled[[length(scheduled) + 1L]] <<- list(callback, delay)
    )
  }, {
    session$sendCustomMessage <- function(type, message) {
      events <<- c(events, paste0("send:", message$requestId))
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_addin_quit = list(requestId = 7))      # ignored
    session$setInputs(chat_input_addin_quit = "quit")                   # ignored
    session$setInputs(chat_input_addin_quit = list(requestId = "q1"))
    session$setInputs(chat_input_addin_quit = list(requestId = "q2"))   # acknowledged, not stopped twice
  })
  expect_identical(config, list(version = 1L))
  expect_identical(vapply(sent, `[[`, "", "type"), rep("chat_input:addin-quit-result", 2L))
  expect_identical(vapply(sent, function(x) x$message$requestId, ""), c("q1", "q2"))
  expect_true(all(vapply(sent, function(x) isTRUE(x$message$ok), logical(1))))
  # The acknowledgement goes out before the stop, which is deferred.
  expect_identical(events, c("send:q1", "send:q2"))
  expect_length(scheduled, 1L)
  expect_gt(scheduled[[1]][[2]], 0)
  scheduled[[1]][[1]]()
  expect_identical(events, c("send:q1", "send:q2", "stop"))
})

test_that(".bind_addin_quit runs on_quit once so the Viewer is not restored (Plan 201)", {
  skip_if_not_installed("shiny")
  bind <- getFromNamespace(".bind_addin_quit", "shinyAssistantUI")
  quits <- 0L
  shiny::testServer(function(input, output, session) {
    bind(session, "chat_input", stop_app = function() NULL,
         schedule = function(callback, delay) NULL,
         on_quit = function() quits <<- quits + 1L)
  }, {
    session$sendCustomMessage <- function(type, message) NULL
    session$flushReact()
    session$setInputs(chat_input_addin_quit = list(requestId = "q1"))
    session$setInputs(chat_input_addin_quit = list(requestId = "q2"))
  })
  expect_identical(quits, 1L)
})

# 0.5.8.9019: the model picker offers the CLI's own models (initialize ->
# get_server_info()$models) once a client is connected.

cli_models_fixture <- function() {
  list(
    list(value = "default", displayName = "Default (recommended)",
         description = "Use the default model (currently Opus 5.5)"),
    list(value = "opus", displayName = "claude-opus-5.5[1m]",
         description = "Custom Opus model (1M context)"),
    list(value = "fable", displayName = "Fable"),
    list(value = "sonnet", displayName = "claude-sonnet-5.5[1m]"),
    list(value = "haiku", displayName = "claude-haiku-4.5")
  )
}

test_that("CLI models parse verbatim, drop garbage and put default first", {
  raw <- c(rev(cli_models_fixture()), list(
    list(value = ""), list(value = 3), "opus", list(displayName = "no value"),
    list(value = "opus", displayName = "duplicate"),
    list(value = "claude-x[1m]", displayName = "  ", description = NA_character_)
  ))
  options <- .claude_cli_model_options(raw)
  values <- vapply(options, `[[`, character(1), "value")
  expect_identical(values, c("default", "haiku", "sonnet", "fable", "opus", "claude-x[1m]"))
  expect_identical(options[[5]], list(value = "opus", label = "claude-opus-5.5[1m]",
                                      description = "Custom Opus model (1M context)"))
  expect_identical(options[[6]], list(value = "claude-x[1m]", label = "claude-x[1m]"))
})

test_that("CLI models without default get the built-in Default prepended", {
  options <- .claude_cli_model_options(list(list(value = "opus", displayName = "Opus")))
  expect_identical(vapply(options, `[[`, character(1), "value"), c("default", "opus"))
})

test_that("unusable CLI model lists return NULL (built-in fallback)", {
  expect_null(.claude_cli_model_options(NULL))
  expect_null(.claude_cli_model_options(list()))
  expect_null(.claude_cli_model_options("opus"))
  expect_null(.claude_cli_model_options(list(list(nope = 1), list(value = NA_character_))))
  expect_null(.claude_cli_model_options(list(list(value = strrep("x", 500)))))
})

test_that("a data-frame shaped models field is accepted", {
  df <- data.frame(value = c("default", "opus"), displayName = c("Default", "Opus"),
                   description = c("d", "o"), stringsAsFactors = FALSE)
  options <- .claude_cli_model_options(df)
  expect_identical(vapply(options, `[[`, character(1), "label"), c("Default", "Opus"))
})

fake_model_client <- function(models, set_calls) {
  client <- new.env(parent = emptyenv())
  client$connect <- function() invisible(NULL)
  client$disconnect <- function() invisible(NULL)
  client$get_server_info <- function() {
    list(commands = list(list(name = "review")), output_styles = list(), models = models)
  }
  client$set_model_async <- function(model, timeout_ms = 30000L,
                                     on_fulfilled = NULL, on_rejected = NULL) {
    set_calls(model)
    on_fulfilled(list())
    invisible("model-request")
  }
  client
}

model_handler <- function(models, caller_models = NULL) {
  sent <- character()
  received <- NULL
  client <- fake_model_client(models, function(model) sent <<- c(sent, model))
  testthat::local_mocked_bindings(.new_claude_client = function(options) {
    received <<- options
    client
  }, .env = parent.frame())
  handler <- make_claude_handler(
    options = list(permission_mode = "default", permission_prompt_tool_name = "stdio",
                   include_partial_messages = TRUE),
    session_map_path = tempfile(fileext = ".rds"),
    models = caller_models
  )
  withr::defer(attr(handler, "cleanup")(), envir = parent.frame())
  list(handler = handler, sent = function() sent, received = function() received)
}

run_model_action <- function(handler, value) {
  out <- NULL
  attr(handler, "action_handler")(paste0("model:", value), "t1",
    function(message, status = "ok", value = NULL) out <<- list(status = status, message = message))
  out
}

test_that("warmup publishes the CLI models with commands; set_model gets CLI values unchanged", {
  skip_if_not_installed("ClaudeAgentSDK")
  fx <- model_handler(cli_models_fixture())
  # Before connect: the built-in list.
  static <- attr(fx$handler, "ui_capabilities")$model$options
  expect_identical(vapply(static, `[[`, character(1), "value"),
                   c("default", "haiku", "sonnet", "opus"))
  published <- list()
  attr(fx$handler, "warmup")("t1", on_commands = function(commands, output_styles, models = NULL) {
    published[[length(published) + 1L]] <<- list(commands = commands, models = models)
  })
  expect_length(published, 1L)
  expect_identical(published[[1]]$commands[[1]]$name, "review")
  expect_identical(vapply(published[[1]]$models, `[[`, character(1), "value"),
                   c("default", "opus", "fable", "sonnet", "haiku"))
  expect_identical(published[[1]]$models[[2]]$label, "claude-opus-5.5[1m]")

  # "fable" is only offered by the CLI; it must be accepted and passed verbatim.
  expect_identical(run_model_action(fx$handler, "fable")$status, "ok")
  expect_identical(fx$sent(), "fable")
  expect_identical(run_model_action(fx$handler, "bogus")$status, "error")
})

test_that("a two-argument on_commands callback still works", {
  skip_if_not_installed("ClaudeAgentSDK")
  fx <- model_handler(cli_models_fixture())
  got <- NULL
  attr(fx$handler, "warmup")("t1", on_commands = function(commands, output_styles) got <<- commands)
  expect_identical(got[[1]]$name, "review")
})

test_that("garbage CLI models publish no models and keep the built-in values", {
  skip_if_not_installed("ClaudeAgentSDK")
  fx <- model_handler(list(list(value = 1), "x"))
  published <- NULL
  attr(fx$handler, "warmup")("t1", on_commands = function(commands, output_styles, models = NULL) {
    published <<- list(models = models)
  })
  expect_null(published$models)
  expect_identical(run_model_action(fx$handler, "fable")$status, "error")
  expect_identical(run_model_action(fx$handler, "sonnet")$status, "ok")
})

test_that("an explicit caller models= list wins over the CLI list", {
  skip_if_not_installed("ClaudeAgentSDK")
  fx <- model_handler(cli_models_fixture(), caller_models = c("sonnet", "opus"))
  published <- NULL
  attr(fx$handler, "warmup")("t1", on_commands = function(commands, output_styles, models = NULL) {
    published <<- list(models = models)
  })
  expect_null(published$models)
  expect_identical(vapply(attr(fx$handler, "ui_capabilities")$model$options, `[[`,
                          character(1), "value"), c("default", "sonnet", "opus"))
  expect_identical(run_model_action(fx$handler, "fable")$status, "error")
})

test_that("a current selection the CLI does not offer stays selected", {
  skip_if_not_installed("ClaudeAgentSDK")
  # The CLI list lacks "sonnet"; the thread already uses it.
  fx <- model_handler(cli_models_fixture()[c(1, 2, 3)])
  expect_identical(run_model_action(fx$handler, "sonnet")$status, "ok")
  published <- NULL
  attr(fx$handler, "warmup")("t1", on_commands = function(commands, output_styles, models = NULL) {
    published <<- list(models = models)
  })
  expect_false("sonnet" %in% vapply(published$models, `[[`, character(1), "value"))
  # R does not switch the thread (a reconnect keeps sonnet); the picker marks it
  # "(not offered by the CLI)" (srcjs/model-options.ts).
  attr(fx$handler, "reset_clients")()
  attr(fx$handler, "warmup")("t1")
  expect_identical(fx$received()$model, "sonnet")
  expect_identical(fx$sent(), "sonnet")
})

test_that("server-commands carries models only when the backend sends them", {
  sent <- list()
  handler <- function(message, on_chunk, on_done, on_commands = NULL, ...) {
    on_commands(list(), list(), models = list(list(value = "opus", label = "Opus")))
    on_commands(list(), list())
    on_done()
  }
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = handler)
  }, {
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input = list(text = "hi", threadId = "t1", runId = "r1",
                                        attachments = list(), ts = 1))
    for (i in seq_len(100L)) {
      later::run_now(0.01)
      session$flushReact()
      if (any(vapply(sent, function(x) identical(x$type, "chat_input:done"), logical(1)))) break
    }
  })
  cmds <- Filter(function(x) identical(x$type, "chat_input:server-commands"), sent)
  expect_length(cmds, 2L)
  expect_identical(cmds[[1]]$message$models[[1]]$value, "opus")
  expect_false("models" %in% names(cmds[[2]]$message))
})

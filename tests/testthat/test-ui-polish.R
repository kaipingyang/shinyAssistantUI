# Plan 186: OPT-018 (dark temporarily disabled) and OPT-019 (backend agent label).

polish_handler <- function(message, on_chunk, on_done, ...) on_done()

polish_dark_config <- function(dark_mode) {
  out <- NULL
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = polish_handler, dark_mode = dark_mode)
  }, {
    out <<- widget_config(output$chat)
  })
  out
}

test_that("dark_mode TRUE and 'auto' render the light theme with a once-per-session warning", {
  .aui_dark_mode_state$warned <- FALSE
  withr::defer(.aui_dark_mode_state$warned <- FALSE)
  expect_warning(cfg <- polish_dark_config(TRUE), "temporarily disabled")
  expect_false(isTRUE(cfg$dark_mode))
  expect_identical(cfg$dark_mode, FALSE)
  # Second request in the same R session: still light, no repeated warning.
  expect_no_warning(cfg <- polish_dark_config("auto"))
  expect_identical(cfg$dark_mode, FALSE)
})

test_that("dark_mode FALSE is unchanged and silent; invalid values still error", {
  .aui_dark_mode_state$warned <- FALSE
  withr::defer(.aui_dark_mode_state$warned <- FALSE)
  expect_no_warning(cfg <- polish_dark_config(FALSE))
  expect_identical(cfg$dark_mode, FALSE)
  expect_error(polish_dark_config("dark"), "dark_mode")
})

test_that("the Kiro shell handler names its agent Kiro", {
  handler <- .kiro_shell_handler(adapter = list(), project_for = function(...) NULL)
  expect_identical(attr(handler, "ui_capabilities")$agent_label, "Kiro")
})

test_that("make_claude_handler names its agent Claude", {
  skip_if_not_installed("ClaudeAgentSDK")
  handler <- make_claude_handler(session_map_path = tempfile(fileext = ".rds"))
  expect_identical(attr(handler, "ui_capabilities")$agent_label, "Claude")
})

test_that("agent_label reaches the widget config through the action-handler capabilities", {
  handler <- .kiro_shell_handler(adapter = list(), project_for = function(...) NULL)
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = handler)
  }, {
    expect_identical(widget_config(output$chat)$ui_capabilities$agent_label, "Kiro")
  })
})

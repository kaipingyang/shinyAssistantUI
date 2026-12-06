test_that("the diagnostics writer gets more than 2 s to become ready (busy sessions)", {
  skip_on_os("windows")
  dir <- withr::local_tempdir()
  ready <- file.path(dir, "writer.ready")
  # The ready file appears after 2.5 s, as when loading the package is slow.
  maker <- processx::process$new("sh", c("-c", paste("sleep 2.5; touch", shQuote(ready))))
  withr::defer(if (maker$is_alive()) maker$kill())
  alive <- list(is_alive = function() TRUE)
  expect_true(shinyAssistantUI:::.wait_for_isolated_ready(ready, alive))
})

test_that("the ready wait honours its option and stops for a dead writer", {
  dir <- withr::local_tempdir()
  ready <- file.path(dir, "never.ready")
  withr::local_options(shinyAssistantUI.diagnostics_ready_timeout = 0.2)
  started <- Sys.time()
  expect_false(shinyAssistantUI:::.wait_for_isolated_ready(ready, list(is_alive = function() TRUE)))
  expect_lt(as.numeric(difftime(Sys.time(), started, units = "secs")), 2)
  expect_false(shinyAssistantUI:::.wait_for_isolated_ready(ready, list(is_alive = function() FALSE)))
})

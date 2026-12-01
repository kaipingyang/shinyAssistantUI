# OPT-023: runs last in a single-process suite (test_dir sorts files). Any
# earlier file that leaves a self-rescheduling `later` timer (an uncleaned Claude
# handler / addin app, an uncancelled ticker) makes shiny::testServer()'s
# session$getOutput() spin forever, because shiny waits for an empty later loop.
# Clean up with local_claude_handler() / attr(app, "shinyAssistantUI_cleanup").
test_that("no test file leaves a recurring timer on the global later loop", {
  skip_if_not_installed("later")
  deadline <- Sys.time() + 15
  while (!later::loop_empty() && Sys.time() < deadline) later::run_now(0.05)
  expect_true(later::loop_empty())
})

test_that("local_claude_handler cleans up its handler when the frame exits", {
  cleaned <- 0L
  local_mocked_bindings(make_claude_handler = function(...) {
    handler <- function(...) NULL
    attr(handler, "cleanup") <- function() cleaned <<- cleaned + 1L
    handler
  })
  build <- function() {
    local_claude_handler(session_map_path = tempfile(fileext = ".rds"))
    expect_identical(cleaned, 0L)
  }
  build()
  expect_identical(cleaned, 1L)
})

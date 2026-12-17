# 0.5.8.9056: rstudioapi IPC from the Background Job has a bounded wait, asks
# isAvailable() once per Job, and reads the editor context once per send.
# Every test uses its own temporary IPC files: no test reaches a real RStudio.

local_fake_ipc <- function(env = parent.frame()) {
  dir <- withr::local_tempdir("aui-ide-ipc-", .local_envir = env)
  withr::local_envvar(c(
    RSTUDIOAPI_IPC_REQUESTS_FILE = file.path(dir, "request.rds"),
    RSTUDIOAPI_IPC_RESPONSE_FILE = file.path(dir, "response.rds"),
    RSTUDIOAPI_IPC_SHARED_SECRET = "test-secret"
  ), .local_envir = env)
  .addin_ide_reset()
  withr::defer(.addin_ide_reset(), envir = env)
  dir
}

fake_ctx <- function(path = "", contents = character(), row = 2, text = "") {
  structure(list(
    id = "doc-1", path = path, contents = contents,
    selection = rstudioapi:::as.document_selection(list(list(range = c(row, 1, row, 1), text = text)))
  ), class = "document_context")
}

test_that("a silent IDE costs one bounded wait, then the cooldown skips it", {
  skip_if_not_installed("rstudioapi")
  local_fake_ipc()
  withr::local_options(shinyAssistantUI.ide_timeout_secs = 0.3,
                       shinyAssistantUI.ide_slow_cooldown_secs = 30)
  provider <- .addin_ide_context_provider(reuse_secs = 0)
  t0 <- Sys.time()
  expect_null(provider("t1", "/proj"))
  first <- as.numeric(difftime(Sys.time(), t0, units = "secs"))
  # rstudioapi's own default would wait 10 s for each of several round trips.
  expect_lt(first, 0.8)
  expect_true(.addin_ide_slow())
  t1 <- Sys.time()
  expect_null(provider("t1", "/proj"))
  expect_lt(as.numeric(difftime(Sys.time(), t1, units = "secs")), 0.1)
  # The rstudioapi option is restored after the bounded call.
  expect_null(getOption("rstudioapi.remote.timeout"))
})

test_that("a late answer to a timed-out request is removed before the next call", {
  skip_if_not_installed("rstudioapi")
  dir <- local_fake_ipc()
  response <- file.path(dir, "response.rds")
  saveRDS("stale", response)
  withr::local_options(shinyAssistantUI.ide_timeout_secs = 0.2)
  value <- .addin_ide_call("ide_context", function() {
    if (file.exists(response)) "read stale" else "fresh"
  })
  expect_identical(value, "fresh")
})

test_that("isAvailable is asked once per Job; a timeout is not cached", {
  skip_if_not_installed("rstudioapi")
  local_fake_ipc()
  calls <- 0L
  answer <- "timeout"
  local_mocked_bindings(isAvailable = function(...) {
    calls <<- calls + 1L
    if (identical(answer, "timeout")) stop("RStudio did not respond to rstudioapi IPC request")
    TRUE
  }, .package = "rstudioapi")
  withr::local_options(shinyAssistantUI.ide_slow_cooldown_secs = 0)
  expect_false(.addin_ide_available())
  answer <- "ok"
  expect_true(.addin_ide_available())
  expect_true(.addin_ide_available())
  expect_true(.addin_ide_available(bounded = TRUE))
  expect_identical(calls, 2L)
})

test_that("outside a Job availability is the local check, uncached", {
  skip_if_not_installed("rstudioapi")
  .addin_ide_reset()
  calls <- 0L
  local_mocked_bindings(isAvailable = function(...) { calls <<- calls + 1L; FALSE },
                        .package = "rstudioapi")
  expect_false(.addin_ide_available())
  expect_false(.addin_ide_available())
  expect_identical(calls, 2L)
})

test_that("provider reads the editor once, saves only a dirty document, keeps the context", {
  skip_if_not_installed("rstudioapi")
  local_fake_ipc()
  file <- withr::local_tempfile(fileext = ".R")
  writeLines(c("a <- 1", "b <- 2", "c <- 3"), file)
  contents <- c("a <- 1", "b <- 2", "c <- 3")
  reads <- 0L; saves <- 0L
  local_mocked_bindings(
    isAvailable = function(...) TRUE,
    getSourceEditorContext = function(...) { reads <<- reads + 1L; fake_ctx(file, contents, 2, "b <- 2") },
    documentSave = function(id) { saves <<- saves + 1L; TRUE },
    .package = "rstudioapi"
  )
  now <- 100
  provider <- .addin_ide_context_provider(clock = function() now)
  ctx <- provider("t1", dirname(file))
  expect_identical(ctx$path, file)
  expect_identical(ctx$selection, "b <- 2")
  expect_identical(ctx$first_line, 2)
  expect_identical(reads, 1L)
  expect_identical(saves, 0L)          # buffer equals disk: no save round trip
  # Preview and submit in the same moment share one reading.
  expect_identical(provider("t1", dirname(file)), ctx)
  expect_identical(reads, 1L)
  # A different thread, or later, reads again; an edited buffer is saved.
  contents <- c("a <- 1", "b <- 20", "c <- 3")
  now <- 102
  provider("t1", dirname(file))
  expect_identical(reads, 2L)
  expect_identical(saves, 1L)
  provider("t2", dirname(file))
  expect_identical(reads, 3L)
  expect_identical(saves, 2L)
})

test_that("a buffer with a trailing empty line matches the file; untitled is never saved", {
  file <- withr::local_tempfile(fileext = ".R")
  writeLines(c("x", "y"), file)
  expect_true(.addin_doc_matches_disk(list(path = file, contents = c("x", "y"))))
  expect_true(.addin_doc_matches_disk(list(path = file, contents = c("x", "y", ""))))
  expect_false(.addin_doc_matches_disk(list(path = file, contents = c("x", "z"))))
  expect_false(.addin_doc_matches_disk(list(path = file.path(tempdir(), "missing.R"),
                                            contents = "x")))
  expect_false(.addin_doc_matches_disk(list(path = "", contents = "x")))
})

test_that("the addin wires the bounded provider and no direct isAvailable remains", {
  for (fn in c(".addin_files_pane_navigate", ".addin_send_to_console", ".addin_project",
               ".addin_show_edit_markers", ".addin_save_dirty_docs", ".addin_editor_context")) {
    text <- paste(deparse(get(fn, envir = asNamespace("shinyAssistantUI"))), collapse = "\n")
    expect_false(grepl("rstudioapi::isAvailable", text, fixed = TRUE), info = fn)
  }
})

test_that("automatic reveal is skipped while the IDE is slow; a click still opens", {
  skip_if_not_installed("rstudioapi")
  local_fake_ipc()
  project <- withr::local_tempdir("aui-reveal-")
  writeLines("x", file.path(project, "a.R"))
  navigated <- 0L
  local_mocked_bindings(
    getSourceEditorContext = function(...) list(path = ""),
    navigateToFile = function(...) { navigated <<- navigated + 1L; TRUE },
    .package = "rstudioapi"
  )
  .addin_ide_state$slow_until <- .addin_ide_clock() + 60
  expect_false(.addin_open_file("a.R", project = project, focus = FALSE))
  expect_identical(navigated, 0L)
  expect_true(.addin_open_file("a.R", project = project, focus = TRUE))
  expect_identical(navigated, 1L)
})

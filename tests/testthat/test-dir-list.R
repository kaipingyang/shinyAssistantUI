# 0.5.8.9050: a folder reference's eye lists one level of the folder in the Files
# tab (stat only, never reads file contents), and "Show in Files pane" brings the
# RStudio Files pane to the front after navigating it.

local_list_fixture <- function(env = parent.frame()) {
  root <- normalizePath(tempfile("dir-list-"), winslash = "/", mustWork = FALSE)
  project <- file.path(root, "project")
  outside <- file.path(root, "outside")
  dir.create(file.path(outside, "sub"), recursive = TRUE)
  dir.create(project, recursive = TRUE)
  dir.create(file.path(root, ".ssh"))
  writeLines("a,b", file.path(outside, "B.csv"))
  writeLines("x", file.path(outside, "a.txt"))
  writeLines("SECRET=1", file.path(outside, ".env"))
  writeLines("k", file.path(outside, "credentials"))
  withr::defer(unlink(root, recursive = TRUE), envir = env)
  list(root = root, project = project, outside = outside)
}

test_that("a folder lists one level sorted by name with size and time", {
  fx <- local_list_fixture()
  out <- .dir_list_read(paste0(fx$outside, "/"), fx$project)
  expect_true(out$ok)
  expect_identical(out$resolvedPath, normalizePath(fx$outside, winslash = "/"))
  names <- vapply(out$entries, `[[`, "", "name")
  expect_identical(names, c("a.txt", "B.csv", "credentials", "sub"))
  sub <- out$entries[[4L]]
  expect_true(sub$dir)
  expect_null(sub$size)
  a <- out$entries[[1L]]
  expect_false(a$dir)
  expect_identical(a$size, 2)
  expect_true(is.numeric(a$mtime) && a$mtime > 1e12)
  # Files that hold credentials are listed but marked, so the page never previews them.
  expect_true(out$entries[[3L]]$sensitive)
  expect_null(a$sensitive)
  expect_identical(out$total, 4L)
  expect_false(out$truncated)
})

test_that("listing never reads file contents (stat only)", {
  fx <- local_list_fixture()
  locked <- file.path(fx$outside, "a.txt")
  Sys.chmod(locked, "0000")
  withr::defer(Sys.chmod(locked, "0644"))
  out <- .dir_list_read(fx$outside, fx$project)
  expect_true(out$ok)
  expect_identical(out$entries[[1L]]$size, 2)
})

test_that("at most max_entries are returned, marked truncated with the total", {
  fx <- local_list_fixture()
  many <- file.path(fx$root, "many"); dir.create(many)
  file.create(file.path(many, sprintf("f%03d", 1:12)))
  out <- .dir_list_read(many, fx$project, max_entries = 5L)
  expect_length(out$entries, 5L)
  expect_identical(vapply(out$entries, `[[`, "", "name"), sprintf("f%03d", 1:5))
  expect_identical(out$total, 12L)
  expect_true(out$truncated)
})

test_that("credential folders, files, missing and invalid paths are refused", {
  fx <- local_list_fixture()
  expect_identical(.dir_list_read(file.path(fx$root, ".ssh"), fx$project)$error, "sensitive")
  expect_identical(.dir_list_read(file.path(fx$outside, "a.txt"), fx$project)$error, "not_a_folder")
  expect_identical(.dir_list_read(file.path(fx$root, "nope"), fx$project)$error, "not_found")
  expect_identical(.dir_list_read("a\nb", fx$project)$error, "invalid_path")
  expect_identical(.dir_list_read(NA_character_, fx$project)$error, "invalid_path")
  # A relative folder must stay inside the project.
  dir.create(file.path(fx$project, "R"))
  expect_true(.dir_list_read("R/", fx$project)$ok)
  expect_identical(.dir_list_read("../outside/", fx$project)$error, "outside_project")
  expect_identical(.dir_list_read("R/", NULL)$error, "no_project")
})

test_that("the server answers op = list on the file-preview channel when enabled", {
  fx <- local_list_fixture()
  sent <- list()
  config <- NULL
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL, working_dir = fx$project,
                      on_open_file = function(...) TRUE, on_reveal_file = function(...) TRUE,
                      file_preview_reader = function(path, ...) list(ok = FALSE, error = "unused"))
  }, {
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    config <<- widget_config(output$chat)$dir_list_protocol
    session$setInputs(chat_input_file_preview = list(
      version = 1L, requestId = "r1", threadId = "t", path = fx$outside, op = "list"))
  })
  expect_identical(config, 1L)
  reply <- Filter(function(f) identical(f$type, "chat_input:file-preview"), sent)[[1L]]$message
  expect_identical(reply$requestId, "r1")
  expect_true(reply$ok)
  expect_identical(reply$kind, "dir")
  expect_length(reply$entries, 4L)
})

test_that("without folder references there is no listing", {
  fx <- local_list_fixture()
  config <- "unset"
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL, working_dir = fx$project,
                      file_preview_reader = function(path, ...) list(ok = FALSE, error = "unused"))
  }, {
    session$flushReact()
    config <<- widget_config(output$chat)$dir_list_protocol
  })
  expect_null(config)
})

test_that("Show in Files pane navigates, then brings the Files pane to the front", {
  fx <- local_list_fixture()
  calls <- character()
  testthat::local_mocked_bindings(
    isAvailable = function(...) TRUE,
    filesPaneNavigate = function(path) { calls <<- c(calls, paste("navigate", path)); invisible(path) },
    executeCommand = function(commandId, quiet = FALSE) { calls <<- c(calls, paste("command", commandId)); invisible(NULL) },
    .package = "rstudioapi"
  )
  expect_true(.addin_reveal_file(paste0(fx$outside, "/"), fx$project))
  expect_identical(calls, c(paste("navigate", normalizePath(fx$outside, winslash = "/")), "command activateFiles"))
  # Following the working folder (Sync Files pane) must not take the pane away from the addin.
  calls <- character()
  expect_true(.addin_files_pane_navigate(fx$outside))
  expect_identical(calls, paste("navigate", fx$outside))
})

test_that("a failed navigation does not activate the Files pane", {
  fx <- local_list_fixture()
  calls <- character()
  testthat::local_mocked_bindings(
    isAvailable = function(...) TRUE,
    filesPaneNavigate = function(path) stop("RStudio did not respond to rstudioapi IPC request"),
    executeCommand = function(commandId, quiet = FALSE) { calls <<- c(calls, commandId); invisible(NULL) },
    .package = "rstudioapi"
  )
  expect_false(.addin_files_pane_navigate(fx$outside, activate = TRUE))
  expect_identical(calls, character())
})

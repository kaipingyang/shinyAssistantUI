# 0.5.8.9003 (LOCAL-016): file preview reader for the right-hand Files tab.

local_project <- function(env = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = env)
  normalizePath(dir, winslash = "/", mustWork = TRUE)
}

test_that("a text file inside the project is read with its line count", {
  project <- local_project()
  writeLines(c("library(shiny)", "", "x <- 1"), file.path(project, "app.R"))
  out <- shinyAssistantUI:::.file_preview_read("app.R", project)
  expect_true(out$ok)
  expect_identical(out$kind, "text")
  expect_identical(out$content, "library(shiny)\n\nx <- 1\n")
  expect_identical(out$lines, 3L)
  expect_false(out$truncated)
  expect_identical(out$resolvedPath, file.path(project, "app.R"))
})

test_that("files outside the project are previewed (Workspace edits other projects)", {
  project <- local_project()
  outside <- withr::local_tempfile(fileext = ".R")
  writeLines("x <- 1", outside)
  out <- shinyAssistantUI:::.file_preview_read(outside, project)
  expect_true(out$ok)
  expect_identical(out$content, "x <- 1\n")
  out2 <- shinyAssistantUI:::.file_preview_read("../does-not-exist.R", project)
  expect_false(out2$ok)
  expect_identical(out2$error, "not_found")
})

test_that("files that commonly hold credentials are never read", {
  project <- local_project()
  dir.create(file.path(project, ".ssh"))
  for (name in c(".Renviron", ".bashrc", ".env", ".env.local", "id_ed25519", "server.pem",
                 ".git-credentials", "credentials.json", file.path(".ssh", "config"))) {
    writeLines("TOKEN=secret", file.path(project, name))
    out <- shinyAssistantUI:::.file_preview_read(name, project)
    expect_false(out$ok, info = name)
    expect_identical(out$error, "sensitive", info = name)
    expect_null(out$content)
  }
  writeLines("ok", file.path(project, "environment.R"))
  expect_true(shinyAssistantUI:::.file_preview_read("environment.R", project)$ok)
})

test_that("a symlink to a credentials file is refused", {
  skip_on_os("windows")
  project <- local_project()
  target <- file.path(withr::local_tempdir(), ".Renviron")
  writeLines("TOKEN=secret", target)
  file.symlink(target, file.path(project, "link.txt"))
  out <- shinyAssistantUI:::.file_preview_read("link.txt", project)
  expect_false(out$ok)
  expect_true(out$error %in% c("sensitive", "not_found"))
  expect_null(out$content)
})

test_that("large text files are truncated by lines and bytes and say so", {
  project <- local_project()
  writeLines(sprintf("line %d", 1:50), file.path(project, "big.txt"))
  out <- shinyAssistantUI:::.file_preview_read("big.txt", project, max_lines = 10L)
  expect_true(out$ok)
  expect_true(out$truncated)
  expect_identical(out$lines, 10L)
  expect_identical(out$totalLines, 50L)
  out2 <- shinyAssistantUI:::.file_preview_read("big.txt", project, max_bytes = 40L)
  expect_true(out2$truncated)
  expect_lte(nchar(out2$content, type = "bytes"), 40L)
})

test_that("binary files are not returned as text", {
  project <- local_project()
  writeBin(as.raw(c(0x00, 0x01, 0x02, 0xff, 0x00)), file.path(project, "data.bin"))
  out <- shinyAssistantUI:::.file_preview_read("data.bin", project)
  expect_true(out$ok)
  expect_identical(out$kind, "binary")
  expect_null(out$content)
})

test_that("small images come back as a data URI, large ones do not", {
  project <- local_project()
  png <- as.raw(c(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, rep(0x00, 20)))
  writeBin(png, file.path(project, "plot.png"))
  out <- shinyAssistantUI:::.file_preview_read("plot.png", project)
  expect_identical(out$kind, "image")
  expect_match(out$dataUri, "^data:image/png;base64,")
  out2 <- shinyAssistantUI:::.file_preview_read("plot.png", project, max_image_bytes = 4L)
  expect_identical(out2$kind, "too_large")
  expect_null(out2$dataUri)
})

test_that("missing paths and bad input give an explicit error", {
  project <- local_project()
  expect_identical(shinyAssistantUI:::.file_preview_read("nope.R", project)$error, "not_found")
  expect_identical(shinyAssistantUI:::.file_preview_read(NA_character_, project)$error, "invalid_path")
  expect_identical(shinyAssistantUI:::.file_preview_read("a.R", NULL)$error, "no_project")
})

test_that("assistantUIServer answers file-preview requests by requestId", {
  project <- local_project()
  writeLines("x <- 1", file.path(project, "app.R"))
  sent <- list()
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL, working_dir = project,
                      file_preview_reader = function(path, thread_id = NULL, project = NULL) {
                        shinyAssistantUI:::.file_preview_read(path, project)
                      })
  }, {
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    expect_identical(widget_config(output$chat)$file_preview_protocol, 1L)
    session$setInputs(chat_input_file_preview = list(
      version = 1L, requestId = "fp-1", threadId = "t1", project = project, path = "app.R"))
    session$flushReact()
    expect_warning(session$setInputs(chat_input_file_preview = list(
      version = 1L, requestId = "fp-bad", threadId = "t1", path = "a\nb")), "Invalid file-preview request")
  })
  hits <- Filter(function(x) identical(x$type, "chat_input:file-preview"), sent)
  expect_length(hits, 1L)
  expect_identical(hits[[1]]$message$requestId, "fp-1")
  expect_identical(hits[[1]]$message$threadId, "t1")
  expect_true(hits[[1]]$message$ok)
  expect_identical(hits[[1]]$message$content, "x <- 1\n")
})

test_that("a page request passes the cursor to the reader and checks it", {
  project <- local_project()
  writeLines(c("a,b", sprintf("%d,%d", 1:150, 1:150)), file.path(project, "x.csv"))
  sent <- list()
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL, working_dir = project,
                      file_preview_reader = function(path, thread_id = NULL, project = NULL, cursor = NULL) {
                        shinyAssistantUI:::.file_preview_read(path, project, cursor = cursor)
                      })
  }, {
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_file_preview = list(
      version = 1L, requestId = "fp-p", threadId = "t1", project = project, path = "x.csv"))
    session$flushReact()
    cursor <- sent[[length(sent)]]$message$table$nextCursor
    session$setInputs(chat_input_file_preview = list(
      version = 1L, requestId = "fp-p2", threadId = "t1", project = project, path = "x.csv",
      op = "page", cursor = cursor))
    session$flushReact()
    expect_warning(session$setInputs(chat_input_file_preview = list(
      version = 1L, requestId = "fp-p3", threadId = "t1", path = "x.csv", op = "page", cursor = "9")),
      "Invalid file-preview request")
    expect_warning(session$setInputs(chat_input_file_preview = list(
      version = 1L, requestId = "fp-p4", threadId = "t1", path = "x.csv", op = "nope")),
      "Invalid file-preview request")
  })
  hits <- Filter(function(x) identical(x$type, "chat_input:file-preview"), sent)
  expect_length(hits, 2L)
  expect_identical(hits[[2]]$message$requestId, "fp-p2")
  expect_identical(hits[[2]]$message$kind, "page")
  expect_identical(hits[[2]]$message$table$rows[1, ], c("101", "101"))
})

test_that("a page request to a reader without a cursor argument is answered, not misread", {
  sent <- list()
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL,
                      file_preview_reader = function(path, thread_id = NULL, project = NULL) stop("not called"))
  }, {
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_file_preview = list(
      version = 1L, requestId = "fp-u", threadId = "t1", path = "x.csv", op = "page", cursor = 10))
    session$flushReact()
  })
  hits <- Filter(function(x) identical(x$type, "chat_input:file-preview"), sent)
  expect_length(hits, 1L)
  expect_identical(hits[[1]]$message$error, "paging_unsupported")
})

test_that("a reader error is sent back, never swallowed", {
  sent <- list()
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL,
                      file_preview_reader = function(path, ...) stop("disk gone"))
  }, {
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_file_preview = list(
      version = 1L, requestId = "fp-2", threadId = "t1", path = "app.R"))
    session$flushReact()
  })
  hits <- Filter(function(x) identical(x$type, "chat_input:file-preview"), sent)
  expect_length(hits, 1L)
  expect_false(hits[[1]]$message$ok)
  expect_identical(hits[[1]]$message$error, "read_failed")
  expect_match(hits[[1]]$message$detail, "disk gone")
})

test_that("without a reader no preview protocol is advertised", {
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL)
  }, {
    session$flushReact()
    expect_null(widget_config(output$chat)$file_preview_protocol)
  })
})

test_that("the config advertises the preview protocol only with a reader", {
  expect_identical(shinyAssistantUI:::.file_preview_config(function(...) NULL), 1L)
  expect_null(shinyAssistantUI:::.file_preview_config(NULL))
})

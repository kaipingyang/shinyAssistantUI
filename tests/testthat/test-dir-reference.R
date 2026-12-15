# 0.5.8.9046: inline folder references (`R/`, `~/runs/old/`, `/tmp/build`).

local_dir_fixture <- function(env = parent.frame()) {
  root <- normalizePath(tempfile("dir-ref-"), winslash = "/", mustWork = FALSE)
  home <- file.path(root, "home")
  project <- file.path(root, "project")
  dir.create(file.path(project, "R", "sub"), recursive = TRUE)
  dir.create(file.path(project, ".github", "workflows"), recursive = TRUE)
  dir.create(file.path(home, "runs", "old_1"), recursive = TRUE)
  dir.create(file.path(home, ".ssh"), recursive = TRUE)
  dir.create(file.path(home, ".gnupg", "private"), recursive = TRUE)
  dir.create(file.path(root, "outside"), recursive = TRUE)
  file.create(file.path(project, "R", "app.R"), file.path(home, "runs", "script"))
  withr::defer(unlink(root, recursive = TRUE), envir = env)
  withr::local_envvar(HOME = home, .local_envir = env)
  list(root = root, home = home, project = project)
}

test_that("folder candidates follow the same shape rules as the page", {
  for (path in c("R/", "tests/testthat/", "~/runs/old_1/", "/tmp/build", "~/.config", "~/", "docs/v1.2/")) {
    expect_true(.addin_dir_ref_shape(path), info = path)
  }
  for (path in c("1.5", "e.g", "and/or", "R", "a/b/c", "/tmp/a.R", "~/notes.txt", "/", "./", "../",
                 "../x/", "a/../b/", "//srv/x/", "$HOME/x/", "src/*/", "a b/", "", NA_character_)) {
    expect_false(.addin_dir_ref_shape(path), info = path)
  }
  expect_false(.addin_dir_ref_shape(c("R/", "x/")))
  expect_false(.addin_dir_ref_shape(1))
})

test_that("folders inside the project and absolute or ~/ folders are confirmed by stat only", {
  fx <- local_dir_fixture()
  real <- function(...) normalizePath(file.path(...), winslash = "/")
  expect_identical(.addin_resolve_dir_path("R/", fx$project), real(fx$project, "R"))
  expect_identical(.addin_resolve_dir_path("R/sub/", fx$project), real(fx$project, "R", "sub"))
  expect_identical(.addin_resolve_dir_path("~/runs/old_1/", fx$project), real(fx$home, "runs", "old_1"))
  expect_identical(.addin_resolve_dir_path(file.path(fx$root, "outside"), fx$project), real(fx$root, "outside"))
  expect_identical(.addin_resolve_dir_path(paste0(fx$project, "/"), fx$project), real(fx$project))
  # A project's dot folder is fine; only credential folders are refused.
  expect_identical(.addin_resolve_dir_path(".github/workflows/", fx$project), real(fx$project, ".github", "workflows"))
  expect_null(.addin_resolve_dir_path("missing/", fx$project))
  expect_null(.addin_resolve_dir_path("R/app.R/", fx$project))
  expect_null(.addin_resolve_dir_path("~/runs/script", fx$project))
  expect_null(.addin_resolve_dir_path("and/or", fx$project))
})

test_that("relative folders must stay inside the project", {
  fx <- local_dir_fixture()
  expect_null(.addin_resolve_dir_path("../outside/", fx$project))
  expect_null(.addin_resolve_dir_path("R/../../outside/", fx$project))
  expect_null(.addin_resolve_dir_path("R/", NULL))
  link <- file.path(fx$project, "escape")
  if (isTRUE(file.symlink(file.path(fx$root, "outside"), link))) {
    expect_null(.addin_resolve_dir_path("escape/", fx$project))
  }
})

test_that("credential folders such as .ssh and .gnupg are never confirmed", {
  fx <- local_dir_fixture()
  expect_null(.addin_resolve_dir_path("~/.ssh/", fx$project))
  expect_null(.addin_resolve_dir_path("~/.ssh", fx$project))
  expect_null(.addin_resolve_dir_path("~/.gnupg/private/", fx$project))
  expect_null(.addin_resolve_dir_path(file.path(fx$home, ".gnupg"), fx$project))
})

test_that("a reference resolves as a file first, then as a folder", {
  fx <- local_dir_fixture()
  expect_identical(.addin_resolve_reference("R/app.R", fx$project),
                   normalizePath(file.path(fx$project, "R", "app.R"), winslash = "/"))
  # An extensionless absolute path that is a file opens as a file.
  expect_identical(.addin_resolve_reference("~/runs/script", fx$project),
                   normalizePath(file.path(fx$home, "runs", "script"), winslash = "/"))
  expect_identical(.addin_resolve_reference("R/", fx$project),
                   normalizePath(file.path(fx$project, "R"), winslash = "/"))
  expect_null(.addin_resolve_reference("R", fx$project))
})

test_that("Show in Files pane navigates to a confirmed folder", {
  fx <- local_dir_fixture()
  went <- character()
  nav <- function(path) { went <<- c(went, path); TRUE }
  expect_true(.addin_reveal_file("~/runs/old_1/", fx$project, navigate = nav))
  expect_false(.addin_reveal_file("~/.ssh/", fx$project, navigate = nav))
  expect_false(.addin_reveal_file("../outside/", fx$project, navigate = nav))
  expect_identical(went, normalizePath(file.path(fx$home, "runs", "old_1"), winslash = "/"))
})

test_that("the server confirms folders with kind and project path only when a route exists", {
  fx <- local_dir_fixture()
  run <- function(..., paths) {
    sent <- list()
    config <- NULL
    shiny::testServer(function(input, output, session) {
      assistantUIServer("chat", handler = function(...) NULL, working_dir = fx$project,
                        on_open_file = function(...) TRUE, ...)
    }, {
      session$sendCustomMessage <- function(type, message) {
        sent[[length(sent) + 1L]] <<- list(type = type, message = message)
      }
      session$flushReact()
      config <<- widget_config(output$chat)$dir_reference
      session$setInputs(chat_input_resolve_files = list(
        version = 1L, requestId = "dirs", threadId = "t", paths = as.list(paths)))
      for (i in seq_len(40L)) {
        later::run_now(0.01)
        session$flushReact()
        if (any(vapply(sent, function(f) identical(f$type, "chat_input:file-references"), logical(1)))) break
      }
    })
    frame <- Filter(function(f) identical(f$type, "chat_input:file-references"), sent)
    list(config = config, files = frame[[1L]]$message$files)
  }
  real <- function(...) normalizePath(file.path(...), winslash = "/")
  out <- run(on_reveal_file = function(...) TRUE,
             paths = c("R/", "~/runs/old_1/", "R/app.R", "~/.ssh/", "../outside/", paste0(fx$project, "/")))
  expect_true(out$config)
  expect_identical(out$files, list(
    list(path = "R/", resolvedPath = real(fx$project, "R"), kind = "dir", projectPath = "R"),
    list(path = "~/runs/old_1/", resolvedPath = real(fx$home, "runs", "old_1"), kind = "dir"),
    list(path = "R/app.R", resolvedPath = real(fx$project, "R", "app.R")),
    list(path = "~/.ssh/", resolvedPath = NULL),
    list(path = "../outside/", resolvedPath = NULL),
    list(path = paste0(fx$project, "/"), resolvedPath = real(fx$project), kind = "dir", projectPath = "")
  ))
  # Without the Files pane or the Project tab nothing could show a folder.
  out <- run(paths = c("R/", "R/app.R"))
  expect_null(out$config)
  expect_identical(out$files, list(
    list(path = "R/", resolvedPath = NULL),
    list(path = "R/app.R", resolvedPath = real(fx$project, "R", "app.R"))
  ))
})

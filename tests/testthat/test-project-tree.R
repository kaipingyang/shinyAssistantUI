# 0.5.8.9011: one-level directory lister and filename filter for the Project tab.

tree_project <- function(env = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = env)
  normalizePath(dir, winslash = "/", mustWork = TRUE)
}
touch <- function(root, ...) {
  for (rel in c(...)) {
    path <- file.path(root, rel)
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
    writeLines("x", path)
  }
}
entry_names <- function(out) vapply(out$entries, function(e) e$name, character(1))
entry_by_name <- function(out, name) Filter(function(e) identical(e$name, name), out$entries)[[1L]]
lister <- function(...) shinyAssistantUI:::.project_tree_list(..., git_timeout = 5)

test_that("one level is listed with directories first and names case-insensitive", {
  root <- tree_project()
  touch(root, "b.R", "A.R", "c.txt", "zdir/inner.R", "Bdir/x.R", "adir/deep/y.R")
  out <- lister(root, "")
  expect_true(out$ok)
  expect_identical(out$root, root)
  expect_identical(entry_names(out), c("adir", "Bdir", "zdir", "A.R", "b.R", "c.txt"))
  expect_identical(entry_by_name(out, "adir")$type, "dir")
  expect_identical(entry_by_name(out, "b.R")$type, "file")
  expect_identical(entry_by_name(out, "b.R")$size, 2)
  expect_null(entry_by_name(out, "adir")$size)
  sub <- lister(root, "adir")
  expect_identical(entry_names(sub), "deep")
  expect_identical(sub$entries[[1L]]$path, "adir/deep")
  expect_null(out$nextCursor)
})

test_that("listings carry the modification times in ms from the same stat (0.5.8.9055)", {
  root <- tree_project()
  touch(root, "a.R", "sub/x.R")
  when <- as.POSIXct("2026-03-04 05:06:07", tz = "UTC")
  Sys.setFileTime(file.path(root, "a.R"), when)
  Sys.setFileTime(file.path(root, "sub"), when + 60)
  out <- lister(root, "")
  # One vector parallel to `entries` (cheap to serialise); entries keep their shape.
  expect_length(out$mtimes, length(out$entries))
  expect_equal(out$mtimes[[match("a.R", entry_names(out))]], as.numeric(when) * 1000)
  expect_equal(out$mtimes[[match("sub", entry_names(out))]], (as.numeric(when) + 60) * 1000)
  expect_null(entry_by_name(out, "a.R")$mtime)
  json <- jsonlite::fromJSON(as.character(shiny:::toJSON(out)), simplifyVector = FALSE)
  expect_length(json$mtimes, 2L)
  one <- lister(root, "sub")
  expect_length(jsonlite::fromJSON(as.character(shiny:::toJSON(one)), simplifyVector = FALSE)$mtimes, 1L)
})

test_that("large directories come back in pages with a cursor", {
  root <- tree_project()
  dir.create(file.path(root, "big"))
  file.create(file.path(root, "big", sprintf("f%04d.txt", 1:25)))
  dir.create(file.path(root, "big", "sub"))
  first <- lister(root, "big", page_size = 10L)
  expect_length(first$entries, 10L)
  expect_identical(first$total, 26L)
  expect_identical(first$entries[[1L]]$name, "sub")
  expect_identical(first$nextCursor, 10L)
  second <- lister(root, "big", cursor = first$nextCursor, page_size = 10L)
  expect_identical(second$entries[[1L]]$name, "f0010.txt")
  third <- lister(root, "big", cursor = 20, page_size = 10L)
  expect_length(third$entries, 6L)
  expect_null(third$nextCursor)
  past <- lister(root, "big", cursor = 100, page_size = 10L)
  expect_length(past$entries, 0L)
  expect_identical(lister(root, "big", cursor = -1)$error, "invalid_cursor")
})

test_that("the default page cap is 2000 entries", {
  root <- tree_project()
  dir.create(file.path(root, "many"))
  file.create(file.path(root, "many", sprintf("f%05d", 1:2100)))
  out <- lister(root, "many")
  expect_length(out$entries, 2000L)
  expect_identical(out$nextCursor, 2000L)
})

test_that("heavy, dot and other hidden entries are skipped unless asked for", {
  root <- tree_project()
  touch(root, "app.R", ".gitignore", ".Rprofile", ".hidden.txt", ".github/ci.yml",
        "node_modules/x/index.js", ".Rproj.user/a", "renv/activate.R", "renv/library/p/x",
        "renv/staging/s", "__pycache__/a.pyc", ".quarto/x", "_freeze/x.json", ".venv/bin/py")
  out <- lister(root, "")
  expect_setequal(entry_names(out), c(".github", "renv", ".gitignore", ".Rprofile", "app.R"))
  expect_gt(out$hiddenCount, 0L)
  expect_identical(entry_names(lister(root, "renv")), "activate.R")
  all <- lister(root, "", show_hidden = TRUE)
  expect_true(all(c("node_modules", ".Rproj.user", "_freeze", ".hidden.txt", ".venv") %in% entry_names(all)))
  expect_true(isTRUE(entry_by_name(all, "node_modules")$hidden))
  expect_null(entry_by_name(all, "app.R")$hidden)
  expect_identical(all$hiddenCount, 0L)
  renv_all <- lister(root, "renv", show_hidden = TRUE)
  expect_setequal(entry_names(renv_all), c("library", "staging", "activate.R"))
})

test_that("git-ignored entries are hidden in a repository and marked when shown", {
  skip_if(!nzchar(Sys.which("git")), "git not available")
  root <- tree_project()
  system2("git", c("-C", shQuote(root), "init", "-q"))
  writeLines(c("build/", "*.log", "secret dir/"), file.path(root, ".gitignore"))
  touch(root, "app.R", "debug.log", "build/out.o", "src/keep.R", "src/trace.log", "secret dir/a b.txt")
  out <- lister(root, "")
  expect_true(out$gitFiltered)
  expect_setequal(entry_names(out), c("src", ".gitignore", "app.R"))
  expect_identical(entry_names(lister(root, "src")), "keep.R")
  all <- lister(root, "", show_hidden = TRUE)
  expect_true(isTRUE(entry_by_name(all, "build")$ignored))
  expect_true(isTRUE(entry_by_name(all, "debug.log")$ignored))
  expect_true(isTRUE(entry_by_name(all, "secret dir")$ignored))
  expect_null(entry_by_name(all, "app.R")$ignored)
})

test_that("outside a repository nothing is git-filtered", {
  root <- tree_project()
  withr::local_envvar(GIT_CEILING_DIRECTORIES = dirname(root))
  touch(root, "a.log")
  out <- lister(root, "")
  expect_false(out$gitFiltered)
  expect_identical(entry_names(out), "a.log")
})

test_that("paths must stay inside the project", {
  root <- tree_project()
  touch(root, "a/b.R")
  for (bad in c("../", "..", "a/../..", "/etc", "a/./b", "C:/x", "a\\b", "a\nb")) {
    expect_identical(lister(root, bad)$error, "invalid_path", info = bad)
  }
  expect_identical(lister(root, "missing")$error, "not_found")
  expect_identical(lister(root, "a/b.R")$error, "not_a_directory")
  expect_identical(lister(NULL, "")$error, "no_project")
  expect_identical(lister(file.path(root, "nope"), "")$error, "no_project")
})

test_that("symlinks pointing outside are listed but not followed", {
  skip_on_os("windows")
  root <- tree_project()
  outside <- withr::local_tempdir()
  writeLines("x", file.path(outside, "o.R"))
  touch(root, "real/inner.R")
  file.symlink(outside, file.path(root, "out_dir"))
  file.symlink(file.path(outside, "o.R"), file.path(root, "out_file.R"))
  file.symlink(file.path(root, "real"), file.path(root, "in_dir"))
  file.symlink(file.path(root, "gone"), file.path(root, "broken"))
  out <- lister(root, "")
  od <- entry_by_name(out, "out_dir")
  expect_identical(od$type, "file")
  expect_true(isTRUE(od$link) && isTRUE(od$outside))
  expect_true(isTRUE(entry_by_name(out, "out_file.R")$outside))
  expect_null(entry_by_name(out, "out_file.R")$size)
  inside <- entry_by_name(out, "in_dir")
  expect_identical(inside$type, "dir")
  expect_true(isTRUE(inside$link))
  expect_null(inside$outside)
  expect_true(isTRUE(entry_by_name(out, "broken")$broken))
  expect_identical(lister(root, "out_dir")$error, "outside_project")
  expect_identical(entry_names(lister(root, "in_dir")), "inner.R")
  expect_identical(lister(root, "in_dir")$entries[[1L]]$path, "in_dir/inner.R")
})

test_that("credentials-like files are listed and marked sensitive", {
  root <- tree_project()
  touch(root, ".Renviron", "app.R", "keys/server.pem", "keys/id_ed25519")
  out <- lister(root, "")
  expect_true(isTRUE(entry_by_name(out, ".Renviron")$sensitive))
  expect_null(entry_by_name(out, "app.R")$sensitive)
  keys <- lister(root, "keys")
  expect_true(all(vapply(keys$entries, function(e) isTRUE(e$sensitive), logical(1))))
})

test_that("the filename filter uses the workspace index and drops hidden files", {
  skip_if(!nzchar(Sys.which("git")), "git not available")
  root <- tree_project()
  system2("git", c("-C", shQuote(root), "init", "-q"))
  writeLines("*.log", file.path(root, ".gitignore"))
  touch(root, "R/plot.R", "R/plot_utils.R", "plot.log", ".cache_plot.R", ".github/plot.yml", "notes.md")
  index <- shinyAssistantUI:::.addin_workspace_index(root)
  search <- function(query, kinds, limit) shinyAssistantUI:::.addin_workspace_search(index, query, kinds, limit)
  out <- shinyAssistantUI:::.project_tree_search(root, "plot", search, function() index)
  paths <- vapply(out$entries, function(e) e$path, character(1))
  expect_setequal(paths, c("R/plot.R", "R/plot_utils.R", ".github/plot.yml"))
  expect_identical(Filter(function(e) e$path == "R/plot.R", out$entries)[[1L]]$dir, "R")
  expect_false(out$incomplete)
  all <- shinyAssistantUI:::.project_tree_search(root, "plot", search, function() index, show_hidden = TRUE)
  expect_true("plot.log" %in% vapply(all$entries, function(e) e$path, character(1)))
  empty <- shinyAssistantUI:::.project_tree_search(root, "  ", search, function() index)
  expect_length(empty$entries, 0L)
})

test_that("a capped non-git index is reported as incomplete", {
  root <- tree_project()
  withr::local_envvar(GIT_CEILING_DIRECTORIES = dirname(root))
  file.create(file.path(root, sprintf("f%03d.R", 1:30)))
  index <- shinyAssistantUI:::.addin_workspace_index(root, max_files = 10L)
  expect_true(isTRUE(attr(index, "incomplete")))
  full <- shinyAssistantUI:::.addin_workspace_index(root)
  expect_false(isTRUE(attr(full, "incomplete")))
  search <- function(query, kinds, limit) shinyAssistantUI:::.addin_workspace_search(index, query, kinds, limit)
  out <- shinyAssistantUI:::.project_tree_search(root, "f0", search, function() index)
  expect_true(out$incomplete)
})

test_that("the server answers project-tree requests by requestId", {
  root <- tree_project()
  touch(root, "a.R")
  calls <- list()
  reader <- function(op, path = "", cursor = NULL, show_hidden = FALSE, query = NULL,
                     thread_id = NULL, project = NULL) {
    calls[[length(calls) + 1L]] <<- list(op = op, path = path, project = project, show_hidden = show_hidden)
    shinyAssistantUI:::.project_tree_list(project, path, cursor = cursor, show_hidden = show_hidden)
  }
  sent <- list()
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL, working_dir = root,
      file_preview_reader = function(path, ...) list(ok = FALSE, error = "x"),
      project_tree_reader = reader)
  }, {
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    expect_identical(widget_config(output$chat)$project_tree_protocol, 1L)
    session$setInputs(chat_input_project_tree = list(version = 1L, requestId = "r1", threadId = "t1",
                                                     op = "list", path = "", showHidden = FALSE))
    session$flushReact()
    session$setInputs(chat_input_project_tree = list(version = 1L, requestId = "r2", threadId = "t1",
                                                     op = "list", path = "../x"))
    session$flushReact()
    expect_warning(session$setInputs(chat_input_project_tree = list(
      version = 2L, requestId = "r3", threadId = "t1", op = "list")), "Invalid project-tree request")
  })
  replies <- Filter(function(x) identical(x$type, "chat_input:project-tree"), sent)
  expect_length(replies, 2L)
  expect_identical(replies[[1L]]$message$requestId, "r1")
  expect_true(replies[[1L]]$message$ok)
  expect_identical(replies[[1L]]$message$entries[[1L]]$name, "a.R")
  expect_identical(replies[[2L]]$message$error, "invalid_path")
  expect_identical(calls[[1L]]$project, root)
})

test_that("0.5.8.9044: a filter that finds the index building answers once, when it is built", {
  root <- tree_project()
  touch(root, "R/mod_a.R", "R/mod_b.R")
  built <- FALSE
  ready <- NULL
  search <- function(query, kinds, limit) {
    if (built) return(list(list(kind = "file", path = "R/mod_a.R"), list(kind = "file", path = "R/mod_b.R")))
    structure(list(), indexing = TRUE, when_ready = function(callback) {
      ready <<- callback
      TRUE
    })
  }
  out <- shinyAssistantUI:::.project_tree_search(root, "mod_", search)
  expect_true(out$incomplete)
  expect_true(is.function(attr(out, "when_ready")))
  reader <- function(op, query = NULL, project = NULL, ...) {
    shinyAssistantUI:::.project_tree_search(project, query, search)
  }
  sent <- list()
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL, working_dir = root,
      file_preview_reader = function(path, ...) list(ok = FALSE, error = "x"),
      project_tree_reader = reader)
  }, {
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_project_tree = list(version = 1L, requestId = "s1", threadId = "t1",
                                                     op = "search", query = "mod_"))
    session$flushReact()
    expect_length(Filter(function(x) identical(x$type, "chat_input:project-tree"), sent), 0L)
    built <<- TRUE
    ready()
    # The build already ended (when_ready says FALSE): answered at once.
    built <<- FALSE
    search <<- function(query, kinds, limit) {
      structure(list(), indexing = TRUE, when_ready = function(callback) FALSE)
    }
    session$setInputs(chat_input_project_tree = list(version = 1L, requestId = "s2", threadId = "t1",
                                                     op = "search", query = "mod_"))
    session$flushReact()
  })
  replies <- Filter(function(x) identical(x$type, "chat_input:project-tree"), sent)
  expect_length(replies, 2L)
  expect_identical(replies[[1L]]$message$requestId, "s1")
  expect_identical(vapply(replies[[1L]]$message$entries, `[[`, "", "path"), c("R/mod_a.R", "R/mod_b.R"))
  expect_false(replies[[1L]]$message$incomplete)
  expect_identical(replies[[2L]]$message$requestId, "s2")
  expect_true(replies[[2L]]$message$incomplete)
})

test_that("the Project tab needs the file preview reader", {
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL,
                      project_tree_reader = function(...) list(ok = TRUE))
  }, {
    session$flushReact()
    expect_null(widget_config(output$chat)$project_tree_protocol)
  })
})

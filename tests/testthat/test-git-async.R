# 0.5.8.9048: git children for the branch label and the workspace HEAD do not
# block the main loop (R/addin-workspace.R, `.aui_git_lookup()`).

local_fake_git <- function(script, env = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = env)
  git <- file.path(dir, "git")
  writeLines(c("#!/bin/sh", script), git)
  Sys.chmod(git, "0755")
  withr::local_options(shinyAssistantUI.git_command = git, .local_envir = env)
  rm(list = ls(shinyAssistantUI:::.aui_git_cache, all.names = TRUE),
     envir = shinyAssistantUI:::.aui_git_cache)
  withr::defer(rm(list = ls(shinyAssistantUI:::.aui_git_cache, all.names = TRUE),
                  envir = shinyAssistantUI:::.aui_git_cache), envir = env)
  git
}

spin <- function(seconds, beats = NULL) {
  until <- Sys.time() + seconds
  while (Sys.time() < until) {
    later::run_now(0.02)
    if (!is.null(beats)) beats$t <- c(beats$t, as.numeric(Sys.time()))
  }
}

test_that("a git that hangs 10 s does not hold the main loop", {
  skip_on_os("windows")
  skip_if_not_installed("processx")
  project <- withr::local_tempdir()
  local_fake_git("sleep 10; echo late")
  withr::local_options(shinyAssistantUI.git_timeout_secs = 1.5)
  beats <- new.env()
  beats$t <- as.numeric(Sys.time())
  beat <- function() {
    beats$t <- c(beats$t, as.numeric(Sys.time()))
    if (isTRUE(beats$on)) later::later(beat, 0.1)
  }
  beats$on <- TRUE
  later::later(beat, 0.1)
  started <- Sys.time()
  later::later(function() {
    beats$branch <- shinyAssistantUI:::.addin_git_branch(project)
    beats$head <- shinyAssistantUI:::.addin_git_head(project)
  }, 0.2)
  spin(2.5)
  beats$on <- FALSE
  spin(0.2)
  expect_null(beats$branch)
  expect_identical(beats$head, NA_character_)
  expect_lte(max(diff(beats$t)), 1)
})

test_that("the cached value is used until the slow child answers", {
  skip_on_os("windows")
  skip_if_not_installed("processx")
  project <- withr::local_tempdir()
  flag <- file.path(withr::local_tempdir(), "slow")
  local_fake_git(sprintf(paste(
    'case "$*" in *symbolic-ref*) ;; *) exit 1;; esac',
    'if [ -f "%s" ]; then sleep 0.8; echo feature/new; else echo feature/old; fi', sep = "\n"), flag))
  expect_identical(shinyAssistantUI:::.addin_git_branch(project, wait = 2), "feature/old")
  file.create(flag)
  t0 <- Sys.time()
  expect_identical(shinyAssistantUI:::.addin_git_branch(project), "feature/old")
  expect_lt(as.numeric(difftime(Sys.time(), t0, units = "secs")), 0.6)
  # while the child runs, a second call neither waits nor starts another
  t0 <- Sys.time()
  expect_identical(shinyAssistantUI:::.addin_git_branch(project), "feature/old")
  expect_lt(as.numeric(difftime(Sys.time(), t0, units = "secs")), 0.1)
  spin(1.5)
  entry <- get0(paste("branch", project, sep = "\034"), envir = shinyAssistantUI:::.aui_git_cache)
  expect_identical(entry$value, "feature/new")
  expect_false(isTRUE(entry$pending))
})

test_that("a child past the timeout is killed and the cache kept", {
  skip_on_os("windows")
  skip_if_not_installed("processx")
  project <- withr::local_tempdir()
  flag <- file.path(withr::local_tempdir(), "hang")
  local_fake_git(sprintf(
    'if [ -f "%s" ]; then sleep 30; fi\necho 0123456789abcdef', flag))
  withr::local_options(shinyAssistantUI.git_timeout_secs = 0.8)
  expect_identical(shinyAssistantUI:::.addin_git_head(project, wait = 2), "0123456789abcdef")
  file.create(flag)
  expect_identical(shinyAssistantUI:::.addin_git_head(project), "0123456789abcdef")
  spin(1.5)
  entry <- get0(paste("head", project, sep = "\034"), envir = shinyAssistantUI:::.aui_git_cache)
  expect_identical(entry$value, "0123456789abcdef")
  expect_false(isTRUE(entry$pending))
})

test_that("an unknown HEAD keeps the cached workspace list", {
  cache <- withr::local_tempdir()
  project <- withr::local_tempdir()
  testthat::local_mocked_bindings(
    .addin_git_head = function(project, wait = NULL) NA_character_,
    .addin_workspace_read_entry = function(file, key) list(head = "abc", files = c("a.R", "b.R")),
    .addin_workspace_git_changes = function(...) stop("must not diff"),
    .addin_workspace_files = function(...) stop("must not list"),
    .package = "shinyAssistantUI"
  )
  expect_identical(shinyAssistantUI:::.addin_workspace_files_cached(project, cache), c("a.R", "b.R"))
})

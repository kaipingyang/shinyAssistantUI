# 0.5.8.9020: files changed by commands, found with git at the end of a turn.

skip_if_no_git <- function() {
  skip_if_not_installed("processx")
  skip_if_not_installed("later")
  skip_if(!nzchar(Sys.which("git")) || !nzchar(Sys.which("stat")) || !nzchar(Sys.which("wc")),
          "git, stat and wc are needed")
}

run_check <- function(..., limit = 10) {
  result <- NULL
  .turn_files_check(..., on_done = function(value) result <<- value)
  waited <- Sys.time()
  while (is.null(result) && difftime(Sys.time(), waited, units = "secs") < limit) later::run_now(0.05)
  result
}

git <- function(root, ...) {
  out <- system2("git", c("-C", shQuote(root), ...), stdout = TRUE, stderr = TRUE)
  invisible(out)
}

make_repo <- function() {
  root <- normalizePath(withr::local_tempdir(.local_envir = parent.frame()), winslash = "/")
  git(root, "init", "-q")
  git(root, "config", "user.email", "t@example.com")
  git(root, "config", "user.name", "t")
  dir.create(file.path(root, "R"))
  writeLines(c("a <- 1", "b <- 2", "c <- 3"), file.path(root, "R", "utils.R"))
  writeLines(c("x <- 1"), file.path(root, "R", "old.R"))
  writeLines(c("y <- 1"), file.path(root, "app.R"))
  git(root, "add", ".")
  git(root, "commit", "-q", "-m", "init")
  root
}

age <- function(path, secs = 3600) Sys.setFileTime(path, Sys.time() - secs)

test_that("status parser keeps safe project-relative paths only", {
  fields <- c(" M R/utils.R", "?? new file.R", " D gone.R", "R  to.R", "from.R",
              "?? ../outside.R", "?? /etc/passwd", "?? dir/", "?? a/./b.R", "!! ignored.log")
  raw <- unlist(lapply(fields, function(f) c(charToRaw(f), as.raw(0L))))
  status <- .turn_files_parse_status(raw)
  expect_equal(status$path, c("R/utils.R", "new file.R", "to.R"))
  expect_equal(status$untracked, c(FALSE, TRUE, FALSE))
})

test_that("excluded paths map absolute and relative forms into the project", {
  root <- "/proj/demo"
  expect_equal(.turn_files_relative(list("/proj/demo/R/a.R", "app.R", "./x.R", "/other/b.R"), root),
               c("R/a.R", "app.R", "x.R"))
})

test_that("a command change in a git repo is found with line counts", {
  skip_if_no_git()
  root <- make_repo()
  age(file.path(root, "R", "old.R")); age(file.path(root, "app.R"))
  since <- as.numeric(Sys.time()) - 0.5
  writeLines(c("a <- 10", "c <- 3"), file.path(root, "R", "utils.R"))
  writeLines(c("one", "two", "three"), file.path(root, "R", "new.R"))
  # Edited by Edit/Write in this turn: the page lists it already.
  writeLines(c("y <- 2"), file.path(root, "app.R"))
  result <- run_check(root, since = since, exclude = list(file.path(root, "app.R")))
  expect_true(result$ok)
  expect_equal(result$status, "ok")
  paths <- vapply(result$files, `[[`, "", "path")
  expect_setequal(paths, c("R/utils.R", "R/new.R"))
  utils_row <- result$files[[match("R/utils.R", paths)]]
  expect_equal(c(utils_row$added, utils_row$removed), c(1, 2))
  expect_false(utils_row$created)
  new_row <- result$files[[match("R/new.R", paths)]]
  expect_true(new_row$created)
  expect_equal(new_row$added, 3)
  expect_true(is.numeric(result$elapsedMs))
})

test_that("files changed before the turn started are left out", {
  skip_if_no_git()
  root <- make_repo()
  writeLines(c("x <- 2"), file.path(root, "R", "old.R"))
  age(file.path(root, "R", "old.R"), 120)
  since <- as.numeric(Sys.time()) - 0.5
  writeLines(c("a <- 9", "b <- 2", "c <- 3"), file.path(root, "R", "utils.R"))
  result <- run_check(root, since = since)
  expect_equal(vapply(result$files, `[[`, "", "path"), "R/utils.R")
})

test_that("a touched file identical to HEAD is not a change", {
  skip_if_no_git()
  root <- make_repo()
  Sys.setFileTime(file.path(root, "R", "utils.R"), Sys.time())
  result <- run_check(root, since = as.numeric(Sys.time()) - 5)
  expect_true(result$ok)
  expect_length(result$files, 0L)
})

test_that("symbolic links are not followed out of the project", {
  skip_if_no_git()
  root <- make_repo()
  outside <- withr::local_tempfile(lines = c("secret 1", "secret 2"))
  skip_if(!isTRUE(file.symlink(outside, file.path(root, "link.txt"))), "symlinks unavailable")
  result <- run_check(root, since = as.numeric(Sys.time()) - 5)
  row <- Filter(function(f) identical(f$path, "link.txt"), result$files)
  # Listed as a new entry, but its target is never read for a line count.
  expect_length(row, 1L)
  expect_null(row[[1L]]$added)
})

test_that("a folder that is not a git work tree root is refused", {
  skip_if_no_git()
  plain <- withr::local_tempdir()
  expect_equal(run_check(plain, since = 0)$status, "not_git")
  root <- make_repo()
  expect_equal(run_check(file.path(root, "R"), since = 0)$status, "not_git")
  expect_equal(run_check(file.path(root, "missing"), since = 0)$status, "not_git")
})

test_that("a slow git is killed at the time budget", {
  skip_if_no_git()
  skip_on_os("windows")
  root <- make_repo()
  fake <- withr::local_tempfile(fileext = ".sh")
  writeLines(c("#!/bin/sh", "sleep 10"), fake)
  Sys.chmod(fake, "0755")
  started <- Sys.time()
  result <- run_check(root, since = 0, timeout = 0.6, git = fake)
  waited <- as.numeric(difftime(Sys.time(), started, units = "secs"))
  expect_false(result$ok)
  expect_equal(result$status, "timeout")
  expect_lt(waited, 3)
})

test_that("a cancelled check never calls back", {
  skip_if_no_git()
  root <- make_repo()
  called <- FALSE
  cancel <- .turn_files_check(root, since = 0, on_done = function(value) called <<- TRUE)
  cancel()
  waited <- Sys.time()
  while (difftime(Sys.time(), waited, units = "secs") < 1) later::run_now(0.05)
  expect_false(called)
})

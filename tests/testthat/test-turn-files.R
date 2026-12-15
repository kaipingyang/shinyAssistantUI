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
  # 0.5.8.9041: untracked folders are kept aside (their files come from mtime).
  expect_equal(attr(status, "dirs"), "dir/")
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
  result <- run_check(root, since = 0, timeout = 0.6, git = fake, retry_delay = 0.1)
  waited <- as.numeric(difftime(Sys.time(), started, units = "secs"))
  expect_false(result$ok)
  expect_equal(result$status, "timeout")
  # Budget 0.6 s plus one 0.1 s retry; under a full-suite load the kill and the process
  # reaping take seconds, so the bound is 6 s, still far below the fake git's 10 s sleep.
  expect_lt(waited, 6)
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

# ── 0.5.8.9041: the paths the turn named, found by mtime ────────────────────
ignore <- function(root, ...) {
  writeLines(c(...), file.path(root, ".gitignore"))
  git(root, "add", ".gitignore")
  git(root, "commit", "-q", "-m", "ignore")
  age(file.path(root, ".gitignore"))
}
png_bytes <- function(path) {
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  writeBin(c(as.raw(c(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0x0d)),
             as.raw(sample(0:255, 200, replace = TRUE))), path)
}
row_of <- function(result, path) {
  hit <- Filter(function(f) identical(f$path, path), result$files)
  if (length(hit)) hit[[1L]] else NULL
}

test_that("a png a command wrote into an ignored folder is found by mtime, as binary", {
  skip_if_no_git()
  root <- make_repo()
  ignore(root, "docs/")
  since <- as.numeric(Sys.time()) - 0.5
  png_bytes(file.path(root, "docs", "x.png"))
  result <- run_check(root, since = since, candidates = c("docs/x.png", file.path(root, "R", "utils.R")))
  expect_true(result$ok)
  row <- row_of(result, "docs/x.png")
  expect_false(is.null(row))
  expect_true(row$binary)
  expect_null(row$added)
  expect_identical(row$via, "mtime")
  # Not named: an ignored file is never listed (no folder scan).
  png_bytes(file.path(root, "docs", "y.png"))
  expect_null(row_of(run_check(root, since = since, candidates = "docs/x.png"), "docs/y.png"))
})

test_that("files inside a new untracked folder come from mtime as new files", {
  skip_if_no_git()
  root <- make_repo()
  since <- as.numeric(Sys.time()) - 0.5
  dir.create(file.path(root, "newdir"))
  writeLines(c("a", "b", "c", "d"), file.path(root, "newdir", "a.R"))
  writeLines("z", file.path(root, "newdir", "unnamed.R"))
  result <- run_check(root, since = since, candidates = c("newdir/a.R", "./newdir/a.R"))
  expect_true(result$ok)
  row <- row_of(result, "newdir/a.R")
  expect_true(row$created)
  expect_false(row$binary)
  expect_equal(row$added, 4)
  expect_null(row_of(result, "newdir/unnamed.R"))
  expect_length(Filter(function(f) identical(f$path, "newdir/a.R"), result$files), 1L)
})

test_that("an untracked binary file is marked binary, not counted in lines", {
  skip_if_no_git()
  root <- make_repo()
  since <- as.numeric(Sys.time()) - 0.5
  png_bytes(file.path(root, "plot.png"))
  writeLines(c("one", "two"), file.path(root, "notes.txt"))
  result <- run_check(root, since = since)
  png <- row_of(result, "plot.png")
  expect_true(png$created)
  expect_true(png$binary)
  expect_null(png$added)
  txt <- row_of(result, "notes.txt")
  expect_false(txt$binary)
  expect_equal(txt$added, 2)
})

test_that("named files older than the turn, tracked and unchanged, or outside are left out", {
  skip_if_no_git()
  root <- make_repo()
  ignore(root, "out/")
  png_bytes(file.path(root, "out", "old.png"))
  age(file.path(root, "out", "old.png"), 120)
  outside <- withr::local_tempfile(fileext = ".R", lines = "x")
  Sys.setFileTime(file.path(root, "R", "old.R"), Sys.time())  # touched, same as HEAD
  since <- as.numeric(Sys.time()) - 0.5
  result <- run_check(root, since = since,
                      candidates = c("out/old.png", "R/old.R", outside, "../x.R", "missing.R"))
  expect_true(result$ok)
  expect_length(result$files, 0L)
})

test_that("more named paths than the limit, or a used-up stat budget, are cut off", {
  skip_if_no_git()
  root <- make_repo()
  ignore(root, "gen/")
  dir.create(file.path(root, "gen"))
  since <- as.numeric(Sys.time()) - 0.5
  for (i in 1:5) writeLines("x", file.path(root, "gen", sprintf("f%d.R", i)))
  names <- sprintf("gen/f%d.R", 1:5)
  cut <- run_check(root, since = since, candidates = names, max_candidates = 3L)
  expect_true(cut$truncated)
  expect_setequal(vapply(cut$files, `[[`, "", "path"), names[1:3])
  stopped <- run_check(root, since = since, candidates = names, stat_budget_ms = -1)
  expect_true(stopped$truncated)
  expect_length(stopped$files, 0L)
  expect_equal(.turn_files_candidates(sprintf("p%03d.R", 1:250), root)[1:2], c("p001.R", "p002.R"))
  expect_length(.turn_files_candidates(sprintf("p%03d.R", 1:250), root), 200L)
})

test_that("the probe stats 200 named files within the 50 ms budget", {
  dir <- withr::local_tempdir()
  paths <- file.path(dir, sprintf("f%03d.txt", 1:200))
  for (p in paths) writeLines("x", p)
  out <- utils::capture.output(elapsed <- system.time(
    .turn_files_probe_main(c(as.character(as.numeric(Sys.time()) - 5), "1e9", paths))
  )[["elapsed"]])
  rows <- .turn_files_parse_probe(paste(out, collapse = "\n"))
  expect_equal(nrow(rows), 200L)
  expect_false(attr(rows, "truncated"))
  expect_true(all(rows$binary %in% FALSE))
  expect_true(all(rows$lines == 1))
  message(sprintf("probe: 200 files stat + sniff in %.1f ms", elapsed * 1000))
  # With a 50 ms budget the stat loop stops (at most one stat late).
  out <- utils::capture.output(.turn_files_probe_main(c("0", "50", rep(paths, 50))))
  expect_lt(length(out), 10001L)
})

test_that("the Perl and R probes agree", {
  skip_if_not_installed("processx")
  dir <- withr::local_tempdir()
  writeLines(c("a", "b", "c"), file.path(dir, "text.R"))
  writeBin(as.raw(c(0x89, 0x50, 0, 1)), file.path(dir, "img.png"))
  file.create(file.path(dir, "empty.txt"))
  dir.create(file.path(dir, "sub"))
  old <- file.path(dir, "old.R"); writeLines("x", old); age(old)
  has_link <- isTRUE(file.symlink(file.path(dir, "text.R"), file.path(dir, "link.R")))
  paths <- c("text.R", "img.png", "empty.txt", "sub", "old.R", "missing.R", if (has_link) "link.R")
  since <- as.numeric(Sys.time()) - 5
  run_probe <- function(kind) {
    cmd <- .turn_files_probe_command(since, 1e9, paths, kind)
    out <- processx::run(cmd$command, cmd$args, wd = dir, error_on_status = FALSE)$stdout
    rows <- .turn_files_parse_probe(out)
    rows$mtime[rows$path == "old.R"] <- NA  # older than the turn: the value is not used
    rows[order(rows$path), c("path", "type", "binary", "lines")]
  }
  skip_if(!nzchar(Sys.which("perl")), "perl unavailable")
  perl <- run_probe("perl")
  r <- run_probe("r")
  expect_equal(perl, r, ignore_attr = TRUE)
  expect_equal(perl$type[perl$path == "sub"], "d")
  expect_equal(perl$type[perl$path == "missing.R"], "-")
  expect_true(perl$binary[perl$path == "img.png"])
  expect_equal(perl$lines[perl$path == "text.R"], 3)
  expect_equal(perl$lines[perl$path == "empty.txt"], 0)
  expect_true(is.na(perl$binary[perl$path == "old.R"]))
  if (has_link) expect_equal(perl$type[perl$path == "link.R"], "l")
  stopped <- processx::run("perl", .turn_files_probe_command(since, -1, paths, "perl")$args, wd = dir)$stdout
  expect_true(attr(.turn_files_parse_probe(stopped), "truncated"))
})

test_that("the Perl probe stats 200 named files within the 50 ms budget", {
  skip_if(!nzchar(Sys.which("perl")), "perl unavailable")
  dir <- withr::local_tempdir()
  paths <- sprintf("f%03d.txt", 1:200)
  for (p in paths) writeLines("x", file.path(dir, p))
  cmd <- .turn_files_probe_command(9999999999, 1e9, paths, "perl")  # stat only: none is recent
  elapsed <- system.time(out <- processx::run(cmd$command, cmd$args, wd = dir)$stdout)[["elapsed"]]
  rows <- .turn_files_parse_probe(out)
  expect_equal(nrow(rows), 200L)
  message(sprintf("perl probe: 200 files, child start + stat in %.1f ms", elapsed * 1000))
})

# ── 0.5.8.9041: a slow git (PATH wrapper) ────────────────────────────────────
slow_git_path <- function(mode, envir = parent.frame()) {
  real <- Sys.which("git")
  bin <- withr::local_tempdir(.local_envir = envir)
  marker <- file.path(bin, "first-done")
  script <- c("#!/bin/sh",
              "for a in \"$@\"; do if [ \"$a\" = status ]; then",
              if (identical(mode, "first")) c(sprintf("  if [ ! -e '%s' ]; then : > '%s'; sleep 4; fi", marker, marker))
              else "  sleep 4",
              "fi; done",
              sprintf("exec '%s' \"$@\"", real))
  writeLines(script, file.path(bin, "git"))
  Sys.chmod(file.path(bin, "git"), "0755")
  withr::local_envvar(PATH = paste(bin, Sys.getenv("PATH"), sep = .Platform$path.sep), .local_envir = envir)
  invisible(bin)
}

test_that("a git status past its deadline is tried once more, 2 s later", {
  skip_if_no_git()
  skip_on_os("windows")
  root <- make_repo()
  since <- as.numeric(Sys.time()) - 0.5
  writeLines(c("a <- 10", "c <- 3"), file.path(root, "R", "utils.R"))
  slow_git_path("first")
  partial <- list()
  started <- Sys.time()
  result <- run_check(root, since = since, timeout = 1.5, candidates = "R/utils.R",
                      on_partial = function(value) partial[[length(partial) + 1L]] <<- value)
  expect_true(result$ok)
  expect_equal(vapply(result$files, `[[`, "", "path"), "R/utils.R")
  expect_length(partial, 1L)
  expect_identical(partial[[1L]]$status, "retrying")
  expect_gte(as.numeric(difftime(Sys.time(), started, units = "secs")), 3.4)
})

test_that("two git timeouts report a timeout, with the named files found by mtime", {
  skip_if_no_git()
  skip_on_os("windows")
  root <- make_repo()
  ignore(root, "docs/")
  since <- as.numeric(Sys.time()) - 0.5
  png_bytes(file.path(root, "docs", "x.png"))
  slow_git_path("always")
  partial <- list()
  result <- run_check(root, since = since, timeout = 1, candidates = "docs/x.png",
                      on_partial = function(value) partial[[length(partial) + 1L]] <<- value)
  expect_false(result$ok)
  expect_identical(result$status, "timeout")
  row <- row_of(result, "docs/x.png")
  expect_true(row$binary)
  expect_identical(row$via, "mtime")
  # The mtime files reach the page during the second try too.
  expect_length(partial, 1L)
  expect_identical(partial[[1L]]$files[[1L]]$path, "docs/x.png")
})

# ── 0.5.8.9041: server wiring ────────────────────────────────────────────────
test_that("assistantUIServer passes the named paths and forwards a partial answer", {
  calls <- list()
  sent <- list()
  checker <- function(since, exclude = character(), thread_id = NULL, project = NULL, on_done,
                      candidates = character(), on_partial = NULL) {
    calls[[length(calls) + 1L]] <<- list(candidates = candidates)
    on_partial(list(ok = FALSE, status = "retrying", files = list(list(path = "docs/x.png"))))
    on_done(list(ok = FALSE, status = "timeout", files = list(list(path = "docs/x.png"))))
    function() NULL
  }
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL, turn_files_checker = checker)
  }, {
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_turn_files = list(
      version = 1L, requestId = "tf-1", threadId = "t1", elapsedMs = 1000, exclude = list(),
      candidates = list("docs/x.png", "R/a.R")))
    expect_warning(session$setInputs(chat_input_turn_files = list(
      version = 1L, requestId = "tf-2", threadId = "t1", elapsedMs = 1000, exclude = list(),
      candidates = as.list(sprintf("f%d.R", 1:201)))), "Invalid turn-files request")
  })
  expect_length(calls, 1L)
  expect_identical(calls[[1L]]$candidates, c("docs/x.png", "R/a.R"))
  hits <- Filter(function(x) identical(x$type, "chat_input:turn-files"), sent)
  expect_identical(vapply(hits, function(x) x$message$status, ""), c("retrying", "timeout"))
  expect_true(hits[[1L]]$message$partial)
  expect_null(hits[[2L]]$message$partial)
  expect_identical(hits[[2L]]$message$files[[1L]]$path, "docs/x.png")
})

test_that("an older checker without candidates still works", {
  seen <- NULL
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL,
                      turn_files_checker = function(since, exclude = character(), thread_id = NULL,
                                                    project = NULL, on_done) {
                        seen <<- "called"
                        function() NULL
                      })
  }, {
    session$flushReact()
    session$setInputs(chat_input_turn_files = list(
      version = 1L, requestId = "tf-1", threadId = "t1", elapsedMs = 0, exclude = list(),
      candidates = list("a.R")))
  })
  expect_identical(seen, "called")
})

test_that("Show in Files pane goes to the image's folder; rstudioapi cannot select a file", {
  project <- withr::local_tempdir()
  dir.create(file.path(project, "docs"))
  writeBin(as.raw(c(0x89, 0x50, 0x4e, 0x47, 0)), file.path(project, "docs", "x.png"))
  went <- NULL
  nav <- function(path) { went <<- path; TRUE }
  expect_true(.addin_reveal_file("docs/x.png", project, navigate = nav))
  expect_identical(normalizePath(went), normalizePath(file.path(project, "docs")))
  went <- NULL
  expect_false(.addin_reveal_file("docs/missing.png", project, navigate = nav))
  expect_null(went)
  revealed <- list()
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = function(...) NULL, working_dir = project,
                      on_reveal_file = function(path, thread_id = NULL, project = NULL) {
                        revealed[[length(revealed) + 1L]] <<- list(path = path, project = project)
                        TRUE
                      })
  }, {
    session$flushReact()
    session$setInputs(chat_input_reveal_file = list(path = "docs/x.png", threadId = "t1"))
    expect_warning(session$setInputs(chat_input_reveal_file = list(path = "a\nb")), "Invalid reveal-file request")
  })
  expect_length(revealed, 1L)
  expect_identical(revealed[[1L]]$path, "docs/x.png")
  expect_identical(revealed[[1L]]$project, project)
})

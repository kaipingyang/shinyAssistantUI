# The package ships a copy of setup-claude-kiro (the team's installer for
# claude-kiro), so users who cannot read the team folder can still upgrade.
# SOURCE.json records where it came from and the sha256 of every file.

claude_kiro_copy_dir <- function() {
  dir <- system.file("claude-kiro", "setup-claude-kiro", package = "shinyAssistantUI")
  if (!nzchar(dir)) dir <- testthat::test_path("..", "..", "inst", "claude-kiro", "setup-claude-kiro")
  normalizePath(dir, mustWork = FALSE)
}

claude_kiro_hashes <- function(dir) {
  files <- sort(list.files(dir, recursive = TRUE, all.files = TRUE, no.. = TRUE))
  stats::setNames(
    vapply(file.path(dir, files), function(f) digest_sha256(f), character(1)),
    files
  )
}

digest_sha256 <- function(path) {
  out <- system2("sha256sum", shQuote(path), stdout = TRUE)
  sub(" .*$", "", out[[1]])
}

test_that("the shipped claude-kiro copy matches its SOURCE.json", {
  skip_if(!nzchar(Sys.which("sha256sum")), "sha256sum not available")
  dir <- claude_kiro_copy_dir()
  expect_true(file.exists(file.path(dir, "bin", "claude-kiro")))
  expect_true(file.exists(file.path(dir, "lib", "steps.sh")))
  expect_true(file.exists(file.path(dir, "app.R")))
  meta <- jsonlite::fromJSON(file.path(dirname(dir), "SOURCE.json"), simplifyVector = FALSE)
  expect_identical(meta$source, "Rspace/setup-claude-kiro")
  expect_false(grepl("^/", meta$source))
  expect_match(meta$commit, "^[0-9a-f]{40}$")
  previous <- unlist(meta$previous_launchers)
  expect_true(length(previous) >= 1L)
  expect_true(all(grepl("^[0-9a-f]{64}$", previous)))
  expect_false(meta$files[["bin/claude-kiro"]] %in% previous)
  recorded <- unlist(meta$files)
  expect_identical(claude_kiro_hashes(dir), recorded[order(names(recorded))])
})

test_that("the claude-kiro copy is up to date with the team folder", {
  skip_if(!nzchar(Sys.which("sha256sum")), "sha256sum not available")
  # The team folder is internal; point CLAUDE_KIRO_SOURCE at it (tools/sync-claude-kiro.sh).
  source <- Sys.getenv("CLAUDE_KIRO_SOURCE")
  skip_if(!nzchar(source) || !dir.exists(source), "team folder not set (CLAUDE_KIRO_SOURCE) or not reachable")
  copy <- claude_kiro_hashes(claude_kiro_copy_dir())
  upstream <- claude_kiro_hashes(source)
  # Team-internal documents are not shipped (tools/sync-claude-kiro.sh `excluded`).
  upstream <- upstream[!names(upstream) %in% "QUICKSTART_zh.md"]
  changed <- union(setdiff(names(upstream), names(copy)),
                   names(upstream)[names(upstream) %in% names(copy) &
                                     upstream != copy[names(upstream)]])
  removed <- setdiff(names(copy), names(upstream))
  expect(
    length(changed) == 0L && length(removed) == 0L,
    paste0(
      "setup-claude-kiro changed in the team folder (",
      paste(c(changed, removed), collapse = ", "),
      "). Run `bash tools/sync-claude-kiro.sh sync`, review the diff, then reinstall."
    )
  )
})

# The installer's folder lookup, taken from the shipped app.R and run with
# Sys.glob / rstudioapi replaced, so it never searches the real home directory.
claude_kiro_resolver <- function(glob, editor = function() FALSE) {
  exprs <- parse(file.path(claude_kiro_copy_dir(), "app.R"), keep.source = FALSE)
  is_def <- vapply(exprs, function(e) {
    is.call(e) && identical(e[[1]], as.name("<-")) &&
      identical(e[[2]], as.name(".resolve_setup_dir"))
  }, logical(1))
  stopifnot(sum(is_def) == 1L)
  env <- new.env(parent = globalenv())
  env$Sys.glob <- glob
  env$requireNamespace <- function(package, ...) {
    if (identical(package, "this.path")) return(FALSE)
    if (identical(package, "rstudioapi")) return(isTRUE(editor()))
    base::requireNamespace(package, ...)
  }
  eval(exprs[[which(is_def)]], env)
  env$.resolve_setup_dir
}

test_that("the installer finds its folder from the working directory without the home search", {
  dir <- claude_kiro_copy_dir()
  globbed <- FALSE
  editor_asked <- FALSE
  resolve <- claude_kiro_resolver(
    glob = function(...) { globbed <<- TRUE; stop("home search must not run") },
    editor = function() { editor_asked <<- TRUE; FALSE }
  )
  withr::local_dir(dir)
  expect_identical(resolve(), normalizePath(dir, mustWork = FALSE))
  expect_false(globbed)
  expect_false(editor_asked)
})

test_that("the installer still falls back to the newest copy in the home directory", {
  root <- withr::local_tempdir()
  make_copy <- function(name, mtime) {
    d <- file.path(root, name, "setup-claude-kiro")
    dir.create(file.path(d, "lib"), recursive = TRUE)
    dir.create(file.path(d, "bin"))
    file.create(file.path(d, "lib", "steps.sh"), file.path(d, "bin", "claude-kiro"))
    Sys.setFileTime(d, mtime)
    normalizePath(d)
  }
  old <- make_copy("old", Sys.time() - 3600)
  new <- make_copy("new", Sys.time())
  globbed <- 0L
  resolve <- claude_kiro_resolver(glob = function(...) { globbed <<- globbed + 1L; c(old, new) })
  withr::local_dir(withr::local_tempdir())
  expect_identical(resolve(), new)
  expect_identical(globbed, 1L)
})

test_that("the installer takes its folder from CLAUDE_KIRO_SETUP_DIR without any search", {
  dir <- claude_kiro_copy_dir()
  globbed <- FALSE
  editor_asked <- FALSE
  resolve <- claude_kiro_resolver(
    glob = function(...) { globbed <<- TRUE; stop("home search must not run") },
    editor = function() { editor_asked <<- TRUE; FALSE }
  )
  withr::local_envvar(CLAUDE_KIRO_SETUP_DIR = dir)
  withr::local_dir(withr::local_tempdir())
  expect_identical(resolve(), normalizePath(dir, mustWork = FALSE))
  expect_false(globbed)
  expect_false(editor_asked)
})

test_that("an invalid CLAUDE_KIRO_SETUP_DIR falls through to the app's own folder", {
  dir <- claude_kiro_copy_dir()
  globbed <- FALSE
  resolve <- claude_kiro_resolver(
    glob = function(...) { globbed <<- TRUE; stop("home search must not run") }
  )
  withr::local_envvar(CLAUDE_KIRO_SETUP_DIR = withr::local_tempdir())
  withr::local_dir(dir)
  expect_identical(resolve(), normalizePath(dir, mustWork = FALSE))
  expect_false(globbed)
})

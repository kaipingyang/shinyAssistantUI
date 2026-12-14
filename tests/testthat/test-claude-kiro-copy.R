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

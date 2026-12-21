# The sidecar history index (Plan 173) must stay on for every SDK whose private
# `.find_session_file(session_id, directory)` keeps its signature. SDK 0.3.x
# was gated off by an upper version bound, which made every reconcile re-parse
# the whole transcript.

good_finder <- function(session_id, directory) NULL

test_that("index gate is ok for SDK 0.2.5.x and 0.3.x with the expected finder", {
  for (v in c("0.2.5", "0.2.5.9002", "0.3.0", "0.3.1", "0.4.0")) {
    result <- .claude_history_index_check(package_version(v), good_finder)
    expect_true(result$ok, info = v)
    expect_identical(result$version, v)
    expect_identical(result$finder, good_finder)
  }
})

test_that("index gate keeps the 0.2.5 lower bound", {
  result <- .claude_history_index_check(package_version("0.2.4.9000"), good_finder)
  expect_false(result$ok)
  expect_identical(result$reason, "unsupported-sdk-version")
  expect_false(.claude_history_index_check(NULL, good_finder)$ok)
})

test_that("index gate is FALSE without a finder or with a changed signature", {
  v <- package_version("0.3.1")
  bad <- list(
    missing = NULL,
    not_function = "x",
    renamed = function(id, directory) NULL,
    reordered = function(directory, session_id) NULL,
    one_arg = function(session_id) NULL,
    required_extra = function(session_id, directory, project) NULL
  )
  for (name in names(bad)) {
    result <- .claude_history_index_check(v, bad[[name]])
    expect_false(result$ok, info = name)
    expect_identical(result$reason, "unsupported-private-path-api", info = name)
  }
  optional_extra <- function(session_id, directory, strict = FALSE) NULL
  expect_true(.claude_history_index_check(v, optional_extra)$ok)
})

test_that("installed SDK capability is cached per SDK version", {
  skip_if_not_installed("ClaudeAgentSDK")
  cache <- .claude_history_index_cache
  rm(list = ls(cache, all.names = TRUE), envir = cache)
  calls <- 0L
  real_check <- .claude_history_index_check
  local_mocked_bindings(.claude_history_index_check = function(version, finder) {
    calls <<- calls + 1L
    real_check(version, finder)
  })
  first <- .claude_history_index_capability()
  second <- .claude_history_index_capability()
  expect_identical(calls, 1L)
  expect_identical(first, second)
  key <- as.character(.claude_history_index_sdk_version())
  expect_true(exists(key, envir = cache, inherits = FALSE))
  finder <- utils::getFromNamespace(".find_session_file", "ClaudeAgentSDK")
  expect_identical(first$ok, real_check(.claude_history_index_sdk_version(), finder)$ok)

  local_mocked_bindings(.claude_history_index_sdk_version = function() package_version("9.9.9"))
  .claude_history_index_capability()
  expect_identical(calls, 2L)
  rm(list = ls(cache, all.names = TRUE), envir = cache)
})

lease_version_config <- function(root, ...) {
  shinyAssistantUI:::.normalize_diagnostics_config(
    c(list(enabled = TRUE, directory = root, buffer_max_events = 1000L,
           max_file_bytes = 1024^2, retention_max_bytes = 8192,
           retention_seconds = 3600), list(...)),
    sample_uniform = function() 0
  )
}

test_that("lease and closed markers written as JSON read back as valid", {
  root <- tempfile("lease-roundtrip-"); dir.create(root, mode = "0700")
  on.exit(unlink(root, recursive = TRUE, force = TRUE), add = TRUE)
  storage <- shinyAssistantUI:::.new_diagnostics_storage(lease_version_config(root))
  snap <- storage$snapshot()
  lease <- shinyAssistantUI:::.diagnostics_lease_value(file.path(root, snap$lease_basename))
  expect_true(is.list(lease))
  expect_identical(lease$basename, snap$basename)
  # Close while the retention lock is held keeps both lease and marker on disk.
  lock <- shinyAssistantUI:::.diagnostics_retention_lock_acquire(root)
  expect_true(storage$close())
  shinyAssistantUI:::.diagnostics_retention_lock_release(lock)
  closed <- shinyAssistantUI:::.diagnostics_closed_value(file.path(root, snap$closed_basename))
  expect_true(is.list(closed))
  expect_identical(closed$token, lease$token)
  # The next recovery pairs them up and removes both.
  shinyAssistantUI:::.diagnostics_storage_recover(root)
  expect_false(file.exists(file.path(root, snap$lease_basename)))
  expect_false(file.exists(file.path(root, snap$closed_basename)))
})

test_that("stale leases are reclaimed and retention keeps the log just closed", {
  root <- tempfile("lease-stale-"); dir.create(root, mode = "0700")
  on.exit(unlink(root, recursive = TRUE, force = TRUE), add = TRUE)
  native <- shinyAssistantUI:::.native_fs_open_root(root)
  epoch <- floor(as.numeric(Sys.time()) * 1000) - 60000
  stale <- character()
  for (i in 1:3) {
    token <- strrep(letters[i], 32)
    name <- sprintf("diag-v1-%013.0f-%s.jsonl", epoch + i, token)
    line <- paste0(strrep("x", 2999), "\n")
    expect_identical(shinyAssistantUI:::.native_fs_atomic_write_at(
      native, paste0(".tmp-", i), name, charToRaw(line)), "ok")
    lease <- list(version = 1L, basename = name, token = token,
                  pid = Sys.getpid(), startToken = "not-this-process",
                  createdUtc = floor(epoch / 1000))
    expect_identical(shinyAssistantUI:::.diagnostics_publish_metadata(
      native, paste0(name, ".lease"), lease, token), "ok")
    stale <- c(stale, name)
  }
  # An orphan closed marker whose lease is already gone.
  orphan <- paste0(stale[[1]], ".closed")
  expect_identical(shinyAssistantUI:::.diagnostics_publish_metadata(
    native, orphan, list(version = 1L, basename = stale[[1]], token = strrep("a", 32),
                         closedUtc = floor(epoch / 1000)), strrep("a", 32)), "ok")
  file.remove(file.path(root, paste0(stale[[1]], ".lease")))

  storage <- shinyAssistantUI:::.new_diagnostics_storage(lease_version_config(root))
  snap <- storage$snapshot()
  expect_false(any(file.exists(file.path(root, paste0(stale, ".lease")))))
  expect_false(file.exists(file.path(root, orphan)))
  expect_true(storage$write(charToRaw(paste0(strrep("y", 999), "\n"))))
  expect_true(storage$close())
  expect_true(file.exists(file.path(root, snap$basename)))
  expect_false(file.exists(file.path(root, stale[[1]])))
  expect_true(file.exists(file.path(root, stale[[3]])))
  expect_false(file.exists(file.path(root, snap$lease_basename)))
})

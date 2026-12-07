# OPT-022 (Plan 185): kiro-cli must support the v3 agent engine; daily update
# check and in-addin upgrade. Every test drives a fake `kiro-cli` shell script
# (never the real CLI, never a real `kiro-cli update`).

kiro_cli_pump <- function(condition, seconds = 10) {
  deadline <- Sys.time() + seconds
  while (!isTRUE(condition()) && Sys.time() < deadline) later::run_now(0.02)
  isTRUE(condition())
}

kiro_cli_reset <- function(env = parent.frame()) {
  .kiro_cli_probe_reset()
  .kiro_acp_args_cache_reset()
  withr::defer({ .kiro_cli_probe_reset(); .kiro_acp_args_cache_reset() }, envir = env)
}

new_test_service <- function(cli, state_path = tempfile("kiro-cli-update-", fileext = ".json"),
                             now = function() as.POSIXct("2026-12-01 10:00:00", tz = "UTC"),
                             ...) {
  .new_kiro_cli_service(command = cli, state_path = state_path, now = now,
                        check_delay = 0, ...)
}

test_that("parsers read versions and update-check output", {
  expect_identical(.kiro_cli_parse_version("kiro-cli 3.7.1\n"), "3.7.1")
  expect_identical(.kiro_cli_parse_version("kiro-cli 2.9"), "2.9")
  expect_true(is.na(.kiro_cli_parse_version("Rscript says hi")))
  expect_true(is.na(.kiro_cli_parse_version("")))
  expect_true(.kiro_cli_version_at_least("3.0.0", 3L))
  expect_false(.kiro_cli_version_at_least("2.10.4", 3L))
  expect_false(.kiro_cli_version_at_least(NA_character_, 3L))
  expect_true(.kiro_cli_version_newer("3.8.0", "3.7.1"))
  expect_false(.kiro_cli_version_newer("3.7.1", "3.7.1"))
  expect_false(.kiro_cli_version_newer("3.10.0", "3.10.1"))
  up <- .kiro_cli_parse_update_check("Checking for updates...\nUpdate available: 3.7.1 → 3.8.0\n")
  expect_identical(up, list(available = TRUE, current = "3.7.1", latest = "3.8.0"))
  expect_identical(.kiro_cli_parse_update_check("Update available: 3.7.1 -> 3.9.0")$latest, "3.9.0")
  expect_identical(.kiro_cli_parse_update_check("You are on the latest version"),
                   list(available = FALSE, current = NULL, latest = NULL))
})

test_that("missing kiro-cli: probe says missing, gate stays silent, notice offers install", {
  kiro_cli_reset()
  probe <- .kiro_cli_probe(file.path(tempdir(), "nope", "kiro-cli"))
  expect_identical(probe$status, "missing")
  svc <- new_test_service(file.path(tempdir(), "nope", "kiro-cli"))
  expect_null(svc$gate())
  # Plan 189: shown as "missing" (install offer) instead of hidden.
  expect_identical(svc$view()$status, "missing")
})

test_that("a kiro-cli without --agent-engine is unsupported and blocks turns", {
  kiro_cli_reset()
  cli <- fake_kiro_cli(version = "3.1.0", engine = FALSE)
  probe <- .kiro_cli_probe(cli)
  expect_identical(probe$status, "unsupported")
  expect_identical(probe$version, "3.1.0")
  expect_false(probe$engine)
  # The ACP-args cache is seeded by the probe (no second `acp --help`).
  expect_identical(.kiro_default_acp_args(cli, help = function(...) stop("not again")), "acp")
  svc <- new_test_service(cli)
  expect_match(svc$gate(), "needs a kiro-cli with the v3 engine (current 3.1.0)", fixed = TRUE)
  view <- svc$view()
  expect_identical(view$status, "unsupported")
  expect_identical(view$current, "3.1.0")
  expect_identical(view$command, "kiro-cli update")
  # No update check is started for an unsupported CLI.
  svc$start()
  later::run_now(0.2)
  expect_false(any(grepl("--check", fake_kiro_calls(cli))))
})

test_that("an old version (< 3.0) is unsupported even with the flag; unparsable too", {
  kiro_cli_reset()
  old <- fake_kiro_cli(version = "2.9.0", engine = TRUE)
  expect_identical(.kiro_cli_probe(old)$status, "unsupported")
  bad <- fake_kiro_cli(version = "garbage", engine = TRUE)
  probe <- .kiro_cli_probe(bad)
  expect_identical(probe$status, "unsupported")
  expect_true(is.na(probe$version))
  expect_match(.kiro_cli_gate_message(probe), "(current unknown)", fixed = TRUE)
})

test_that("a v3 kiro-cli is supported; the probe is cached by path + mtime", {
  kiro_cli_reset()
  cli <- fake_kiro_cli(version = "3.7.1")
  probe <- .kiro_cli_probe(cli)
  expect_identical(probe$status, "supported")
  expect_identical(.kiro_default_acp_args(cli, help = function(...) stop("cached")),
                   c("acp", "--agent-engine", "v3"))
  n <- length(fake_kiro_calls(cli))
  .kiro_cli_probe(cli)
  expect_length(fake_kiro_calls(cli), n)
  # Replacing the executable (new mtime) probes again.
  Sys.setFileTime(cli, Sys.time() + 5)
  writeLines("2.0.0", file.path(dirname(cli), "version"))
  expect_identical(.kiro_cli_probe(cli)$status, "unsupported")
  expect_gt(length(fake_kiro_calls(cli)), n)
  expect_null(new_test_service(fake_kiro_cli())$gate())
})

test_that("update available: notice offered; check runs at most once a day", {
  kiro_cli_reset()
  cli <- fake_kiro_cli(version = "3.7.1", check = "available:3.8.0")
  state_path <- tempfile(fileext = ".json")
  svc <- new_test_service(cli, state_path = state_path)
  seen <- list()
  svc$subscribe(function(view) seen[[length(seen) + 1L]] <<- view)
  svc$start()
  expect_true(kiro_cli_pump(function() identical(svc$view()$status, "update")))
  view <- svc$view()
  expect_identical(view$current, "3.7.1")
  expect_identical(view$latest, "3.8.0")
  expect_identical(seen[[length(seen)]]$status, "update")
  saved <- jsonlite::fromJSON(state_path)
  expect_identical(saved$latest, "3.8.0")
  checks <- sum(grepl("--check", fake_kiro_calls(cli)))
  expect_identical(checks, 1L)

  # Same day, new app: cached answer, no second check.
  svc2 <- new_test_service(cli, state_path = state_path)
  svc2$start()
  later::run_now(0.3)
  expect_identical(svc2$view()$status, "update")
  expect_identical(sum(grepl("--check", fake_kiro_calls(cli))), 1L)

  # A day later: checks again.
  svc3 <- new_test_service(cli, state_path = state_path,
                           now = function() as.POSIXct("2026-12-02 10:00:01", tz = "UTC"))
  svc3$start()
  expect_true(kiro_cli_pump(function() sum(grepl("--check", fake_kiro_calls(cli))) == 2L))
})

test_that("latest version: no notice; a failed check stays silent", {
  kiro_cli_reset()
  cli <- fake_kiro_cli(check = "latest")
  svc <- new_test_service(cli)
  svc$start()
  expect_true(kiro_cli_pump(function() any(grepl("--check", fake_kiro_calls(cli)))))
  later::run_now(0.3)
  expect_identical(svc$view()$status, "hidden")
  failing <- fake_kiro_cli(check = "fail")
  svc2 <- new_test_service(failing)
  svc2$start()
  expect_true(kiro_cli_pump(function() any(grepl("--check", fake_kiro_calls(failing)))))
  later::run_now(0.3)
  expect_identical(svc2$view()$status, "hidden")
})

test_that("Later is remembered per offered version", {
  kiro_cli_reset()
  cli <- fake_kiro_cli(check = "available:3.8.0")
  state_path <- tempfile(fileext = ".json")
  svc <- new_test_service(cli, state_path = state_path)
  svc$start()
  expect_true(kiro_cli_pump(function() identical(svc$view()$status, "update")))
  svc$action("later")
  expect_identical(svc$view()$status, "hidden")
  expect_identical(jsonlite::fromJSON(state_path)$laterVersion, "3.8.0")
  # Reopened the same day: still hidden.
  svc2 <- new_test_service(cli, state_path = state_path)
  svc2$start()
  later::run_now(0.3)
  expect_identical(svc2$view()$status, "hidden")
  # A newer offer (next day) is shown again.
  cli2 <- fake_kiro_cli(check = "available:3.9.0")
  .kiro_cli_probe_reset()
  svc3 <- new_test_service(cli2, state_path = state_path,
                           now = function() as.POSIXct("2026-12-03 10:00:00", tz = "UTC"))
  svc3$start()
  expect_true(kiro_cli_pump(function() identical(svc3$view()$status, "update")))
  expect_identical(svc3$view()$latest, "3.9.0")
})

test_that("upgrade success: re-probes, restarts Kiro processes, reports the new version", {
  kiro_cli_reset()
  cli <- fake_kiro_cli(version = "3.7.1", check = "available:3.8.0", update = "ok:3.8.0")
  upgraded <- 0L
  restarted <- 0L
  svc <- new_test_service(cli, on_upgraded = function() upgraded <<- upgraded + 1L)
  svc$subscribe(function(view) NULL, on_restart = function() restarted <<- restarted + 1L)
  svc$start()
  expect_true(kiro_cli_pump(function() identical(svc$view()$status, "update")))
  svc$action("upgrade")
  expect_identical(svc$view()$status, "upgrading")
  expect_true(kiro_cli_pump(function() identical(svc$view()$status, "upgraded")))
  expect_identical(svc$view()$current, "3.8.0")
  expect_identical(upgraded, 1L)
  expect_identical(restarted, 1L)
  expect_true(any(fake_kiro_calls(cli) == "update --non-interactive"))
  expect_null(svc$gate())
  svc$action("dismiss")
  expect_identical(svc$view()$status, "hidden")
})

test_that("upgrading an unsupported CLI to v3 lifts the gate", {
  kiro_cli_reset()
  cli <- fake_kiro_cli(version = "2.9.0", update = "ok:3.8.0")
  svc <- new_test_service(cli)
  expect_false(is.null(svc$gate()))
  svc$action("upgrade")
  expect_true(kiro_cli_pump(function() identical(svc$view()$status, "upgraded")))
  expect_null(svc$gate())
})

test_that("an update that still lacks the v3 engine is reported as a failure", {
  kiro_cli_reset()
  cli <- fake_kiro_cli(version = "2.9.0", engine = FALSE, update = "ok:3.8.0")
  upgraded <- 0L
  svc <- new_test_service(cli, on_upgraded = function() upgraded <<- upgraded + 1L)
  svc$action("upgrade")
  expect_true(kiro_cli_pump(function() identical(svc$view()$status, "failed")))
  expect_match(svc$view()$message, "still lacks the v3 engine (current 3.8.0)", fixed = TRUE)
  expect_identical(upgraded, 0L)
})

test_that("a CLI upgraded outside the addin lifts the gate and restarts Kiro once", {
  kiro_cli_reset()
  cli <- fake_kiro_cli(version = "2.9.0", engine = "auto")
  upgraded <- 0L
  restarted <- 0L
  svc <- new_test_service(cli, on_upgraded = function() upgraded <<- upgraded + 1L)
  svc$subscribe(function(view) NULL, on_restart = function() restarted <<- restarted + 1L)
  expect_false(is.null(svc$gate()))
  expect_identical(.kiro_default_acp_args(cli), "acp")
  # "kiro-cli update" in a terminal: new binary (new mtime), now 3.8.0.
  writeLines("3.8.0", file.path(dirname(cli), "version"))
  Sys.setFileTime(cli, Sys.time() + 10)
  expect_null(svc$gate())
  expect_identical(c(upgraded, restarted), c(1L, 1L))
  expect_identical(.kiro_default_acp_args(cli), c("acp", "--agent-engine", "v3"))
  expect_null(svc$gate())
  expect_identical(upgraded, 1L)
})

test_that("upgrade failure shows the error and the terminal command", {
  kiro_cli_reset()
  cli <- fake_kiro_cli(version = "2.9.0", update = "fail")
  upgraded <- 0L
  svc <- new_test_service(cli, on_upgraded = function() upgraded <<- upgraded + 1L)
  svc$action("upgrade")
  expect_true(kiro_cli_pump(function() identical(svc$view()$status, "failed")))
  view <- svc$view()
  expect_match(view$message, "permission denied", fixed = TRUE)
  expect_identical(view$command, "kiro-cli update")
  expect_identical(upgraded, 0L)
  expect_false(is.null(svc$gate()))
  # Dismissing a failure returns to the gate notice (still unsupported).
  svc$action("dismiss")
  expect_identical(svc$view()$status, "unsupported")
})

test_that("upgrade timeout kills the process and reports failure; dispose kills too", {
  kiro_cli_reset()
  cli <- fake_kiro_cli(version = "2.9.0", update = "hang")
  svc <- new_test_service(cli, update_timeout = 0.5)
  svc$action("upgrade")
  expect_true(kiro_cli_pump(function() identical(svc$view()$status, "failed")))
  expect_match(svc$view()$message, "did not finish", fixed = TRUE)
  svc2 <- new_test_service(cli)
  svc2$action("upgrade")
  expect_identical(svc2$view()$status, "upgrading")
  svc2$dispose()
  expect_true(is.null(svc2$running()))
})

test_that("the Kiro shell handler refuses turns while the CLI is gated", {
  adapter <- list(handler_for = function(...) stop("must not spawn"))
  handler <- .kiro_shell_handler(adapter, function(...) NULL,
                                 cli_gate = function() "This addin needs a kiro-cli with the v3 engine (current 2.9.0).")
  err <- NULL
  handler("hi", "t1", on_error = function(m) err <<- m)
  expect_match(err, "v3 engine (current 2.9.0)", fixed = TRUE)
})

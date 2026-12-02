# Plan 189 / OPT-027: Kiro onboarding — install kiro-cli from the addin, find it
# in ~/.local/bin, and offer "Set Kiro API key" after an authentication error.
# Never runs the real installer: the install command is a local shell snippet.

onb_pump <- function(condition, seconds = 10) {
  deadline <- Sys.time() + seconds
  while (!isTRUE(condition()) && Sys.time() < deadline) later::run_now(0.02)
  isTRUE(condition())
}

onb_reset <- function(env = parent.frame()) {
  .kiro_cli_probe_reset()
  .kiro_acp_args_cache_reset()
  withr::defer({ .kiro_cli_probe_reset(); .kiro_acp_args_cache_reset() }, envir = env)
}

# An install command that puts a working v3 fake kiro-cli at `target`.
fake_install_command <- function(target, version = "3.8.0", fail = FALSE) {
  if (fail) return("echo 'curl: (6) Could not resolve host' >&2; exit 6")
  src <- fake_kiro_cli(version = version, engine = TRUE)
  sprintf("echo 'Installing kiro-cli'; mkdir -p %s && cp %s %s && chmod +x %s",
          shQuote(dirname(target)), shQuote(src), shQuote(target), shQuote(target))
}

new_onb_service <- function(cli, ...) {
  .new_kiro_cli_service(command = cli, state_path = tempfile("kiro-cli-update-", fileext = ".json"),
                        now = function() as.POSIXct("2026-12-02 10:00:00", tz = "UTC"),
                        check_delay = 0, installer_store = new.env(parent = emptyenv()), ...)
}

test_that("a missing kiro-cli shows the install offer with the command (not hidden)", {
  onb_reset()
  cli <- file.path(withr::local_tempdir(), "bin", "kiro-cli")
  svc <- new_onb_service(cli, install_command = "curl -fsSL https://cli.kiro.dev/install | bash")
  v <- svc$view()
  expect_identical(v$status, "missing")
  expect_identical(v$command, "curl -fsSL https://cli.kiro.dev/install | bash")
  expect_null(svc$gate())
  # Installing can be switched off (no button, only the instructions).
  off <- new_onb_service(cli, install_command = "")
  expect_identical(off$view()$status, "missing")
  expect_null(off$view()$command)
  off$action("install")
  expect_identical(off$view()$status, "missing")
})

test_that("install runs the command in the background, finds the CLI and restarts Kiro", {
  onb_reset()
  cli <- file.path(withr::local_tempdir(), "bin", "kiro-cli")
  restarted <- 0L
  svc <- new_onb_service(cli, install_command = fake_install_command(cli),
                         on_upgraded = function() restarted <<- restarted + 1L)
  svc$action("install")
  expect_identical(svc$view()$status, "installing")
  expect_true(onb_pump(function() identical(svc$view()$status, "installed")))
  expect_identical(svc$view()$current, "3.8.0")
  expect_identical(restarted, 1L)
  expect_null(svc$gate())
  svc$action("dismiss")
  expect_identical(svc$view()$status, "hidden")
})

test_that("a failed install reports the output tail and can be retried", {
  onb_reset()
  cli <- file.path(withr::local_tempdir(), "bin", "kiro-cli")
  svc <- new_onb_service(cli, install_command = fake_install_command(cli, fail = TRUE))
  svc$action("install")
  expect_true(onb_pump(function() identical(svc$view()$status, "failed")))
  v <- svc$view()
  expect_identical(v$kind, "install")
  expect_match(v$message, "Could not resolve host")
  svc$action("dismiss")
  expect_identical(svc$view()$status, "missing")
})

test_that("an install that leaves no kiro-cli is a failure, not 'installed'", {
  onb_reset()
  cli <- file.path(withr::local_tempdir(), "bin", "kiro-cli")
  svc <- new_onb_service(cli, install_command = "echo done")
  svc$action("install")
  expect_true(onb_pump(function() identical(svc$view()$status, "failed")))
  expect_match(svc$view()$message, "not found")
})

test_that("kiro-cli in ~/.local/bin is found when PATH lacks it (and PATH is extended)", {
  home <- withr::local_tempdir()
  dir.create(file.path(home, ".local", "bin"), recursive = TRUE)
  file.copy(fake_kiro_cli(version = "3.8.0"), file.path(home, ".local", "bin", "kiro-cli"))
  Sys.chmod(file.path(home, ".local", "bin", "kiro-cli"), "0755")
  withr::local_envvar(HOME = home, PATH = "/usr/bin:/bin")
  expect_true(.kiro_cli_available("kiro-cli"))
  expect_true(startsWith(Sys.getenv("PATH"), file.path(home, ".local", "bin")))
  # Absolute paths and commands already on PATH are left alone.
  withr::local_envvar(PATH = "/usr/bin:/bin")
  expect_false(.kiro_cli_available(file.path(home, "nope", "kiro-cli")))
  expect_identical(Sys.getenv("PATH"), "/usr/bin:/bin")
})

test_that("authentication errors are recognised; others are not", {
  expect_true(.kiro_is_auth_error(paste(
    "ACP error -32000: Authentication required. Not logged in. Set the KIRO_API_KEY",
    "environment variable or run kiro-cli login first.")))
  expect_false(.kiro_is_auth_error("ACP error -32002: session not found"))
  expect_false(.kiro_is_auth_error("Authentication required"))      # no ACP code
  expect_false(.kiro_is_auth_error(NULL))
})

test_that("the shell handler reports an auth error once and adds a hint to the message", {
  reported <- 0L
  errors <- character()
  adapter <- list(handler_for = function(project) {
    function(message, thread_id, on_error, ...) {
      on_error("ACP error -32000: Authentication required. Not logged in.")
    }
  })
  h <- .kiro_shell_handler(adapter, function(thread_id, project) "p",
                           on_auth_error = function() reported <<- reported + 1L)
  h(message = "hi", thread_id = "t", on_error = function(m) errors <<- c(errors, m))
  expect_identical(reported, 1L)
  expect_match(errors[[1L]], "Authentication required")
  expect_match(errors[[1L]], "Set Kiro API key")
  # Other errors pass through untouched.
  adapter2 <- list(handler_for = function(project) {
    function(message, thread_id, on_error, ...) on_error("ACP agent exited (status 1)")
  })
  h2 <- .kiro_shell_handler(adapter2, function(thread_id, project) "p",
                            on_auth_error = function() reported <<- reported + 1L)
  h2(message = "hi", thread_id = "t", on_error = function(m) errors <<- c(errors, m))
  expect_identical(reported, 1L)
  expect_identical(errors[[2L]], "ACP agent exited (status 1)")
})

test_that("auth: Set Kiro API key opens the installer; a saved key restarts Kiro", {
  onb_reset()
  cli <- fake_kiro_cli(version = "3.8.0")
  home <- withr::local_tempdir()
  key_files <- file.path(home, c(".bashrc", ".Renviron"))
  launches <- 0L
  restarted <- 0L
  tick <- NULL
  svc <- new_onb_service(
    cli,
    launch_installer = function(on_ready, on_error) {
      launches <<- launches + 1L
      on_ready("https://example.test/setup/")
      list(alive = function() TRUE, kill = function() NULL)
    },
    key_files = function() key_files,
    schedule = function(fn, delay) tick <<- fn,
    on_upgraded = function() restarted <<- restarted + 1L)
  expect_identical(svc$view()$status, "hidden")
  svc$report_auth()
  expect_identical(svc$view()$status, "auth")
  expect_null(svc$view()$url)
  svc$action("set_key")
  expect_identical(launches, 1L)
  v <- svc$view()
  expect_identical(v$status, "auth")
  expect_identical(v$url, "https://example.test/setup/")
  # A second click reuses the running installer.
  svc$action("set_key")
  expect_identical(launches, 1L)
  # Nothing saved yet: watching continues, no restart.
  tick()
  expect_identical(restarted, 0L)
  writeLines("export KIRO_API_KEY='ksk_test'", key_files[[1L]])
  Sys.setFileTime(key_files[[1L]], Sys.time() + 5)
  tick()
  expect_identical(restarted, 1L)
  expect_identical(svc$view()$status, "key_saved")
  svc$action("dismiss")
  expect_identical(svc$view()$status, "hidden")
})

test_that("auth: an installer that cannot start is reported; dismiss hides auth", {
  onb_reset()
  svc <- new_onb_service(
    fake_kiro_cli(version = "3.8.0"),
    launch_installer = function(on_ready, on_error) { on_error("installer missing"); NULL },
    schedule = function(fn, delay) NULL)
  svc$report_auth()
  svc$action("set_key")
  v <- svc$view()
  expect_identical(v$status, "failed")
  expect_identical(v$kind, "key")
  expect_match(v$message, "installer missing")
  svc$action("dismiss")
  expect_identical(svc$view()$status, "auth")
  svc$action("dismiss")
  expect_identical(svc$view()$status, "hidden")
})

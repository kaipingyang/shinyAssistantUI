# Shared protocol fixtures (inst/protocol/fixtures/<addon>/<case>.json): the
# payloads R really sends for the addon states, produced here by the package's
# own code with fakes (no CLI, no network). tests/testthat/test-protocol-fixtures.R
# checks that R still produces exactly these; srcjs/protocol-fixtures.test.ts
# checks that the JS parsers accept every file without dropping a field.
# Regenerate after an intended change: Rscript tools/protocol.R fixtures

protocol_fixture_cases <- function() {
  # A throwaway HOME: the install path looks for ~/.local/bin/kiro-cli.
  home <- tempfile("protocol-home-"); dir.create(home)
  old <- Sys.getenv(c("HOME", "PATH"))
  on.exit({ do.call(Sys.setenv, as.list(old)); unlink(home, recursive = TRUE) }, add = TRUE)
  Sys.setenv(HOME = home)
  ns <- asNamespace("shinyAssistantUI")
  new_service <- ns$.new_kiro_cli_service
  install_cmd <- "curl -fsSL https://cli.kiro.dev/install | bash"
  probe_seq <- function(...) {
    values <- list(...)
    i <- 0L
    function(force = FALSE) {
      i <<- min(i + 1L, length(values))
      values[[i]]
    }
  }
  missing <- list(status = "missing", version = NA_character_, engine = FALSE, path = NA_character_)
  supported <- function(v) list(status = "supported", version = v, engine = TRUE, path = "/opt/kiro-cli")
  never <- function(command, args, on_done, timeout = 60, ...) list(kill = function() NULL)
  finish <- function(result) function(command, args, on_done, timeout = 60, ...) {
    on_done(result)
    list(kill = function() NULL)
  }
  kiro <- function(probe, ...) {
    new_service(command = "kiro-cli", probe = probe,
                state_path = tempfile("kiro-cli-update-", fileext = ".json"),
                now = function() as.POSIXct("2026-12-02 10:00:00", tz = "UTC"),
                schedule = function(fn, delay) NULL, install_command = install_cmd,
                installer_store = new.env(parent = emptyenv()), ...)
  }
  out <- list()

  # ---- kiroCli ----
  out[["kiroCli/missing"]] <- kiro(probe_seq(missing))$view()
  out[["kiroCli/unsupported"]] <- kiro(probe_seq(list(status = "unsupported", version = "2.9.0",
                                                      engine = FALSE, path = "/opt/kiro-cli")))$view()
  svc <- kiro(probe_seq(supported("3.7.1")))
  state_path <- get("state_path", environment(svc$view))
  ns$.kiro_cli_write_state(state_path, list(latest = "3.8.0"))
  out[["kiroCli/update"]] <- svc$view()
  svc <- kiro(probe_seq(missing), run_async = never)
  svc$action("install")
  out[["kiroCli/installing"]] <- svc$view()
  svc <- kiro(probe_seq(missing, supported("3.8.1")),
              run_async = finish(list(status = 0L, stdout = "ok", stderr = "", timeout = FALSE)))
  svc$action("install")
  out[["kiroCli/installed"]] <- svc$view()
  svc <- kiro(probe_seq(missing),
              run_async = finish(list(status = 6L, stdout = "",
                                      stderr = "curl: (6) Could not resolve host: cli.kiro.dev",
                                      timeout = FALSE)))
  svc$action("install")
  out[["kiroCli/failed-install"]] <- svc$view()
  svc <- kiro(probe_seq(supported("3.7.1")),
              run_async = finish(list(status = 1L, stdout = "",
                                      stderr = "permission denied", timeout = FALSE)))
  svc$action("upgrade")
  out[["kiroCli/failed-upgrade"]] <- svc$view()
  svc <- kiro(probe_seq(supported("3.8.1")), key_files = function() character(),
              launch_installer = function(on_ready, on_error) {
                on_ready("https://example.test/p/setup/")
                list(alive = function() TRUE, kill = function() NULL)
              })
  svc$report_auth()
  out[["kiroCli/auth"]] <- svc$view()
  svc$action("set_key")
  out[["kiroCli/auth-setup-url"]] <- svc$view()
  svc <- kiro(probe_seq(supported("3.8.1")),
              launch_installer = function(on_ready, on_error) { on_error("installer missing"); NULL })
  svc$report_auth()
  svc$action("set_key")
  out[["kiroCli/failed-key"]] <- svc$view()

  # ---- claudeKiro ----
  plugin <- function(status, backend = "kiro") {
    ns$.new_claude_kiro_addin_plugin(status = function() list(status = status),
                                     backend = function() backend,
                                     schedule = function(fn, delay) NULL,
                                     installer_store = new.env(parent = emptyenv()),
                                     key_files = function() character())
  }
  out[["claudeKiro/missing"]] <- plugin("missing")$config()$state
  out[["claudeKiro/outdated"]] <- plugin("outdated")$config()$state
  out[["claudeKiro/hidden-copilot"]] <- plugin("missing", backend = "copilot")$config()$state

  # ---- copilotService (Kiro proxy status) ----
  sent <- list()
  proxy <- ns$.new_kiro_proxy_service(publish = function(value) sent[[length(sent) + 1L]] <<- value,
                                      launcher = file.path(tempdir(), "no-claude-kiro"),
                                      schedule = function(fn, delay) NULL)
  proxy$start()
  out[["copilotService/kiro-proxy-checking"]] <- sent[[1L]]
  out[["copilotService/kiro-proxy-failed"]] <- sent[[length(sent)]]
  out
}

protocol_fixture_json <- function(value) {
  as.character(jsonlite::toJSON(value, auto_unbox = TRUE, pretty = TRUE, null = "null", na = "null"))
}

protocol_fixture_dir <- function(root) file.path(root, "inst", "protocol", "fixtures")

protocol_write_fixtures <- function(root) {
  cases <- protocol_fixture_cases()
  dir <- protocol_fixture_dir(root)
  written <- character()
  for (name in names(cases)) {
    path <- file.path(dir, paste0(name, ".json"))
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
    writeLines(protocol_fixture_json(cases[[name]]), path)
    written <- c(written, path)
  }
  invisible(written)
}

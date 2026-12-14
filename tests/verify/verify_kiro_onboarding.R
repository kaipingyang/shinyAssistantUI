#!/usr/bin/env Rscript
# Plan 189 (OPT-027) — browser gate for Kiro onboarding. Runs the real Kiro addin
# shell (`.claude_chat_app(backend = "kiro")`) from the INSTALLED package in a
# throwaway HOME with no kiro-cli and no Kiro key. Nothing is downloaded and no
# real key is used:
#   - the install command is a local script that writes a FAKE v3 kiro-cli into
#     $HOME/.local/bin (which is not on the app's PATH);
#   - the fake ACP peer answers "Authentication required" (ACP -32000) while
#     KIRO_API_KEY is absent (FAKE_KIRO_REQUIRE_KEY=1);
#   - "Set Kiro API key" opens the real shipped installer, where a FAKE key is
#     saved into the throwaway ~/.bashrc.
# Flow: missing -> Install (confirm shows command + warning) -> installed ->
# send -> auth notice + hint -> Set Kiro API key -> setup page Part 2 -> Save ->
# key_saved (Kiro restarted) -> send -> reply. 0 console / window errors.
#
# Run from the repo root after `npm run build && R CMD INSTALL .`:
#   Rscript tests/verify/verify_kiro_onboarding.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x

repo <- normalizePath(".", mustWork = TRUE)
peer <- file.path(repo, "tests", "testthat", "fixtures", "fake_kiro_peer.R")
if (!file.exists(peer)) stop("Run from the repository root (fake_kiro_peer.R not found).")
source(file.path(repo, "tests", "verify", "ide_isolation.R"))
source(file.path(repo, "tests", "verify", "window_error_capture.R"))
source(file.path(repo, "tests", "verify", "owned_process_cleanup.R"))
register_owned_process_cleanup()
rscript <- file.path(R.home("bin"), "Rscript")
port <- httpuv::randomPort()

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-60s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}

root <- tempfile("aui-kiro-onboarding-")
home <- file.path(root, "home"); project <- file.path(root, "proj"); sessions <- file.path(root, "sessions")
src <- file.path(root, "fake-cli")
for (d in c(home, project, sessions, src)) dir.create(d, recursive = TRUE)
writeLines("# throwaway HOME: no Kiro key yet", file.path(home, ".bashrc"))

# The fake v3 kiro-cli the "installer" puts in place.
writeLines(c(
  "#!/bin/sh",
  "case \"$1 $2\" in",
  "  '--version '*) echo 'kiro-cli 3.8.0'; exit 0 ;;",
  "  'acp --help') echo 'Start Agent Client Protocol (ACP) agent'; echo '      --agent-engine <ENGINE>'; exit 0 ;;",
  "  'update --check') echo 'You are on the latest version'; exit 0 ;;",
  "  update*) exit 2 ;;",
  "esac",
  sprintf("R_LIBS=%s; export R_LIBS", shQuote(paste(.libPaths(), collapse = ":"))),
  sprintf("exec %s --vanilla %s", shQuote(rscript), shQuote(peer))
), file.path(src, "kiro-cli"))
install_sh <- file.path(src, "install.sh")
writeLines(c(
  "#!/bin/sh",
  "echo 'Fake Kiro CLI installer'",
  "sleep 1",
  "mkdir -p \"$HOME/.local/bin\"",
  sprintf("cp %s \"$HOME/.local/bin/kiro-cli\"", shQuote(file.path(src, "kiro-cli"))),
  "chmod +x \"$HOME/.local/bin/kiro-cli\"",
  "echo 'kiro-cli installed to ~/.local/bin'"
), install_sh)
install_command <- paste("sh", shQuote(install_sh))

out <- file.path(root, "app.out"); err <- file.path(root, "app.err")
base_path <- paste(setdiff(strsplit(Sys.getenv("PATH"), ":")[[1]], path.expand("~/.local/bin")), collapse = ":")
app <- callr::r_bg(function(project, port, home, sessions, path, install_command) {
  Sys.setenv(HOME = home, PATH = path, SHINYASSISTANTUI_KIRO_SESSIONS_DIR = sessions,
             FAKE_KIRO_REQUIRE_KEY = "1")
  Sys.unsetenv("KIRO_API_KEY")
  options(shinyAssistantUI.kiro_cli_install_command = install_command)
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
  # Headless Chromium cannot pass the Workbench proxy: serve the installer on localhost.
  utils::assignInNamespace(".claude_kiro_public_url",
                           function(port, ...) sprintf("http://127.0.0.1:%d/", as.integer(port)),
                           "shinyAssistantUI")
  app <- shinyAssistantUI:::.claude_chat_app(project, prewarm = FALSE, backend = "kiro")
  shiny::runApp(app, host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(project = normalizePath(project), port = port, home = home, sessions = sessions,
               path = base_path, install_command = install_command),
stdout = out, stderr = err, supervise = TRUE)
browser <- setup <- NULL
cleanup <- make_verification_cleanup(function() browser, function() app)
on.exit({ try(setup$close(), silent = TRUE); cleanup() }, add = TRUE)
for (i in 1:200) {
  if (!app$is_alive()) break
  if (file.exists(err) && any(grepl("Listening on", readLines(err, warn = FALSE)))) break
  Sys.sleep(0.25)
}
if (!app$is_alive()) { cat(tail(readLines(err, warn = FALSE), 30), sep = "\n"); stop("app failed to boot") }

chromote::set_chrome_args(unique(c(chromote::default_chrome_args(),
                                   "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
browser <- ChromoteSession$new(width = 1100, height = 900)
errors <- new.env(); errors$console <- character()
browser$Runtime$enable()
browser$Runtime$consoleAPICalled(callback_ = function(m) {
  if (identical(m$type, "error")) errors$console <- c(errors$console, "console.error")
})
browser$Runtime$exceptionThrown(callback_ = function(m) errors$console <- c(errors$console, "exception"))
window_errors <- capture_browser_window_errors(browser, stage = function() "onboarding")
val <- function(js, s = browser) {
  r <- s$Runtime$evaluate(js, returnByValue = TRUE)
  if (!is.null(r$exceptionDetails)) stop(r$exceptionDetails$text)
  r$result$value
}
waitf <- function(js, timeout = 30, s = browser) {
  deadline <- Sys.time() + timeout
  repeat {
    if (isTRUE(tryCatch(val(js, s), error = function(e) FALSE))) return(TRUE)
    if (Sys.time() >= deadline) return(FALSE)
    Sys.sleep(0.2)
  }
}
click <- function(sel, s = browser) {
  p <- val(sprintf(paste0(
    "(function(){const e=document.querySelector(%s);if(!e)return null;",
    "e.scrollIntoView({block:'center',behavior:'instant'});const r=e.getBoundingClientRect();",
    "return JSON.stringify({x:r.left+Math.min(20,r.width/2),y:r.top+r.height/2})})()"),
    toJSON(sel, auto_unbox = TRUE)), s)
  if (is.null(p)) return(FALSE)
  p <- fromJSON(p)
  s$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
  s$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
  TRUE
}
composer <- ".aui-lexical-input[contenteditable='true']"
send <- function(text) {
  click(composer); Sys.sleep(0.3)
  browser$Input$insertText(text = text); Sys.sleep(0.3)
  browser$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  browser$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
body_has <- function(text, s = browser) sprintf("document.body.innerText.includes(%s)", toJSON(text, auto_unbox = TRUE))
notice <- "(document.querySelector('[data-slot=aui_kiro_cli_notice]')||{dataset:{}}).dataset.status||'none'"
status_is <- function(x) sprintf("(%s)===%s", notice, toJSON(x, auto_unbox = TRUE))
slot_text <- function(name) val(sprintf("(document.querySelector('[data-slot=%s]')||{}).textContent||''", name))

browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); browser$Page$loadEventFired()
chk("page mounts", waitf(sprintf("!!document.querySelector(%s)", toJSON(composer, auto_unbox = TRUE)), 40))
chk("missing: install offer shown", waitf(status_is("missing"), 20))
click("[data-slot=aui_kiro_cli_install]")
chk("confirm shows the exact install command",
    waitf("!!document.querySelector('[data-slot=aui_kiro_cli_install_command]')", 5) &&
      identical(slot_text("aui_kiro_cli_install_command"), install_command))
chk("confirm warns about ~/.bashrc and ~/.local/bin",
    identical(slot_text("aui_kiro_cli_install_warning"),
              "The installer may change ~/.bashrc and add files to ~/.local/bin."))
chk("nothing installed before confirming", !file.exists(file.path(home, ".local", "bin", "kiro-cli")))
click("[data-slot=aui_kiro_cli_confirm]")
chk("installing shown", waitf(paste(status_is("installing"), "||", status_is("installed")), 10))
chk("installed (found in ~/.local/bin, not on PATH)", waitf(status_is("installed"), 60),
    slot_text("aui_kiro_cli_text"))
click("[data-slot=aui_kiro_cli_dismiss]")
chk("Close hides the notice", waitf(status_is("none"), 10))

send("hello without a key")
chk("auth error shows the Set Kiro API key notice", waitf(status_is("auth"), 60))
chk("chat error carries the hint", waitf(body_has("click \"Set Kiro API key\" above"), 10))
click("[data-slot=aui_kiro_cli_set_key]")
chk("setup page link appears", waitf("!!document.querySelector('[data-slot=aui_kiro_cli_setup_link]')", 120))
url <- val("document.querySelector('[data-slot=aui_kiro_cli_setup_link]').href")
setup <- ChromoteSession$new(width = 1200, height = 1000)
setup$Page$navigate(url, wait_ = FALSE); try(setup$Page$loadEventFired(timeout_ = 120), silent = TRUE)
chk("setup page Part 2 key field shown",
    waitf("(()=>{const e=document.querySelector('#api_key');return !!e&&e.offsetParent!==null})()", 120, setup))
click("#api_key", setup)
setup$Input$insertText(text = "ksk_FAKEONBOARDINGKEY000000")
click("#btn_key", setup)
chk("setup page reports Key saved", waitf(body_has("Key saved", setup), 30, setup))
chk("key written to the throwaway ~/.bashrc",
    any(grepl("^export KIRO_API_KEY=", readLines(file.path(home, ".bashrc"), warn = FALSE))))
chk("addin notices the key and restarts Kiro", waitf(status_is("key_saved"), 30))
send("hello with a key")
chk("reply after the key is saved", waitf(
  body_has("hello with a key-1"), 60),
  substr(gsub("\\s+", " ", val("document.body.innerText.slice(-300)")), 1, 160))
chk("no auth error on the second send",
    !isTRUE(val("[...document.querySelectorAll('[data-role=assistant]')].at(-1)?.innerText.includes('Authentication required')")))
errs <- c(errors$console, vapply(window_errors(), function(e) e$message %||% "", ""))
chk("0 console / window errors", length(errs) == 0L, paste(errs, collapse = ","))
chk("app alive", app$is_alive())
err_tail <- tail(readLines(err, warn = FALSE), 30)
cleanup()
unlink(root, recursive = TRUE, force = TRUE)
if (length(fail)) { cat("--- app stderr ---\n"); cat(err_tail, sep = "\n"); stop("FAILED: ", paste(fail, collapse = ", ")) }
cat("KIRO_ONBOARDING_VERIFY_DONE\n")

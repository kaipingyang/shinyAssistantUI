#!/usr/bin/env Rscript
# OPT-022 (Plan 185) — browser gate for the kiro-cli v3 requirement and the
# in-addin upgrade. Runs the real Kiro addin shell (`.claude_chat_app(backend =
# "kiro")`) from the INSTALLED package with FAKE `kiro-cli` variants on PATH
# (shell scripts; ACP turns go to tests/testthat/fixtures/fake_kiro_peer.R).
# Never runs a real `kiro-cli update`, no model, no credentials.
#
# Scenario A (kiro-cli 2.9.0, no --agent-engine):
#   notice "needs a kiro-cli with the v3 engine (current 2.9.0)"; a send is
#   refused with the same text; no ACP process starts (no v2 fallback); file
#   history still opens; Upgrade -> confirm -> upgraded to 3.8.0; prewarm starts
#   `acp --agent-engine v3`; the next send streams a reply.
# Scenario B (kiro-cli 3.7.1, update to 3.8.0 available, update fails):
#   offer "kiro-cli 3.8.0 is available (current 3.7.1)"; Cancel on the confirm;
#   failing upgrade shows the error + `kiro-cli update`; Close -> offer again;
#   Later hides it and stays hidden after a reload; `update --check` ran once.
# Both: 0 console errors / exceptions / window errors.
#
# Run from the repo root after `npm run build && R CMD INSTALL .`:
#   Rscript tests/verify/verify_kiro_cli_version.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })

repo <- normalizePath(".", mustWork = TRUE)
peer <- file.path(repo, "tests", "testthat", "fixtures", "fake_kiro_peer.R")
if (!file.exists(peer)) stop("Run from the repository root (fake_kiro_peer.R not found).")
source(file.path(repo, "tests", "verify", "ide_isolation.R"))
source(file.path(repo, "tests", "verify", "window_error_capture.R"))
source(file.path(repo, "tests", "verify", "owned_process_cleanup.R"))
register_owned_process_cleanup()
base_port <- as.integer(Sys.getenv("AUI_KIRO_CLI_VERSION_PORT", "9597"))
rscript <- file.path(R.home("bin"), "Rscript")

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-62s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}

# Fake kiro-cli: version from $D/version; --agent-engine listed for 3.x only;
# `update --check` offers $D/latest; `update --non-interactive` installs it
# (or fails when $D/update_fail exists); anything else is the ACP peer.
write_fake_cli <- function(bin, version, latest = NULL, update_fail = FALSE) {
  d <- file.path(bin, "state"); dir.create(d, recursive = TRUE, showWarnings = FALSE)
  writeLines(version, file.path(d, "version"))
  if (!is.null(latest)) writeLines(latest, file.path(d, "latest"))
  if (update_fail) file.create(file.path(d, "update_fail"))
  writeLines(c(
    "#!/bin/sh",
    sprintf("D=%s", shQuote(d)),
    "echo \"$*\" >> \"$D/calls.log\"",
    "V=$(cat \"$D/version\")",
    "case \"$1 $2\" in",
    "  '--version '*) echo \"kiro-cli $V\"; exit 0 ;;",
    "  'acp --help')",
    "    echo 'Start Agent Client Protocol (ACP) agent'",
    "    case \"$V\" in 3.*) echo '      --agent-engine <ENGINE>' ;; esac",
    "    exit 0 ;;",
    "  'update --check')",
    "    echo 'Checking for updates...'",
    "    if [ -f \"$D/latest\" ] && [ \"$(cat \"$D/latest\")\" != \"$V\" ]; then",
    "      echo \"Update available: $V → $(cat \"$D/latest\")\"",
    "    else echo 'You are on the latest version'; fi",
    "    exit 0 ;;",
    "  'update --non-interactive')",
    "    sleep 1",
    "    if [ -f \"$D/update_fail\" ]; then echo 'error: permission denied writing the kiro-cli binary' >&2; exit 1; fi",
    "    cp \"$D/latest\" \"$D/version\"; touch \"$0\"; echo 'Updated'; exit 0 ;;",
    "  update*) exit 2 ;;",
    "esac",
    sprintf("R_LIBS=%s; export R_LIBS", shQuote(paste(.libPaths(), collapse = ":"))),
    sprintf("exec %s --vanilla %s", shQuote(rscript), shQuote(peer))
  ), file.path(bin, "kiro-cli"))
  Sys.chmod(file.path(bin, "kiro-cli"), "0755")
  d
}

cli_calls <- function(d) {
  log <- file.path(d, "calls.log")
  if (file.exists(log)) readLines(log, warn = FALSE) else character()
}

start_app <- function(root, port, project, home, bin, sessions) {
  out <- file.path(root, "app.out"); err <- file.path(root, "app.err")
  app <- callr::r_bg(function(project, port, home, bin, sessions) {
    Sys.setenv(HOME = home, PATH = paste(bin, Sys.getenv("PATH"), sep = ":"),
               SHINYASSISTANTUI_KIRO_SESSIONS_DIR = sessions,
               # The runner may export its own SHINYASSISTANTUI_HOME; the gate reads
               # the state from this fixture HOME, so pin storage there.
               SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"))
    suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
    app <- shinyAssistantUI:::.claude_chat_app(project, prewarm = FALSE, backend = "kiro")
    shiny::runApp(app, host = "127.0.0.1", port = port, launch.browser = FALSE)
  }, args = list(project = project, port = port, home = home, bin = bin, sessions = sessions),
  stdout = out, stderr = err)
  for (i in 1:160) {
    if (!app$is_alive()) break
    if (file.exists(err) && any(grepl("Listening on", readLines(err, warn = FALSE)))) break
    Sys.sleep(0.25)
  }
  if (!app$is_alive()) {
    cat(tail(readLines(err, warn = FALSE), 30), sep = "\n")
    stop("Kiro shell app failed to boot")
  }
  list(app = app, err = err)
}

chromote::set_chrome_args(unique(c(chromote::default_chrome_args(),
                                   "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))

new_browser <- function(label) {
  b <- ChromoteSession$new(width = 1100, height = 900)
  errors <- new.env(); errors$console <- character()
  b$Runtime$enable()
  b$Runtime$consoleAPICalled(callback_ = function(m) {
    if (identical(m$type, "error")) errors$console <- c(errors$console, "console.error")
  })
  b$Runtime$exceptionThrown(callback_ = function(m) errors$console <- c(errors$console, "exception"))
  window_errors <- capture_browser_window_errors(b, stage = function() label)
  val <- function(js) {
    r <- b$Runtime$evaluate(js, returnByValue = TRUE)
    if (!is.null(r$exceptionDetails)) stop(r$exceptionDetails$text)
    r$result$value
  }
  waitf <- function(js, timeout = 30, interval = 0.15) {
    deadline <- Sys.time() + timeout
    repeat {
      if (isTRUE(tryCatch(val(js), error = function(e) FALSE))) return(TRUE)
      if (Sys.time() >= deadline) return(FALSE)
      Sys.sleep(interval)
    }
  }
  click_sel <- function(sel, index = 0L) {
    js <- sprintf(paste0(
      "(function(){const e=document.querySelectorAll(%s)[%d];if(!e)return null;",
      "e.scrollIntoView({block:'center'});const r=e.getBoundingClientRect();",
      "return JSON.stringify({x:r.left+Math.min(20,r.width/2),y:r.top+r.height/2})})()"),
      toJSON(sel, auto_unbox = TRUE), as.integer(index))
    p <- val(js)
    if (is.null(p)) return(FALSE)
    p <- fromJSON(p)
    b$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
    b$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
    TRUE
  }
  composer <- ".aui-lexical-input[contenteditable='true']"
  send <- function(text) {
    click_sel(composer); Sys.sleep(0.3)
    b$Input$insertText(text = text); Sys.sleep(0.3)
    b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
    b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  }
  open <- function(port) {
    b$Page$navigate(sprintf("http://127.0.0.1:%d/", port))
    b$Page$loadEventFired()
    waitf(sprintf("!!document.querySelector(%s)", toJSON(composer, auto_unbox = TRUE)), 40)
  }
  list(b = b, val = val, waitf = waitf, click = click_sel, send = send, open = open,
       errors = function() c(errors$console, window_errors()))
}

body_has <- function(text) sprintf("document.body.innerText.includes(%s)", toJSON(text, auto_unbox = TRUE))
notice_status <- "(document.querySelector('[data-slot=aui_kiro_cli_notice]')||{dataset:{}}).dataset.status||'none'"
status_is <- function(s) sprintf("(%s)===%s", notice_status, toJSON(s, auto_unbox = TRUE))

fixture <- function(name) {
  root <- tempfile(paste0("aui-kiro-cli-", name, "-"))
  home <- file.path(root, "home"); bin <- file.path(root, "bin")
  sessions <- file.path(root, "kiro-sessions"); project <- file.path(root, "proj")
  for (d in c(home, bin, sessions, project)) dir.create(d, recursive = TRUE)
  list(root = root, home = home, bin = bin, sessions = sessions, project = normalizePath(project))
}

# ── Scenario A: v2-only CLI, gate, then a successful upgrade ────────────────
fa <- fixture("a")
da <- write_fake_cli(fa$bin, version = "2.9.0", latest = "3.8.0")
writeLines(toJSON(list(session_id = "kiro-v2-old", cwd = fa$project,
                       created_at = "2026-11-19T10:00:00Z", updated_at = "2026-11-19T10:00:00Z",
                       title = "Old v2 history", session_state = list(version = "v1")),
                  auto_unbox = TRUE), file.path(fa$sessions, "kiro-v2-old.json"))
rec <- function(kind, text, id) as.character(toJSON(list(version = "v1", kind = kind,
  data = list(message_id = id, content = list(list(kind = "text", data = text)))), auto_unbox = TRUE))
writeLines(c(rec("Prompt", "Old question from v2", "o1"), rec("AssistantMessage", "Old answer from v2", "o2")),
           file.path(fa$sessions, "kiro-v2-old.jsonl"))
sa <- start_app(fa$root, base_port, fa$project, fa$home, fa$bin, fa$sessions)
br <- NULL
cleanup_a <- make_verification_cleanup(function() br$b, function() sa$app)
br <- new_browser("kiro-cli-a")
chk("A: page mounts", br$open(base_port))
chk("A: unsupported notice shown", br$waitf(status_is("unsupported"), 20))
chk("A: notice names the current version",
    isTRUE(br$val(body_has("needs a kiro-cli with the v3 engine (current 2.9.0)"))))
br$send("hello v2")
chk("A: send refused with the v3 message",
    br$waitf(body_has("Click \"Upgrade kiro-cli\" above"), 20))
Sys.sleep(1)
chk("A: no ACP process started (no v2 fallback)",
    !any(grepl("^acp($| --agent-engine)", cli_calls(da))), paste(cli_calls(da), collapse = " | "))
idx <- br$val(paste0("Array.from(document.querySelectorAll('[data-slot=aui_thread-list-item]'))",
                     ".findIndex(e=>e.innerText.includes('Old v2 history'))"))
if (is.numeric(idx) && idx >= 0) br$click("[data-slot=aui_thread-list-item]", idx)
chk("A: old session history opens from its file",
    br$waitf(paste(body_has("Old question from v2"), "&&", body_has("Old answer from v2")), 20))
br$click("[data-slot=aui_kiro_cli_upgrade]")
chk("A: Upgrade asks for confirmation", br$waitf(body_has("replaces your kiro-cli"), 10))
br$click("[data-slot=aui_kiro_cli_confirm]")
chk("A: upgrading progress shown", br$waitf(status_is("upgrading"), 10))
chk("A: upgraded to 3.8.0", br$waitf(paste(status_is("upgraded"), "&&",
                                         body_has("upgraded to 3.8.0")), 30))
chk("A: real update command was the non-interactive one",
    any(cli_calls(da) == "update --non-interactive"))
chk("A: prewarm restarted Kiro with the v3 engine", {
  deadline <- Sys.time() + 20
  while (!any(grepl("^acp --agent-engine v3", cli_calls(da))) && Sys.time() < deadline) Sys.sleep(0.25)
  any(grepl("^acp --agent-engine v3", cli_calls(da)))
})
br$click("[data-slot=aui_kiro_cli_dismiss]")
chk("A: Close hides the notice", br$waitf(status_is("none"), 10))
br$click("[data-slot=aui_thread-list-new]"); Sys.sleep(0.8)
br$send("stream")
chk("A: a new turn streams after the upgrade", br$waitf(body_has("[c03@"), 40))
chk("A: 0 console / window errors", length(br$errors()) == 0L, paste(br$errors(), collapse = ","))
chk("A: app alive", sa$app$is_alive())
err_a <- tail(readLines(sa$err, warn = FALSE), 30)
cleanup_a()

# ── Scenario B: v3 CLI, update offered, failing upgrade, Later remembered ───
fb <- fixture("b")
db <- write_fake_cli(fb$bin, version = "3.7.1", latest = "3.8.0", update_fail = TRUE)
sb <- start_app(fb$root, base_port + 1L, fb$project, fb$home, fb$bin, fb$sessions)
br <- NULL
cleanup_b <- make_verification_cleanup(function() br$b, function() sb$app)
br <- new_browser("kiro-cli-b")
chk("B: page mounts", br$open(base_port + 1L))
chk("B: update offer appears after the background check",
    br$waitf(paste(status_is("update"), "&&",
                   body_has("kiro-cli 3.8.0 is available (current 3.7.1). Upgrade?")), 30))
br$click("[data-slot=aui_kiro_cli_upgrade]")
chk("B: confirmation shown", br$waitf(body_has("replaces your kiro-cli"), 10))
br$click("[data-slot=aui_kiro_cli_cancel]")
chk("B: Cancel returns to the offer without updating",
    br$waitf(status_is("update"), 5) && !any(cli_calls(db) == "update --non-interactive"))
br$click("[data-slot=aui_kiro_cli_upgrade]"); Sys.sleep(0.3)
br$click("[data-slot=aui_kiro_cli_confirm]")
chk("B: failure shows the error", br$waitf(paste(status_is("failed"), "&&",
                                               body_has("permission denied writing")), 30))
chk("B: failure shows the terminal command",
    isTRUE(br$val("(document.querySelector('[data-slot=aui_kiro_cli_command]')||{}).textContent==='kiro-cli update'")))
br$click("[data-slot=aui_kiro_cli_dismiss]")
chk("B: Close after failure shows the offer again", br$waitf(status_is("update"), 10))
br$click("[data-slot=aui_kiro_cli_later]")
chk("B: Later hides the offer", br$waitf(status_is("none"), 10))
chk("B: Later is stored for 3.8.0", {
  saved <- tryCatch(fromJSON(file.path(fb$home, ".shinyassistantui", "kiro", "cli-update.json")),
                    error = function(e) list())
  identical(saved$laterVersion, "3.8.0")
})
chk("B: page reload keeps it hidden", br$open(base_port + 1L) && {
  Sys.sleep(3); isTRUE(br$val(status_is("none")))
})
chk("B: update --check ran once", sum(cli_calls(db) == "update --check") == 1L,
    as.character(sum(cli_calls(db) == "update --check")))
chk("B: 0 console / window errors", length(br$errors()) == 0L, paste(br$errors(), collapse = ","))
chk("B: app alive", sb$app$is_alive())
err_b <- tail(readLines(sb$err, warn = FALSE), 30)
cleanup_b()
unlink(c(fa$root, fb$root), recursive = TRUE, force = TRUE)

if (length(fail)) {
  cat("--- app A stderr ---\n"); cat(err_a, sep = "\n")
  cat("--- app B stderr ---\n"); cat(err_b, sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("KIRO_CLI_VERSION_VERIFY_DONE\n")

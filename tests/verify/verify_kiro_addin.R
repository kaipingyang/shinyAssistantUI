#!/usr/bin/env Rscript
# Spec addin-backend-decoupling 3.1 — browser gate for the "Kiro Chat" shell.
#
# Launches the real addin shell (`.claude_chat_app(backend = "kiro")`, the same
# app that kiro_addin() runs in its Background Job) from the INSTALLED package,
# with a fake `kiro-cli` on PATH (tests/testthat/fixtures/fake_kiro_peer.R, a
# local ACP peer — no network, no model, no credentials), an isolated HOME and an
# isolated Kiro sessions directory. Checks in headless Chromium:
#   1. page mounts (composer present)
#   2. sidebar lists the fake project's Kiro sessions (and not other projects')
#   3. opening one replays its history (ACP session/load)
#   4. sending a message streams a reply
#   5. Kiro's slash commands reach the menu after the first session
#   6. a tool approval card appears; approving completes the tool
#   7. Stop ends a long-running reply
#   8. 0 console errors / exceptions / window errors
# Also: subagent sessions are not listed, Deny works, Stop during a pending
# approval settles the tool card, Claude-only controls are hidden, and every
# child process (app, fake kiro-cli, Chromium) is reaped at the end.
#
# Run from the repo root after `npm run build && R CMD INSTALL .`:
#   Rscript tests/verify/verify_kiro_addin.R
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
# Top-level on.exit() is a no-op under Rscript; this reaps runner-owned
# descendants on any exit (including stop()).
register_owned_process_cleanup()
port <- as.integer(Sys.getenv("AUI_KIRO_ADDIN_PORT", "9583"))

root <- tempfile("aui-kiro-addin-")
home <- file.path(root, "home"); bin <- file.path(root, "bin")
sessions <- file.path(root, "kiro-sessions"); project <- file.path(root, "proj-kiro")
other <- file.path(root, "proj-other")
for (d in c(home, bin, sessions, project, other)) dir.create(d, recursive = TRUE)
project <- normalizePath(project); other <- normalizePath(other)

# Fake kiro-cli: answers the OPT-022 probe (`--version`, `acp --help`,
# `update --check`) like a current v3 CLI; otherwise speaks ACP over stdio.
rscript <- file.path(R.home("bin"), "Rscript")
writeLines(c(
  "#!/bin/sh",
  "case \"$1 $2\" in",
  "  '--version '*) echo 'kiro-cli 3.7.1'; exit 0 ;;",
  "  'acp --help') echo '      --agent-engine <ENGINE>'; exit 0 ;;",
  "  'update --check') echo 'You are on the latest version'; exit 0 ;;",
  "  update*) echo 'refusing a real update in a gate' >&2; exit 1 ;;",
  "esac",
  sprintf("R_LIBS=%s; export R_LIBS", shQuote(paste(.libPaths(), collapse = ":"))),
  sprintf("exec %s --vanilla %s", shQuote(rscript), shQuote(peer))
), file.path(bin, "kiro-cli"))
Sys.chmod(file.path(bin, "kiro-cli"), "0755")

header <- function(id, cwd, updated, title, parent = NULL) {
  fields <- list(
    session_id = id, cwd = cwd, created_at = updated, updated_at = updated,
    title = title, session_created_reason = "subagent",
    session_state = list(version = "v1")
  )
  if (!is.null(parent)) fields$parent_session_id <- parent
  writeLines(toJSON(fields, auto_unbox = TRUE, pretty = TRUE),
             file.path(sessions, paste0(id, ".json")))
}
header("kiro-gate-a", project, "2026-11-20T10:00:00Z", "Gate history alpha")
header("kiro-gate-b", project, "2026-11-21T10:00:00Z", "Gate history beta")
header("kiro-gate-x", other, "2026-11-22T10:00:00Z", "Other project session")
# Same project, but a subagent child (parent_session_id set): must not be listed.
header("kiro-gate-sub", project, "2026-11-23T10:00:00Z", "Subagent child session",
       parent = "kiro-gate-a")
# OPT-016/017: v1 transcripts. A titled session with a transcript is shown from the
# file (no ACP replay); an untitled one shows its first prompt; an unprompted one
# (empty transcript) is hidden instead of showing its raw id.
transcript <- function(id, records) {
  writeLines(vapply(records, function(r) as.character(toJSON(r, auto_unbox = TRUE)), ""),
             file.path(sessions, paste0(id, ".jsonl")))
}
v1_rec <- function(kind, content, id) list(version = "v1", kind = kind,
  data = list(message_id = id, content = content))
header("kiro-gate-f", project, "2026-11-19T10:00:00Z", "Gate file history")
transcript("kiro-gate-f", list(
  v1_rec("Prompt", list(list(kind = "text", data = "File history question")), "f1"),
  v1_rec("AssistantMessage", list(list(kind = "text", data = "File history answer"),
    list(kind = "toolUse", data = list(toolUseId = "fu1", name = "read_file",
                                       input = list(path = "notes.txt")))), "f2"),
  v1_rec("ToolResults", list(list(kind = "toolResult", data = list(toolUseId = "fu1",
    status = "success", content = list(list(kind = "text", data = "file body"))))), "f3")))
header("kiro-gate-u", project, "2026-11-18T10:00:00Z", NULL)
transcript("kiro-gate-u", list(
  v1_rec("Prompt", list(list(kind = "text", data = "Untitled prompt becomes the title")), "u1")))
header("kiro-gate-e", project, "2026-11-24T10:00:00Z", NULL)
file.create(file.path(sessions, "kiro-gate-e.jsonl"))

out <- file.path(root, "app.out"); err <- file.path(root, "app.err")
app <- callr::r_bg(function(project, port, home, bin, sessions) {
  Sys.setenv(HOME = home, PATH = paste(bin, Sys.getenv("PATH"), sep = ":"),
             SHINYASSISTANTUI_KIRO_SESSIONS_DIR = sessions)
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
  app <- shinyAssistantUI:::.claude_chat_app(project, prewarm = FALSE, backend = "kiro")
  shiny::runApp(app, host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(project = project, port = port, home = home, bin = bin, sessions = sessions),
stdout = out, stderr = err)
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
for (i in 1:160) {
  if (!app$is_alive()) break
  if (file.exists(err) && any(grepl("Listening on", readLines(err, warn = FALSE)))) break
  Sys.sleep(0.25)
}
if (!app$is_alive()) {
  cat(tail(readLines(err, warn = FALSE), 30), sep = "\n")
  stop("Kiro shell app failed to boot")
}

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-58s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}

chromote::set_chrome_args(unique(c(chromote::default_chrome_args(),
                                   "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
b <- ChromoteSession$new(width = 1100, height = 900)
console_errors <- character()
b$Runtime$enable()
b$Runtime$consoleAPICalled(callback_ = function(m) {
  if (identical(m$type, "error")) console_errors <<- c(console_errors, "console.error")
})
b$Runtime$exceptionThrown(callback_ = function(m) console_errors <<- c(console_errors, "exception"))
window_errors <- capture_browser_window_errors(b, stage = function() "kiro-addin")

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
key <- function(k, code = k, vk = 13L) {
  b$Input$dispatchKeyEvent(type = "keyDown", key = k, code = code, windowsVirtualKeyCode = vk)
  b$Input$dispatchKeyEvent(type = "keyUp", key = k, code = code, windowsVirtualKeyCode = vk)
}
send <- function(text) {
  click_sel(composer); Sys.sleep(0.3)
  b$Input$insertText(text = text); Sys.sleep(0.3)
  key("Enter")
}
body_has <- function(text) sprintf("document.body.innerText.includes(%s)", toJSON(text, auto_unbox = TRUE))
running_js <- "!!document.querySelector('[aria-label=\"Stop generating\"]')"

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port))
b$Page$loadEventFired()

# 1. mount
chk("page mounts (composer present)", waitf(sprintf("!!document.querySelector(%s)",
                                                     toJSON(composer, auto_unbox = TRUE)), 40))

# 2. sidebar lists this project's Kiro sessions only
chk("sidebar lists both project sessions",
    waitf(paste(body_has("Gate history alpha"), "&&", body_has("Gate history beta")), 30))
chk("sidebar excludes other project's session", !isTRUE(val(body_has("Other project session"))))
chk("sidebar excludes subagent session", !isTRUE(val(body_has("Subagent child session"))))
chk("untitled session shows its first prompt (OPT-017)",
    waitf(body_has("Untitled prompt becomes the title"), 10))
chk("unprompted session hidden, no raw id (OPT-017)",
    !isTRUE(val(paste(body_has("kiro-gate-e"), "||", body_has("kiro-gate-u")))))

# Claude-only controls are not rendered for the Kiro backend.
claude_only <- c(
  "[data-slot=model-selector-trigger]", "[data-slot=aui_model_control]",
  "[data-slot=context-display-trigger]", "[data-slot=aui_usage_footer]",
  "[data-slot=aui_session_raw_usage]"
)
present <- vapply(claude_only, function(sel) isTRUE(val(sprintf(
  "!!document.querySelector(%s)", toJSON(sel, auto_unbox = TRUE)))), logical(1))
chk("Claude-only controls hidden (model / usage / context)", !any(present),
    paste(claude_only[present], collapse = ","))

# 3. open a history session -> ACP session/load replay
idx <- val(paste0("Array.from(document.querySelectorAll('[data-slot=aui_thread-list-item]'))",
                  ".findIndex(e=>e.innerText.includes('Gate history beta'))"))
chk("history item found", is.numeric(idx) && idx >= 0, sprintf("index=%s", idx))
if (is.numeric(idx) && idx >= 0) click_sel("[data-slot=aui_thread-list-item]", idx)
chk("history replays user + assistant text",
    waitf(paste(body_has("Hello Kiro"), "&&", body_has("Second answer")), 30))
chk("history replays tool cards", waitf(body_has("Read a.txt"), 10))

# 3b. OPT-016: a session with a transcript opens from the file; the first send in
# it continues the saved session (lazy ACP session/load), shown by the peer's echo.
idx_f <- val(paste0("Array.from(document.querySelectorAll('[data-slot=aui_thread-list-item]'))",
                    ".findIndex(e=>e.innerText.includes('Gate file history'))"))
if (is.numeric(idx_f) && idx_f >= 0) click_sel("[data-slot=aui_thread-list-item]", idx_f)
opened_at <- Sys.time()
chk("file history shows text + tool card (OPT-016)",
    waitf(paste(body_has("File history question"), "&&", body_has("File history answer"), "&&",
                body_has("read_file")), 15))
cat(sprintf("TIMING file history visible after %.1fs\n", as.numeric(Sys.time() - opened_at, units = "secs")))
chk("file history is not the ACP replay", !isTRUE(val(body_has("Second question"))))
send("session-id")
chk("send in file history continues the saved session (lazy session/load)",
    waitf(body_has("kiro-gate-f"), 30))
chk("history turn finishes", waitf(paste0("!", running_js), 20))

# 4. new conversation, streaming reply
new_thread <- click_sel("[data-slot=aui_thread-list-new]")
chk("new thread button", isTRUE(new_thread))
Sys.sleep(0.8)
send("stream")
sent_at <- Sys.time()
chk("Stop button while the new thread starts", waitf(running_js, 30, 0.05))
cat(sprintf("TIMING stop button after %.1fs (fake peer)\n", as.numeric(Sys.time() - sent_at, units = "secs")))
chk("streaming reply arrives", waitf(body_has("[c05@"), 30))
chk("run finishes", waitf(paste0("!", running_js), 20))

# 5. Kiro slash commands after the first session; Claude client actions absent
click_sel(composer); Sys.sleep(0.2)
b$Input$insertText(text = "/"); Sys.sleep(0.8)
chk("Kiro /compact + /context in slash menu",
    waitf(paste(body_has("Compact the conversation"), "&&", body_has("Show context usage")), 10))
chk("Claude client actions absent from slash menu",
    !isTRUE(val(paste(body_has("Compact conversation"), "||", body_has("Switch model"), "||",
                      body_has("Context usage"), "||", body_has("MCP status")))))
key("Escape", "Escape", 27L)
for (i in 1:3) key("Backspace", "Backspace", 8L)
Sys.sleep(0.3)

# 6. approval card
send("approve")
chk("approval card appears", waitf("!!document.querySelector('.aui-shiny-approval button')", 30))
approved <- val(paste0("(function(){const bs=Array.from(document.querySelectorAll('.aui-shiny-approval button'));",
                       "const y=bs.find(x=>!/deny|reject|no\\b|tell/i.test(x.textContent));",
                       "if(!y)return false;y.click();return true})()"))
chk("clicked approve", isTRUE(approved))
chk("approval recorded", waitf("!!document.querySelector('[data-approval-result=\"approved\"]')", 15))
chk("tool result shown (allow-once)", waitf(body_has("permission:allow-once"), 20))
chk("approval run finishes", waitf(paste0("!", running_js), 20))

# 6b. Deny (fresh thread: the fake peer reuses one tool id per session)
click_sel("[data-slot=aui_thread-list-new]"); Sys.sleep(0.8)
send("deny")
chk("deny: approval card appears", waitf("!!document.querySelector('.aui-shiny-approval button')", 30))
denied <- val(paste0("(function(){const bs=Array.from(document.querySelectorAll('.aui-shiny-approval button'));",
                     "const n=bs.find(x=>/deny|reject/i.test(x.textContent));",
                     "if(!n)return false;n.click();return true})()"))
chk("clicked deny", isTRUE(denied))
chk("denial recorded", waitf("!!document.querySelector('[data-approval-result=\"denied\"]')", 15))
chk("tool result shown (reject-once)", waitf(body_has("permission:reject-once"), 20))
chk("deny run finishes", waitf(paste0("!", running_js), 20))

# 6c. A "pending" tool_call announced before Kiro's permission request (real
# kiro-cli 3.7.1 does this) must not offer approval until the request exists: a
# click before it had no resolver and the later request then waited forever.
click_sel("[data-slot=aui_thread-list-new]"); Sys.sleep(0.8)
send("late-permission")
chk("late permission: card announced", waitf("!!document.querySelector('.aui-shiny-tool')", 20))
chk("late permission: no approval buttons before the request",
    !isTRUE(val("!!document.querySelector('.aui-shiny-approval button')")))
chk("late permission: approval appears with the request",
    waitf("!!document.querySelector('.aui-shiny-approval button')", 10))
val(paste0("(function(){const bs=Array.from(document.querySelectorAll('.aui-shiny-approval button'));",
           "const y=bs.find(x=>!/deny|reject|no\\b|tell/i.test(x.textContent));if(y)y.click()})()"))
chk("late permission: approved tool completes", waitf(body_has("permission:allow-once"), 20))
chk("late permission: run finishes", waitf(paste0("!", running_js), 20))

settled_js <- paste0(
  "(function(){",
  "if(document.querySelector('[data-slot=tool-fallback-trigger][data-status=running]'))return false;",
  "if(document.querySelector('.aui-shiny-tool .animate-spin'))return false;",
  "return !document.querySelector('.aui-shiny-approval button:not([disabled])')})()")

# 7a. Stop while an approval is pending -> run ends, tool card settles
click_sel("[data-slot=aui_thread-list-new]"); Sys.sleep(0.8)
send("permission-stop")
chk("pending approval before Stop", waitf("!!document.querySelector('.aui-shiny-approval button')", 30))
chk("stop button present (pending approval)", isTRUE(val(running_js)))
chk("settled probe is false while approval pending", !isTRUE(val(settled_js)))
click_sel("[aria-label=\"Stop generating\"]")
chk("Stop ends the approval run", waitf(paste0("!", running_js), 15))
chk("tool cards settled after Stop", waitf(settled_js, 10))
chk("stopped tool card still rendered", isTRUE(val("!!document.querySelector('.aui-shiny-tool')")))

# 7b. Stop a long streaming reply
send("long")
chk("long reply starts", waitf(body_has("long-3"), 20))
chk("stop button present", isTRUE(val(running_js)))
click_sel("[aria-label=\"Stop generating\"]")
chk("Stop ends the run", waitf(paste0("!", running_js), 15))
Sys.sleep(1.5)
chk("reply did not run to the end after Stop", !isTRUE(val(body_has("long-100"))))
chk("no running tool card after Stop", waitf(settled_js, 5))

# 8. errors
Sys.sleep(0.5)
chk("0 console errors / exceptions", length(console_errors) == 0L,
    paste(unique(console_errors), collapse = ","))
chk("0 window errors", length(window_errors()) == 0L, as.character(length(window_errors())))
chk("app still alive", app$is_alive())

# 9. cleanup: app tree (incl. fake kiro-cli ACP children) and Chromium reaped
tree_of <- function(pid) {
  kids <- function(p) {
    path <- file.path("/proc", p, "task", p, "children")
    if (!file.exists(path)) return(integer())
    tryCatch(suppressWarnings(scan(path, what = integer(), quiet = TRUE)),
             error = function(e) integer())
  }
  seen <- integer(); frontier <- kids(pid)
  while (length(frontier)) {
    frontier <- setdiff(unique(frontier), seen)
    seen <- c(seen, frontier)
    frontier <- unique(unlist(lapply(frontier, kids), use.names = FALSE))
  }
  seen
}
cmdline <- function(p) {
  raw <- tryCatch(readBin(file.path("/proc", p, "cmdline"), "raw", 4096L), error = function(e) raw())
  raw[raw == as.raw(0L)] <- charToRaw(" ")
  rawToChar(raw)
}
app_tree <- c(app$get_pid(), tree_of(app$get_pid()))
peers <- Filter(function(p) grepl("fake_kiro_peer", cmdline(p), fixed = TRUE), app_tree)
chk("fake kiro-cli ACP peers were running", length(peers) > 0L, paste(peers, collapse = ","))
cleanup()
Sys.sleep(0.5)
alive <- Filter(function(p) dir.exists(file.path("/proc", p)) &&
                  !grepl("^\\s*$", cmdline(p)), app_tree)
chk("app tree + kiro-cli children reaped", length(alive) == 0L, paste(alive, collapse = ","))
app_err_tail <- tail(readLines(err, warn = FALSE), 30)
unlink(root, recursive = TRUE, force = TRUE)

if (length(fail)) {
  cat(app_err_tail, sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("KIRO_ADDIN_VERIFY_DONE\n")

# Plan 203 gate: a Background Job keeps a running reply when its page goes away.
# Real installed package + ClaudeAgentSDK + headless Chromium against a local
# fake Claude CLI (tests/verify/fixtures/claude_keep_runs.py); temporary HOME and
# CLAUDE_CONFIG_DIR, no provider, nothing executed.
#   Rscript tests/verify/verify_keep_runs_on_disconnect.R
#   AUI_SHOTS=/tmp/plan203-shots Rscript tests/verify/verify_keep_runs_on_disconnect.R
# Checks: reply keeps running after a reload and is complete when the thread is
# reopened (no interrupted-turn notice, no interrupt reached the CLI); an approval
# pending when the page left is shown again on the next page and its decision
# completes the reply; a widget without keep_runs_on_disconnect still cancels.
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x) || !length(x) || is.na(x[1])) y else x
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
project <- normalizePath(".")
root <- tempfile("keep-runs-"); dir.create(root, mode = "0700")
sessions <- setNames(paste0(c("11111111", "22222222", "33333333", "44444444"), "-1111-4111-8111-111111111111"),
                     c("Alpha", "Beta", "Gamma", "Delta"))
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(project, root, port, sessions) {
  config <- file.path(root, "claude-config")
  Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config, AUI_KEEP_ROOT = root,
             AUI_KEEP_SECONDS = "20", CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
             SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  options(shinyAssistantUI.claude_idle_start_delay = 0)
  stopifnot(file.copy(file.path(project, "tests/verify/fixtures/claude_keep_runs.py"), file.path(root, "claude")))
  Sys.chmod(file.path(root, "claude"), "0755")
  Sys.setenv(PATH = paste(root, Sys.getenv("PATH"), sep = .Platform$path.sep))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI); library(ClaudeAgentSDK) })
  dir <- file.path(config, "projects", gsub("[^a-zA-Z0-9]", "-", root))
  dir.create(dir, recursive = TRUE)
  for (title in names(sessions)) {
    sid <- sessions[[title]]
    rec <- function(role, content, id, parent) as.character(jsonlite::toJSON(list(
      type = role, uuid = id, parentUuid = parent, sessionId = sid, cwd = root,
      timestamp = "2026-12-06T00:00:00Z", message = list(role = role, content = content)
    ), auto_unbox = TRUE, null = "null"))
    writeLines(c(rec("user", paste0("HELLO_", title), paste0(title, "-u"), NULL),
                 rec("assistant", list(list(type = "text", text = paste0("HISTORY_READY_", title))),
                     paste0(title, "-a"), paste0(title, "-u"))),
               file.path(dir, paste0(sid, ".jsonl")))
  }
  handler <- make_claude_handler(
    options = ClaudeAgentOptions(cwd = root, include_partial_messages = TRUE,
                                 permission_mode = "default", permission_prompt_tool_name = "stdio"),
    session_map_path = file.path(root, "session-map.rds"),
    cwd_provider = function(...) root   # as the addin does
  )
  onStop(attr(handler, "cleanup"))
  ui <- bslib::page_fluid(tags$head(tags$link(rel = "icon", href = "data:,")),
                          assistantUIOutput("chat", height = "94vh"))
  server <- function(input, output, session) {
    embedded <- grepl("embedded=1", isolate(session$clientData$url_search), fixed = TRUE)
    loader <- make_claude_session_loader(file.path(root, "session-map.rds"))
    api <- assistantUIServer(
      "chat", handler, persistence = "server", show_thread_list = TRUE, max_concurrent_runs = 2L,
      keep_runs_on_disconnect = !embedded,
      on_session_load = function(session_id, thread_id, send_thread, cursor = NULL, limit = 50L, project = NULL) {
        loader(session_id, thread_id, send_thread, cursor, limit, project)
      }
    )
    session$onFlushed(function() {
      api$send_sessions(list(sessions = lapply(names(sessions), function(title)
        list(id = sessions[[title]], title = title, project = root))))
    }, once = TRUE)
  }
  runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(project = project, root = root, port = port, sessions = sessions),
supervise = TRUE, stderr = stderr, stdout = file.path(root, "app.out"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit({ cleanup(); unlink(root, recursive = TRUE) }, add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok); cat(sprintf("[%s] %-66s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
for (i in 1:300) {
  if (!app$is_alive() || (file.exists(stderr) && any(grepl("Listening on", readLines(stderr, warn = FALSE), fixed = TRUE)))) break
  Sys.sleep(0.1)
}
b <- ChromoteSession$new(width = 1200, height = 900)
errs <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, "exception"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
has <- function(text) sprintf("document.body.innerText.includes(%s)", toJSON(text, auto_unbox = TRUE))
shot <- function(name) if (nzchar(shots)) writeBin(base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
peer <- function() {
  path <- file.path(root, "peer-events.jsonl")
  if (!file.exists(path)) return(list())
  lapply(readLines(path, warn = FALSE), fromJSON)
}
peer_has <- function(kind, title) any(vapply(peer(), function(e) identical(e$kind, kind) && identical(e$session, sessions[[title]]), logical(1)))
open_page <- function(query = "") {
  b$Page$navigate(sprintf("http://127.0.0.1:%d/%s", port, query)); b$Page$loadEventFired()
  waitf("!!document.querySelector('[contenteditable=true]')", 40)
}
select <- function(title) {
  waitf(sprintf("(()=>{const row=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].find(x=>x.innerText.includes(%s));const btn=row?.querySelector('[data-slot=aui_thread-list-item-trigger]');if(!btn)return false;btn.click();return true})()",
                toJSON(title, auto_unbox = TRUE)), 20) &&
    waitf(has(paste0("HISTORY_READY_", title)), 20)
}
send <- function(text) {
  ev("document.querySelector('[contenteditable=true]').focus(); true"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
waitf_r <- function(pred, secs = 10) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(pred())) return(TRUE); Sys.sleep(0.3) }; FALSE }
reload_and_wait <- function(secs = 3) { b$Page$reload(); Sys.sleep(secs); waitf("!!document.querySelector('[contenteditable=true]')", 40) }

# 1) A streaming reply keeps running after the page reloads.
chk("page opens", open_page())
chk("Alpha history opens", select("Alpha"))
send("SLOW_STREAM")
chk("the reply is streaming", waitf(has("PART_02"), 30))
shot("01-streaming-before-reload")
chk("page reloads (old page gone)", reload_and_wait())
chk("Alpha reopens", select("Alpha"))
# Plan 207: the reopened page shows the reply as running, with Stop, and the rest
# streams in live (later parts appear before the reply ends).
chk("the reopened page shows the reply running with Stop",
    waitf("!!document.querySelector('.aui-composer-cancel:not([disabled])')", 10))
max_part <- function() as.integer(ev("Math.max(-1,...[...document.body.innerText.matchAll(/PART_(\\d{2})/g)].map(m=>+m[1]))") %||% -1L)
seen_at_reopen <- max_part()
chk("later parts stream in live before the reply ends",
    waitf(sprintf("(()=>{const t=document.body.innerText;const p=[...t.matchAll(/PART_(\\d{2})/g)].map(m=>+m[1]);return p.length&&Math.max(...p)>%d&&!t.includes('SLOW_STREAM_DONE')})()",
                  seen_at_reopen), 20), sprintf("(at reopen: %d)", seen_at_reopen))
shot("02a-live-tail-after-reopen")
chk("the reply finishes while/after the page was away", waitf(has("SLOW_STREAM_DONE"), 45))
chk("the running state clears when the reply ends",
    waitf("!document.querySelector('.aui-composer-cancel:not([disabled])')", 15))
chk("the final reply is not duplicated",
    isTRUE(ev("(document.body.innerText.match(/SLOW_STREAM_DONE/g)||[]).length===1")))
shot("02-complete-after-reopen")
chk("no interrupted-turn notice", isTRUE(ev("!document.querySelector('[data-slot=aui_interrupted_turn]')")))
chk("the CLI was never interrupted", !peer_has("interrupt", "Alpha") && peer_has("stream_completed", "Alpha"))

# 2) An approval pending when the page left waits for the next page.
chk("Beta history opens", select("Beta"))
send("SLOW_APPROVAL")
chk("approval card shown", waitf(has("Kept approval"), 30))
chk("page reloads with the approval pending", reload_and_wait())
Sys.sleep(1)
chk("the CLI is still waiting (no decision yet)", !peer_has("permission_decided", "Beta"))
chk("Beta reopens", select("Beta"))
chk("no interrupted-turn notice while the approval waits",
    isTRUE(ev("!document.querySelector('[data-slot=aui_interrupted_turn]')")))
chk("the approval is offered again on the new page",
    waitf("[...document.querySelectorAll('button')].some(b=>b.innerText.trim()==='Approve'&&!b.disabled)", 30))
shot("03-approval-on-new-page")
ev("[...document.querySelectorAll('button')].find(b=>b.innerText.trim()==='Approve'&&!b.disabled).click(); true")
chk("its decision completes the reply", waitf(has("KEPT_APPROVAL_DONE"), 30))
chk("the CLI got an allow decision", any(vapply(peer(), function(e) identical(e$kind, "permission_decided") &&
                                                     identical(e$session, sessions[["Beta"]]) && isTRUE(e$allowed), logical(1))))
shot("04-approval-done")

# 3) An embedded widget (no keep option) still cancels when its page goes away.
# 3) Stop from the reopened page ends the background reply (Plan 207).
chk("Delta history opens", select("Delta"))
send("SLOW_STREAM")
chk("Delta reply streaming", waitf(has("PART_02"), 30))
chk("page reloads during the Delta reply", reload_and_wait())
chk("Delta reopens", select("Delta"))
chk("Stop is offered on the reopened page", waitf("!!document.querySelector('.aui-composer-cancel:not([disabled])')", 10))
ev("document.querySelector('.aui-composer-cancel').click(); true")
chk("Stop interrupts the CLI", waitf_r(function() peer_has("interrupt", "Delta"), 15))
chk("the running state clears after Stop",
    waitf("!document.querySelector('.aui-composer-cancel:not([disabled])')", 15))
shot("03-stopped-after-reopen")

chk("embedded page opens", open_page("?embedded=1"))
chk("Gamma history opens", select("Gamma"))
send("SLOW_STREAM")
chk("embedded reply streaming", waitf(has("PART_02"), 30))
b$Page$reload()  # a reload, not a navigation: the back/forward cache could keep the old page connected
t <- Sys.time() + 20; while (Sys.time() < t && !peer_has("interrupt", "Gamma")) Sys.sleep(0.3)
chk("closing the embedded page interrupts the CLI", peer_has("interrupt", "Gamma"))

chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) {
  cat("peer events:\n")
  for (e in peer()) cat(" ", names(sessions)[match(e$session, sessions)] %||% e$session, e$kind,
                         paste(unlist(e[setdiff(names(e), c("kind", "session", "at"))]), collapse = " "), "\n")
  cat(tail(readLines(stderr, warn = FALSE), 40), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("KEEP_RUNS_DONE\n")

#!/usr/bin/env Rscript
# Plan 201 (OPT-040) — when the IDE page reloads and the Viewer does not show the
# addin again, the Background Job shows it again by itself; it never takes the
# Viewer back when only the addin page was replaced, and never after Quit.
# Plan 211 (0.5.7.9053): the default wait is 4 s since 0.5.8.9002 (6 s in 9054,
# 10 s in 9053; main session checks every 1 s),
# and the page the restore brings back reopens the conversation (and draft) the
# previous page showed; a page the IDE restored by itself starts as before.
# 0.5.8.9002: while the page stays away the Job keeps asking (15/30/60 s, then every
# 60 s; 4 s here) and says each try in its output; the page coming back stops it.
# 0.5.9.9010: a hidden page whose frame is torn down after its WebSocket dropped,
# with the Job never seeing the session end (played by
# tests/verify/fixtures/hold_close_proxy.py, which swallows the WebSocket close), is
# restored within seconds through the page's unload beacon instead of after the
# hidden-page limit.
#
# The IDE is played by a same-origin parent page (served by the Job app) that holds
# the addin page in an iframe, like the RStudio Viewer pane. The app runs the way
# the Background Job runs it (`.claude_run_in_job`) with a temporary HOME; inside
# that process the Job's request to the main session ("show the page again")
# appends a line to a file instead.
#   R_LIBS=<lib with this build> Rscript tests/verify/verify_viewer_restore.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x
GRACE <- 3
RETRY <- 4   # every retry interval in this gate (15/30/60 s by default)

work <- tempfile("viewer-restore-")
dir.create(file.path(work, "home"), recursive = TRUE)
dir.create(file.path(work, "gate"))
# The "IDE" restores the Viewer after a reload unless sessionStorage says it lost it
# (what Workbench did on 2026-12-05: Viewer frame at about:blank after the reload).
# Reloads are used rather than navigating away: a navigation can keep the old page
# (and its WebSocket) in the back/forward cache, which an IDE reload never does.
writeLines(c(
  "<!DOCTYPE html><html><head><title>IDE</title></head><body style='margin:0'>",
  "<iframe id='viewer' title='Viewer Pane' style='width:900px;height:640px;border:0'></iframe>",
  "<script>if (location.search.indexOf('restore=1') >= 0) { sessionStorage.removeItem('lostViewer'); history.replaceState(null, '', location.pathname); }",
  "document.getElementById('viewer').src = sessionStorage.getItem('lostViewer') === '1' ? 'about:blank' : '/';</script>",
  "</body></html>"
), file.path(work, "gate", "ide.html"))
reopen_log <- file.path(work, "reopen.log")

project <- file.path(work, "project"); dir.create(project)
# Two saved conversations for the sidebar (read from the temporary HOME).
sessions_dir <- file.path(work, "home", ".claude", "projects", gsub("[^a-zA-Z0-9]", "-", normalizePath(project)))
dir.create(sessions_dir, recursive = TRUE)
write_session <- function(id, question, reply, stamp) {
  rec <- function(role, content, uuid, parent) as.character(jsonlite::toJSON(list(
    type = role, uuid = uuid, parentUuid = parent, sessionId = id, cwd = normalizePath(project),
    timestamp = stamp, message = list(role = role, content = content)
  ), auto_unbox = TRUE, null = "null"))
  writeLines(c(rec("user", question, paste0(id, "-u"), NULL),
               rec("assistant", list(list(type = "text", text = reply)), paste0(id, "-a"), paste0(id, "-u"))),
             file.path(sessions_dir, paste0(id, ".jsonl")))
}
write_session("11111111-1111-4111-8111-111111111111", "FIRST_QUESTION", "FIRST_REPLY", "2026-12-01T00:00:00Z")
write_session("22222222-2222-4222-8222-222222222222", "SECOND_QUESTION", "SECOND_REPLY", "2026-12-02T00:00:00Z")
spec <- file.path(work, "spec.rds")
saveRDS(list(project = normalizePath(project), prewarm = FALSE, permission_mode = "default",
             .claude_bg_nonce = "nonce-restore", .claude_bg_mode = "chat"), spec)
port <- httpuv::randomPort()
proc <- callr::r_bg(function(spec, port, work, grace, reopen_log, retry) {
  Sys.setenv(SHINYASSISTANTUI_HOME = file.path(work, "storage"), HOME = file.path(work, "home"),
             SHINYASSISTANTUI_DIAGNOSTICS = "1")
  options(shinyAssistantUI.viewer_restore_grace_secs = grace,
          # The diagnostics writer starts slowly on a busy session; this gate checks events, not startup speed.
          shinyAssistantUI.diagnostics_ready_timeout = 30)
  # Short retry intervals for the gate (0.5.8.9002; older builds have no retries).
  make <- getFromNamespace(".new_viewer_restore", "shinyAssistantUI")
  if ("retry_delays" %in% names(formals(make))) {
    formals(make)$retry_delays <- c(retry, retry, retry)
    assignInNamespace(".new_viewer_restore", make, "shinyAssistantUI")
  }
  # The Job asks the main session through a request file next to its log; record
  # each request instead (the main-session watcher has its own unit tests and the
  # real-RStudio case .claude/skills/shinyassistantui-ide-cases/scripts/case_viewer_restore.R).
  assignInNamespace(".viewer_restore_request", function(path, ...) {
    cat(format(Sys.time(), "%H:%M:%OS3"), basename(path), "\n", file = reopen_log, append = TRUE)
    invisible(TRUE)
  }, "shinyAssistantUI")
  shiny::addResourcePath("gate", file.path(work, "gate"))
  run <- getFromNamespace(".claude_run_in_job", "shinyAssistantUI")
  run(spec, port, log_path = file.path(work, "job.log"), nonce = "nonce-restore", mode = "chat")
}, args = list(spec = spec, port = port, work = work, grace = GRACE, reopen_log = reopen_log, retry = RETRY),
supervise = TRUE, stdout = file.path(work, "app.out"), stderr = file.path(work, "app.err"))
for (i in 1:300) {
  if (!proc$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE },
                                   error = function(e) FALSE)) break
  Sys.sleep(0.1)
}
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() proc)
on.exit(cleanup(), add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-66s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
reopens <- function() if (file.exists(reopen_log)) length(readLines(reopen_log, warn = FALSE)) else 0L
app_out <- function() paste(c(
  if (file.exists(file.path(work, "app.out"))) readLines(file.path(work, "app.out"), warn = FALSE),
  if (file.exists(file.path(work, "app.err"))) readLines(file.path(work, "app.err"), warn = FALSE)
), collapse = "\n")

b <- ChromoteSession$new(width = 1000, height = 720)
errors <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(e) errors <<- c(errors, e$exceptionDetails$text %||% "exception"))
b$Runtime$consoleAPICalled(callback_ = function(e) if (identical(e$type, "error"))
  errors <<- c(errors, paste(vapply(e$args, function(a) as.character(a$value %||% a$description %||% ""), ""), collapse = " ")))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 15) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
frame_mounted <- paste0(
  "(()=>{try{const d=document.getElementById('viewer').contentDocument;",
  "return !!d.querySelector('.aui-lexical-input[contenteditable=true]')}catch(e){return false}})()")
open_ide <- function() {
  invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d/gate/ide.html?restore=1", port))); Sys.sleep(1)
  waitf(frame_mounted, 40)
}
# Reload the IDE page; with `lose = TRUE` it comes back with an empty Viewer.
reload_ide <- function(lose) {
  ev(if (lose) "sessionStorage.setItem('lostViewer','1'); true" else "sessionStorage.removeItem('lostViewer'); true")
  invisible(b$Page$reload()); Sys.sleep(1)
}

# 0. Plan 211 defaults (checked in the build under test).
defaults <- callr::r(function() {
  ns <- asNamespace("shinyAssistantUI")
  c(grace = if (exists(".viewer_restore_grace_secs", ns)) get(".viewer_restore_grace_secs", ns)() else
      formals(get(".new_viewer_restore", ns))$grace,
    interval = formals(get(".watch_viewer_restore", ns))$interval)
})
chk("default wait is 4 s and the main session checks every 1 s",
    identical(unname(defaults), c(4, 1)), paste(names(defaults), defaults, collapse = " "))
wait_until <- function(test, secs) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(test())) return(TRUE); Sys.sleep(0.3) }; FALSE }

in_frame <- function(js) ev(paste0("(()=>{try{const d=document.getElementById('viewer').contentDocument;", js, "}catch(e){return null}})()"))
frame_text_has <- function(text) isTRUE(in_frame(sprintf("return !!d.querySelector('.aui-thread-viewport, [data-slot=aui_thread-viewport]')?.textContent.includes(%s) || d.body.textContent.includes(%s)", toJSON(text, auto_unbox = TRUE), toJSON(text, auto_unbox = TRUE))))
composer_text <- function() in_frame("return d.querySelector('.aui-lexical-input[contenteditable=true]')?.textContent||''") %||% ""
open_thread <- function(title) isTRUE(in_frame(sprintf(
  "const e=[...d.querySelectorAll('[data-slot=aui_thread-list-item]')].find(e=>(e.querySelector('[data-slot=aui_thread-list-item-title]')?.textContent||'').includes(%s));if(!e)return false;(e.querySelector('[data-slot=aui_thread-list-item-trigger]')||e.querySelector('button')||e).click();return true",
  toJSON(title, auto_unbox = TRUE))))
wait_frame <- function(test, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(test())) return(TRUE); Sys.sleep(0.3) }; FALSE }

# 1. The IDE reloads and the Viewer does not come back: the Job shows it again once,
#    and the page it brings back reopens the conversation and draft (Plan 211).
chk("addin page mounts inside the IDE's Viewer frame", open_ide())
Sys.sleep(1)
chk("the sidebar lists the saved conversations", wait_frame(function() frame_text_has("SECOND_QUESTION")))
chk("open the second conversation", open_thread("SECOND_QUESTION") && wait_frame(function() frame_text_has("SECOND_REPLY")))
in_frame("d.querySelector('.aui-lexical-input[contenteditable=true]').focus(); return true"); Sys.sleep(0.3)
b$Input$insertText(text = "DRAFT_KEPT"); Sys.sleep(1.5)
chk("a draft is typed", grepl("DRAFT_KEPT", composer_text(), fixed = TRUE), composer_text())
reload_ide(lose = TRUE)
chk("after the reload the Viewer frame is empty", isTRUE(ev("document.getElementById('viewer').src==='about:blank'")))
Sys.sleep(GRACE + 3)
chk("IDE reload without the page coming back asks for the page", reopens() >= 1L,
    sprintf("reopens=%d", reopens()))
# 0.5.8.9002: the first shows are lost (the IDE had not reconnected yet, like a
# Workbench sign-in): nothing shows the page here, so the Job asks again.
chk("the Job asks again while the page stays away (try 2 and 3)",
    wait_until(function() reopens() >= 3L, 2 * RETRY + 8), sprintf("reopens=%d", reopens()))
chk("the Job output gives each try with its time and the next interval",
    grepl("\\[ADDIN\\] [0-9]{2}:[0-9]{2}:[0-9]{2} Asked RStudio to show the addin \\(try 1\\)\\. Next try in 4 s", app_out()) &&
      grepl("\\[ADDIN\\] [0-9]{2}:[0-9]{2}:[0-9]{2} Not back yet\\. Asked again \\(try 3\\)\\. Next try in 4 s\\.", app_out()),
    paste(utils::tail(grep("\\[ADDIN\\]", strsplit(app_out(), "\n")[[1]], value = TRUE), 4), collapse = " | "))
# This show works (played by loading the Viewer frame; a navigation of the IDE page
# could keep a live page in the back/forward cache).
ev("document.getElementById('viewer').src='/'; true")
chk("the restored page mounts", waitf(frame_mounted, 40))
chk("the Job output says the page is back and after which try",
    wait_until(function() grepl("The addin page is back after [0-9]+ s \\(try [3-9]\\)\\.", app_out()), 10),
    paste(utils::tail(grep("\\[ADDIN\\]", strsplit(app_out(), "\n")[[1]], value = TRUE), 2), collapse = " | "))
asked <- reopens(); Sys.sleep(RETRY + 2)
chk("no more asks once the page is back", reopens() == asked, sprintf("reopens=%d -> %d", asked, reopens()))
life <- if (file.exists(file.path(work, "job.log"))) readLines(file.path(work, "job.log"), warn = FALSE) else character()
chk("the lifecycle log records each ask and the page coming back",
    any(grepl("event=viewer_restore_request .*attempt=1 next_secs=4", life)) &&
      any(grepl("event=viewer_restore_back .*attempt=[3-9]", life)),
    paste(utils::tail(grep("viewer_restore", life, value = TRUE), 2), collapse = " | "))
chk("the restored page reopens the conversation it showed",
    wait_frame(function() frame_text_has("SECOND_REPLY"), 30))
chk("the restored page keeps the unsent draft",
    wait_frame(function() grepl("DRAFT_KEPT", composer_text(), fixed = TRUE), 15), composer_text())
if (nzchar(Sys.getenv("AUI_SHOTS"))) {
  dir.create(Sys.getenv("AUI_SHOTS"), recursive = TRUE, showWarnings = FALSE)
  b$screenshot(file.path(Sys.getenv("AUI_SHOTS"), "restore-reopens-conversation.png"))
}

# 2. The IDE reloads and restores the Viewer itself: the Job does nothing.
chk("the IDE still shows the addin", waitf(frame_mounted, 10))
reload_ide(lose = FALSE)
chk("the restored Viewer frame mounts again", waitf(frame_mounted, 40))
Sys.sleep(2)
chk("a page the IDE restored by itself starts as before (no conversation reopened)",
    !frame_text_has("SECOND_REPLY") && !grepl("DRAFT_KEPT", composer_text(), fixed = TRUE))
before <- reopens()
Sys.sleep(GRACE + 2)
chk("no reopen when the Viewer came back by itself", reopens() == before, sprintf("reopens=%d -> %d", before, reopens()))

# 3. The Viewer is emptied without an IDE reload (Workbench, 2026-12-06): the page
#    leaves with no IDE unload; the Job asks again. (Whether the main session then
#    leaves the Viewer to other content is unit-tested and covered in real RStudio.)
before <- reopens()
ev("document.getElementById('viewer').src='about:blank'; true")
Sys.sleep(GRACE + 3)
chk("an emptied Viewer without an IDE reload is restored too", reopens() > before,
    sprintf("reopens=%d -> %d", before, reopens()))
chk("the Job output says how to close it for good",
    grepl("Use Quit addin to close it for good", app_out(), fixed = TRUE))

# 3b. 0.5.9.9010: the page goes hidden, its WebSocket drops, then the Viewer frame is
#     torn down; the Job never sees the session end. The unload beacon ends it.
proxy_port <- httpuv::randomPort()
freeze <- file.path(work, "freeze-ws")
proxy <- processx::process$new("python3", c("-I", file.path(aui_source_root(), "tests/verify/fixtures/hold_close_proxy.py"),
                                            proxy_port, port, freeze), cleanup = TRUE)
on.exit(try(proxy$kill(), silent = TRUE), add = TRUE)
Sys.sleep(1)
invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d/gate/ide.html?restore=1", proxy_port))); Sys.sleep(1)
chk("IDE page opens for the beacon check (through the proxy)", waitf(frame_mounted, 40))
Sys.sleep(1.5)
in_frame(paste0("Object.defineProperty(d,'visibilityState',{configurable:true,get:()=>'hidden'});",
                "d.dispatchEvent(new Event('visibilitychange'));return true"))
Sys.sleep(1.5)
before <- reopens()
life_lines <- function() if (file.exists(file.path(work, "job.log"))) readLines(file.path(work, "job.log"), warn = FALSE) else character()
life_before <- length(life_lines())
file.create(freeze)                                   # the app stops hearing this WebSocket
cut_at <- Sys.time()
ev(paste0("(()=>{const f=document.getElementById('viewer');",
          "try{f.contentWindow.Shiny.shinyapp.$socket.close()}catch(e){}",
          "f.src='about:blank';return true})()"))
restored <- wait_until(function() reopens() > before, 8)
took <- as.numeric(difftime(Sys.time(), cut_at, units = "secs"))
chk("a hidden page torn down after its WebSocket dropped is restored within ~6 s (beacon)",
    restored && took <= 7, sprintf("reopens=%d -> %d after %.1f s", before, reopens(), took))
new_life <- utils::tail(life_lines(), -life_before)
chk("the lifecycle log ends that page by its beacon and the open count drops to 0",
    any(grepl("event=page_end .*open_sessions=0.*reason=beacon_page_hide|event=page_end .*reason=beacon_page_hide.*open_sessions=0", new_life)) &&
      any(grepl("event=page_left .*reason=last_page", new_life)),
    paste(grep("page_end|page_left", new_life, value = TRUE), collapse = " | "))

# 4. Quit addin, then the IDE reloads without the Viewer: never reopened.
chk("IDE page opens for the Quit check", open_ide())
in_frame("d.querySelector('[data-slot=aui_addin_quit]').click(); return true")
waitf("(()=>{try{return !!document.getElementById('viewer').contentDocument.querySelector('[data-slot=aui_addin_quit_confirm_button]')}catch(e){return false}})()", 10)
in_frame("d.querySelector('[data-slot=aui_addin_quit_confirm_button]').click(); return true")
chk("Quit shows the stopped screen",
    waitf("(()=>{try{return document.getElementById('viewer').contentDocument.querySelector('[data-slot=aui_addin_stopped]')?.getAttribute('data-phase')==='stopped'}catch(e){return false}})()", 15))
before <- reopens()
reload_ide(lose = TRUE)
Sys.sleep(GRACE + RETRY + 2)
chk("no reopen after Quit", reopens() == before, sprintf("reopens=%d -> %d", before, reopens()))

# Diagnostics: page sessions and the restore are recorded, without identifiers.
rows <- unlist(lapply(list.files(work, pattern = "^diag-.*\\.jsonl$", recursive = TRUE, full.names = TRUE, all.files = TRUE),
                      function(f) grep("\"page_session\"", readLines(f, warn = FALSE), value = TRUE, fixed = TRUE)))
if (length(fail) || !length(rows)) {
  diag_files <- list.files(work, pattern = "^diag-", recursive = TRUE, full.names = TRUE, all.files = TRUE)
  cat("diagnostics files:", length(diag_files), "\n")
  for (f in diag_files) cat(" ", basename(dirname(f)), basename(f), length(readLines(f, warn = FALSE)), "lines; events:",
                            paste(unique(sub(".*\"event\":\"([a-z_]+)\".*", "\\1", readLines(f, warn = FALSE))), collapse = ","), "\n")
  cat("page_session rows:\n", paste(rows, collapse = "\n"), "\n")
}
chk("diagnostics record page_session start/end/restore",
    any(grepl("\"phase\":\"restore\"", rows, fixed = TRUE)) &&
      any(grepl("\"unload\":\"ide_unload\"", rows, fixed = TRUE)) &&
      any(grepl("\"phase\":\"start\"", rows, fixed = TRUE)),
    sprintf("%d rows", length(rows)))
chk("no console errors or exceptions", !length(errors), paste(head(errors, 3), collapse = " | "))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("VIEWER_RESTORE_DONE\n")

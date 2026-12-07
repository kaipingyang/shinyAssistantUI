#!/usr/bin/env Rscript
# Plan 201 (OPT-040) — when the IDE page reloads and the Viewer does not show the
# addin again, the Background Job shows it again by itself; it never takes the
# Viewer back when only the addin page was replaced, and never after Quit.
# Plan 211 (0.5.7.9053): the default wait is 6 s since 9054 (10 s in 9053; main
# session checks every 1 s),
# and the page the restore brings back reopens the conversation (and draft) the
# previous page showed; a page the IDE restored by itself starts as before.
#
# The IDE is played by a same-origin parent page (served by the Job app) that holds
# the addin page in an iframe, like the RStudio Viewer pane. The app runs the way
# the Background Job runs it (`.claude_run_in_job`) with a temporary HOME; inside
# that process the Job's request to the main session ("show the page again")
# appends a line to a file instead.
#   R_LIBS=<lib with this build> Rscript tests/verify/verify_viewer_restore.R
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x
GRACE <- 3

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
proc <- callr::r_bg(function(spec, port, work, grace, reopen_log) {
  Sys.setenv(SHINYASSISTANTUI_HOME = file.path(work, "storage"), HOME = file.path(work, "home"),
             SHINYASSISTANTUI_DIAGNOSTICS = "1")
  options(shinyAssistantUI.viewer_restore_grace_secs = grace,
          # The diagnostics writer starts slowly on a busy session; this gate checks events, not startup speed.
          shinyAssistantUI.diagnostics_ready_timeout = 30)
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
}, args = list(spec = spec, port = port, work = work, grace = GRACE, reopen_log = reopen_log),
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
chk("default wait is 6 s and the main session checks every 1 s",
    identical(unname(defaults), c(6, 1)), paste(names(defaults), defaults, collapse = " "))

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
chk("IDE reload without the page coming back reopens the Viewer once", reopens() == 1L,
    sprintf("reopens=%d", reopens()))
Sys.sleep(GRACE + 1)
chk("no second reopen while nobody connects", reopens() == 1L, sprintf("reopens=%d", reopens()))
# The main session shows the page again (played by loading the Viewer frame; a
# navigation of the IDE page could keep a live page in the back/forward cache).
ev("document.getElementById('viewer').src='/'; true")
chk("the restored page mounts", waitf(frame_mounted, 40))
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
Sys.sleep(GRACE + 2)
chk("no reopen when the Viewer came back by itself", reopens() == 1L, sprintf("reopens=%d", reopens()))

# 3. The Viewer is emptied without an IDE reload (Workbench, 2026-12-06): the page
#    leaves with no IDE unload; the Job asks again. (Whether the main session then
#    leaves the Viewer to other content is unit-tested and covered in real RStudio.)
ev("document.getElementById('viewer').src='about:blank'; true")
Sys.sleep(GRACE + 3)
chk("an emptied Viewer without an IDE reload is restored too", reopens() == 2L,
    sprintf("reopens=%d", reopens()))
chk("the Job output says how to close it for good",
    grepl("Use Quit addin to close it for good", app_out(), fixed = TRUE))

# 4. Quit addin, then the IDE reloads without the Viewer: never reopened.
chk("IDE page opens for the Quit check", open_ide())
in_frame("d.querySelector('[data-slot=aui_addin_quit]').click(); return true")
waitf("(()=>{try{return !!document.getElementById('viewer').contentDocument.querySelector('[data-slot=aui_addin_quit_confirm_button]')}catch(e){return false}})()", 10)
in_frame("d.querySelector('[data-slot=aui_addin_quit_confirm_button]').click(); return true")
chk("Quit shows the stopped screen",
    waitf("(()=>{try{return document.getElementById('viewer').contentDocument.querySelector('[data-slot=aui_addin_stopped]')?.getAttribute('data-phase')==='stopped'}catch(e){return false}})()", 15))
reload_ide(lose = TRUE)
Sys.sleep(GRACE + 2)
chk("no reopen after Quit", reopens() == 2L, sprintf("reopens=%d", reopens()))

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

#!/usr/bin/env Rscript
# 0.5.8.9039 — after the 2026-12-15 06:11 blank Viewer (the Job silent for 85 s).
#
#   1. Diagnostics writer and a held retention lock: the gate holds the lock when the
#      Job starts; the writer waits ("busy" state file), writes once it is released,
#      and the lifecycle log says diagnostics_start category=ok, no disable.
#   2. Job event loop stuck for 20 s (a controllable Sys.sleep in the Job app): the
#      page shows "not responding" after the 5 s pong timeout; the main-session
#      watchdog (run here through .watch_viewer_restore and later) says so once and
#      never blocks; when the Job is back the page recovers by itself and the Job
#      lifecycle log has job_not_responding then job_responding.
#   3. Ghost session: a second page whose heartbeat is switched off leaves the open
#      count once silent (0.5.9.9010, page_end silent); once the page with a heartbeat
#      leaves, the Job still asks for its page again (page_left last_page, open 0).
#   4. Stable network-watch key: a new Job on the same address (same browser storage
#      origin) reports what the previous Job's page left (previous_page rows).
# 0.5.8.9045 (after the 2026-12-15 10:47 and 10:51 reports):
#   2b. Hidden page: the frame says it is hidden (visibilityState overridden in the
#      page, the visibilitychange event fired; headless Chromium never hides a frame
#      by itself) and its heartbeat is throttled to one ping a minute, answered 6 s
#      late (what Chrome does to a hidden tab). For AUI_HIDDEN_SECS (300) the Job
#      writes no restore request and the page never shows "not responding"; shown
#      again, it pings at once and stays connected.
#   2c. Reconnect while the Job is stuck: the reloaded page reopens the conversation.
#   2d. Viewer restore: the page the Job brings back reopens the conversation.
# The app runs the way the Background Job runs it (.claude_run_in_job) with a
# temporary HOME and storage. Run on a Workbench Pod with a temporary library:
#   AUI_SOURCE_ROOT=<tree> R_LIBS=<lib with this build> Rscript tests/verify/verify_whitescreen_watch.R
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite); library(shinyAssistantUI) })
`%||%` <- function(x, y) if (is.null(x)) y else x
ns <- asNamespace("shinyAssistantUI")
HEARTBEAT <- 5
STUCK_SECS <- 20
HIDDEN_SECS <- as.numeric(Sys.getenv("AUI_HIDDEN_SECS", "300"))

real_home <- Sys.getenv("AUI_REAL_HOME", path.expand("~"))
real_home_dirs <- file.path(real_home, c(".shinyassistantui/logs/jobs", ".shinyassistantui/diagnostics", ".shinyassistantui/logs"))
real_before <- lapply(real_home_dirs, function(d) if (dir.exists(d)) sort(list.files(d, all.files = TRUE, no.. = TRUE)) else character())

work <- tempfile("whitescreen-watch-", tmpdir = Sys.getenv("AUI_GATE_TMP", tempdir()))
dir.create(file.path(work, "home"), recursive = TRUE)
dir.create(file.path(work, "gate"))
writeLines(c(
  "<!DOCTYPE html><html><head><title>IDE</title></head><body style='margin:0'>",
  "<iframe id='viewer' title='Viewer Pane' style='width:900px;height:640px;border:0' src='/'></iframe>",
  "</body></html>"
), file.path(work, "gate", "ide.html"))
project <- file.path(work, "project"); dir.create(project)
# A saved conversation for the sidebar (read from the temporary HOME).
sessions_dir <- file.path(work, "home", ".claude", "projects", gsub("[^a-zA-Z0-9]", "-", normalizePath(project)))
dir.create(sessions_dir, recursive = TRUE)
local({
  id <- "22222222-2222-4222-8222-222222222222"
  rec <- function(role, content, uuid, parent) as.character(jsonlite::toJSON(list(
    type = role, uuid = uuid, parentUuid = parent, sessionId = id, cwd = normalizePath(project),
    timestamp = "2026-12-02T00:00:00Z", message = list(role = role, content = content)
  ), auto_unbox = TRUE, null = "null"))
  writeLines(c(rec("user", "SECOND_QUESTION", paste0(id, "-u"), NULL),
               rec("assistant", list(list(type = "text", text = "SECOND_REPLY")), paste0(id, "-a"), paste0(id, "-u"))),
             file.path(sessions_dir, paste0(id, ".jsonl")))
})

storage_of <- function(tag) file.path(work, paste0("storage-", tag))
log_of <- function(tag) file.path(work, paste0("job-", tag, ".log"))
# Resolve with the Job's HOME as well as its storage: when the storage sits under the
# gate's own HOME (AUI_GATE_TMP under ~), .aui_storage_ctx() keeps the legacy layout
# of that HOME (Plan 195) and this pointed at the real ~/.claude_addin/diagnostics,
# not the directory the Job writes to (state "none").
diag_dir_of <- function(tag) {
  old <- Sys.getenv(c("SHINYASSISTANTUI_HOME", "HOME"))
  Sys.setenv(SHINYASSISTANTUI_HOME = storage_of(tag), HOME = file.path(work, "home"))
  on.exit(do.call(Sys.setenv, as.list(old)))
  ns$.aui_storage_path("diagnostics")
}

start_app <- function(tag, port = httpuv::randomPort()) {
  spec <- file.path(work, paste0("spec-", tag, ".rds"))
  saveRDS(list(project = normalizePath(project), prewarm = FALSE, permission_mode = "default",
               .claude_bg_nonce = paste0("nonce-", tag), .claude_bg_mode = "chat"), spec)
  reopen_log <- file.path(work, paste0("reopen-", tag, ".log"))
  trigger <- file.path(work, paste0("stuck-", tag))
  proc <- callr::r_bg(function(spec, port, work, tag, heartbeat, reopen_log, trigger, stuck, log, storage) {
    Sys.setenv(SHINYASSISTANTUI_HOME = storage, HOME = file.path(work, "home"),
               SHINYASSISTANTUI_DIAGNOSTICS = "1")
    options(shinyAssistantUI.network_heartbeat_secs = heartbeat,
            shinyAssistantUI.diagnostics_ready_timeout = 30)
    cat("LIB", find.package("shinyAssistantUI"), as.character(packageVersion("shinyAssistantUI")), "\n")
    assignInNamespace(".viewer_restore_request", function(path, ...) {
      cat(format(as.numeric(Sys.time()), nsmall = 3), "\n", file = reopen_log, append = TRUE)
      invisible(TRUE)
    }, "shinyAssistantUI")
    shiny::addResourcePath("gate", file.path(work, "gate"))
    # Gate only: a long synchronous call on the Job's R loop when the trigger appears
    # (what a synchronous read of a very large transcript does).
    poll <- function() {
      if (file.exists(trigger)) { unlink(trigger); Sys.sleep(stuck) }
      later::later(poll, 1)
    }
    later::later(poll, 1)
    run <- getFromNamespace(".claude_run_in_job", "shinyAssistantUI")
    run(spec, port, log_path = log, nonce = paste0("nonce-", tag), mode = "chat")
  }, args = list(spec = spec, port = port, work = work, tag = tag, heartbeat = HEARTBEAT,
                 reopen_log = reopen_log, trigger = trigger, stuck = STUCK_SECS, log = log_of(tag),
                 storage = storage_of(tag)),
  supervise = TRUE, stdout = file.path(work, paste0("app-", tag, ".out")), stderr = file.path(work, paste0("app-", tag, ".err")))
  for (i in 1:600) {
    if (!proc$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE },
                                     error = function(e) FALSE)) break
    Sys.sleep(0.1)
  }
  list(proc = proc, port = port, reopen_log = reopen_log, trigger = trigger, tag = tag, log = log_of(tag),
       out = function() paste(c(readLines(file.path(work, paste0("app-", tag, ".out")), warn = FALSE),
                                readLines(file.path(work, paste0("app-", tag, ".err")), warn = FALSE)), collapse = "\n"))
}

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-74s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
events_of <- function(log) vapply(ns$.aui_lifecycle_rows(log), function(r) r$event %||% "", "")
rows_of <- function(log) ns$.aui_lifecycle_rows(log)
diag_rows <- function(tag) {
  files <- list.files(storage_of(tag), pattern = "^diag-.*\\.jsonl$", recursive = TRUE, full.names = TRUE, all.files = TRUE)
  rows <- unlist(lapply(files, readLines, warn = FALSE))
  Filter(Negate(is.null), lapply(rows, function(l) tryCatch(fromJSON(l, simplifyVector = FALSE), error = function(e) NULL)))
}

# 1. The gate holds the retention lock before the Job starts.
lock <- ns$.diagnostics_retention_lock_acquire(diag_dir_of("a"))
chk("the gate holds the diagnostics retention lock", is.list(lock))
app <- start_app("a")
apps <- list(app)
b <- NULL; b2 <- NULL
cleanup <- make_verification_cleanup(function() b, function() NULL)
on.exit({ try(b2$close(), silent = TRUE); cleanup(); for (a in apps) try(a$proc$kill(), silent = TRUE) }, add = TRUE)
lib_line <- grep("^LIB ", strsplit(app$out(), "\n")[[1]], value = TRUE)
cat(lib_line, "\n")
want_lib <- Sys.getenv("AUI_VERIFY_LIB", strsplit(Sys.getenv("R_LIBS"), ":")[[1]][1] %||% "")
chk("the app loads the build under test", nzchar(want_lib) && grepl(normalizePath(want_lib), lib_line, fixed = TRUE), lib_line)

b <- ChromoteSession$new(width = 1000, height = 720)
b$Runtime$enable()
ev <- function(js, s = b) tryCatch(s$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
# Waits pump the gate's later loop (the main-session watcher runs on it) and track
# the longest single pass, which must stay short: the watchdog never blocks.
max_pass <- 0
pump <- function(secs) {
  t <- Sys.time() + secs
  while (Sys.time() < t) {
    s <- Sys.time(); later::run_now(0.1)
    max_pass <<- max(max_pass, as.numeric(difftime(Sys.time(), s, units = "secs")) - 0.1)
  }
}
waitf <- function(js, secs = 15, s = b) {
  t <- Sys.time() + secs
  while (Sys.time() < t) { if (isTRUE(ev(js, s))) return(TRUE); pump(0.2) }
  FALSE
}
frame_mounted <- "(()=>{try{return !!document.getElementById('viewer').contentDocument.querySelector('.aui-lexical-input[contenteditable=true]')}catch(e){return false}})()"
frame_phase <- "(()=>{try{const e=document.getElementById('viewer').contentDocument.querySelector('[data-slot=aui_connection_lost]');return e?e.dataset.phase:'none'}catch(e){return 'error'}})()"
store <- function() {
  raw <- ev("(()=>{const k=Object.keys(localStorage).find(k=>k.startsWith('aui-net:v1:'));return k?localStorage.getItem(k):null})()")
  if (is.null(raw)) NULL else fromJSON(raw, simplifyVector = FALSE)
}
store_key <- function() ev("(()=>Object.keys(localStorage).filter(k=>k.startsWith('aui-net:v1:')).join(','))()")

invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d/gate/ide.html", app$port))); pump(1)
chk("addin page mounts inside the IDE's Viewer frame", waitf(frame_mounted, 60))
waitf("(()=>{const k=Object.keys(localStorage).find(k=>k.startsWith('aui-net:v1:'));if(!k)return false;const s=JSON.parse(localStorage.getItem(k));return Object.values(s.pages).some(p=>p.hb.pings>=1)})()", 20)
state_files <- list.files(diag_dir_of("a"), pattern = "^\\.writer-.*\\.state$", all.files = TRUE)
state_text <- if (length(state_files)) readLines(file.path(diag_dir_of("a"), state_files[[1]]), warn = FALSE)[1] else "none"
chk("while the lock is held the writer waits and says busy", identical(state_text, "busy"), state_text)
ns$.diagnostics_retention_lock_release(lock)
t <- Sys.time() + 30
while (Sys.time() < t && !length(diag_rows("a"))) pump(0.5)
rows <- diag_rows("a")
starts <- Filter(function(r) identical(r$event, "page_session") && identical(r$metrics$phase, "start"), rows)
chk("after the lock is released the queued rows are written", length(starts) >= 1, sprintf("%d rows", length(rows)))
lc <- rows_of(app$log)
diag_start <- Filter(function(r) identical(r$event, "diagnostics_start"), lc)
chk("lifecycle log: diagnostics_start category=ok, no diagnostics_disabled",
    length(diag_start) == 1 && identical(diag_start[[1]]$category, "ok") && !"diagnostics_disabled" %in% events_of(app$log),
    paste(events_of(app$log), collapse = ","))
chk("lifecycle log: page_start with the open count", any(vapply(lc, function(r) identical(r$event, "page_start") && identical(r$open_sessions, "1"), TRUE)))

# 2. The Job's R loop is stuck for 20 s. The main-session watcher with its watchdog
# runs in this process (as in the user's R session).
notes <- character()
dog <- ns$.new_job_watchdog(
  read_record = function() ns$.aui_instance_read_json(ns$.aui_instance_path(app$log)),
  log_event = function(event, ...) ns$.claude_bg_log_event(app$log, event, ...),
  notify = function(text) notes <<- c(notes, text)
)
request_path <- ns$.viewer_restore_request_path(app$log)
ns$.watch_viewer_restore(paste0(request_path, ".gate"), sprintf("http://127.0.0.1:%d/", app$port),
                         show = function(u) NULL, alive = function() TRUE, watchdog = dog)
pump(3)
chk("watchdog: a healthy Job gives no message", !length(notes))
max_pass <- 0
writeLines("go", app$trigger)
stuck_at <- Sys.time()
chk("page: 'not responding' while the Job is stuck",
    waitf(sprintf("%s==='not_responding'", frame_phase), STUCK_SECS - 2))
seen_after <- as.numeric(difftime(Sys.time(), stuck_at, units = "secs"))
chk("page: shown only after the 5 s pong timeout (not before)", seen_after >= 5, sprintf("%.1f s after the stall began", seen_after))
banner <- ev("(()=>{try{return document.getElementById('viewer').contentDocument.querySelector('[data-slot=aui_connection_lost]').textContent}catch(e){return ''}})()") %||% ""
chk("page: the banner says the addin did not answer (no cause) and offers Restart",
    grepl("The addin did not answer within 5 s.", banner, fixed = TRUE) && !grepl("long task", banner, fixed = TRUE) &&
      grepl("Restart", banner, fixed = TRUE), banner)
t <- stuck_at + STUCK_SECS
while (Sys.time() < t && !length(notes)) pump(0.5)
chk("watchdog: Console message while the Job is stuck", length(notes) == 1, if (length(notes)) substr(notes[[1]], 1, 120) else "none")
chk("watchdog: the message says how to restart", length(notes) && grepl("addin_status()", notes[[1]], fixed = TRUE) &&
      grepl("Background Jobs pane", notes[[1]], fixed = TRUE))
chk("page: recovers by itself when the Job answers again",
    waitf(sprintf("%s==='none'", frame_phase), STUCK_SECS + 20))
pump(20)
chk("watchdog: said once for this Job", length(notes) == 1, sprintf("%d messages", length(notes)))
chk("watchdog: never blocked the main session (longest pass < 0.5 s)", max_pass < 0.5, sprintf("%.3f s", max_pass))
evs <- events_of(app$log)
chk("lifecycle log: job_not_responding then job_responding",
    "job_not_responding" %in% evs && "job_responding" %in% evs &&
      max(which(evs == "job_not_responding")) < max(which(evs == "job_responding")),
    paste(evs[evs %in% c("job_not_responding", "job_responding")], collapse = ","))
chk("the Job kept running (not stopped by the watchdog)", app$proc$is_alive())
t <- Sys.time() + 15
net_kinds <- character()
while (Sys.time() < t) {
  net_kinds <- vapply(Filter(function(r) identical(r$event, "network_event"), diag_rows("a")), function(r) r$metrics$kind %||% "", "")
  if (all(c("not_responding", "responding") %in% net_kinds)) break
  pump(0.5)
}
chk("network-watch records not_responding and responding", all(c("not_responding", "responding") %in% net_kinds),
    paste(unique(net_kinds), collapse = ","))
rm(list = paste0(request_path, ".gate"), envir = ns$.viewer_restore_watchers)

in_frame <- function(js) ev(paste0("(()=>{try{const w=document.getElementById('viewer').contentWindow;const d=w.document;", js, "}catch(e){return null}})()"))
frame_text_has <- function(text) isTRUE(in_frame(sprintf("return d.body.textContent.includes(%s)", toJSON(text, auto_unbox = TRUE))))
open_thread <- function(title) isTRUE(in_frame(sprintf(
  "const e=[...d.querySelectorAll('[data-slot=aui_thread-list-item]')].find(e=>(e.querySelector('[data-slot=aui_thread-list-item-title]')?.textContent||'').includes(%s));if(!e)return false;(e.querySelector('[data-slot=aui_thread-list-item-trigger]')||e.querySelector('button')||e).click();return true",
  toJSON(title, auto_unbox = TRUE))))
reopens <- function() if (file.exists(app$reopen_log)) length(readLines(app$reopen_log)) else 0L
page_lefts <- function() sum(events_of(app$log) == "page_left")
not_resp_rows <- function() sum(vapply(Filter(function(r) identical(r$event, "network_event"), diag_rows("a")),
                                       function(r) identical(r$metrics$kind, "not_responding"), TRUE))

# 2b. A hidden page with a throttled heartbeat (one ping a minute, answered 6 s late).
reopens_before <- reopens(); lefts_before <- page_lefts(); nr_before <- not_resp_rows()
chk("hidden: the page is hidden and its heartbeat throttled", isTRUE(in_frame(paste0(
  "Object.defineProperty(d,'visibilityState',{value:'hidden',configurable:true});",
  "Object.defineProperty(d,'hidden',{value:true,configurable:true});",
  "d.dispatchEvent(new Event('visibilitychange'));",
  "const S=w.Shiny;const o=S.setInputValue.bind(S);w.__gateSet=S.setInputValue;let last=0;",
  "S.setInputValue=(n,v,p)=>{if(String(n).endsWith('_page_ping')){const t=Date.now();if(t-last<60000)return;last=t;",
  "w.setTimeout(()=>o(n,v,p),6000);return}return o(n,v,p)};return true"))))
phases <- character()
t <- Sys.time() + HIDDEN_SECS
while (Sys.time() < t) { phases <- c(phases, ev(frame_phase) %||% "error"); pump(1) }
chk(sprintf("hidden: no restore request in %d s", as.integer(HIDDEN_SECS)), reopens() == reopens_before && page_lefts() == lefts_before,
    sprintf("requests %d -> %d, page_left %d -> %d", reopens_before, reopens(), lefts_before, page_lefts()))
chk("hidden: the page never showed 'not responding'", !any(phases == "not_responding"),
    paste(names(table(phases)), table(phases), sep = "=", collapse = " "))
in_frame(paste0("w.Shiny.setInputValue=w.__gateSet;",
                "Object.defineProperty(d,'visibilityState',{value:'visible',configurable:true});",
                "Object.defineProperty(d,'hidden',{value:false,configurable:true});",
                "d.dispatchEvent(new Event('visibilitychange'));return true"))
phases <- character()
t <- Sys.time() + 2 * HEARTBEAT + 3
while (Sys.time() < t) { phases <- c(phases, ev(frame_phase) %||% "error"); pump(0.5) }
chk("visible again: connected, no 'not responding', no restore request",
    all(phases == "none") && reopens() == reopens_before && page_lefts() == lefts_before && not_resp_rows() == nr_before,
    paste(unique(phases), collapse = ","))

# 2c. Reconnect while the Job is stuck: the reloaded page reopens the conversation.
chk("the sidebar lists the saved conversation", waitf("(()=>{try{return document.getElementById('viewer').contentDocument.body.textContent.includes('SECOND_QUESTION')}catch(e){return false}})()", 30))
chk("open the saved conversation", open_thread("SECOND_QUESTION") &&
      waitf("(()=>{try{return document.getElementById('viewer').contentDocument.body.textContent.includes('SECOND_REPLY')}catch(e){return false}})()", 30))
in_frame("w.__gateMarker=1;return true")
writeLines("go", app$trigger)
stuck_at <- Sys.time()
chk("retry: the banner shows while the Job is stuck", waitf(sprintf("%s==='not_responding'", frame_phase), STUCK_SECS - 2))
# Click Reconnect so that its probe is still waiting when the Job answers again.
while (as.numeric(difftime(Sys.time(), stuck_at, units = "secs")) < STUCK_SECS - 3) pump(0.2)
clicked <- isTRUE(in_frame("const b=d.querySelector('[data-slot=aui_connection_reconnect]');if(!b||b.disabled)return false;b.click();return true"))
chk("retry: Reconnect clicked", clicked)
reloaded <- waitf("(()=>{try{const w=document.getElementById('viewer').contentWindow;return w.__gateMarker!==1&&!!w.document.querySelector('.aui-lexical-input[contenteditable=true]')}catch(e){return false}})()", 40)
chk("retry: the page reloaded after the Job answered", reloaded)
chk("retry: the reloaded page reopens the conversation it showed",
    waitf("(()=>{try{return document.getElementById('viewer').contentDocument.body.textContent.includes('SECOND_REPLY')}catch(e){return false}})()", 30))

# 2d. Viewer restore: the frame is cleared; the Job asks, the gate shows the page.
pump(2 * HEARTBEAT)
asked <- reopens()
invisible(ev("document.getElementById('viewer').src='about:blank';true"))
t <- Sys.time() + 20
while (Sys.time() < t && reopens() <= asked) pump(0.5)
chk("restore: the Job asks for its page again", reopens() > asked, sprintf("requests %d -> %d", asked, reopens()))
invisible(ev("document.getElementById('viewer').src='/';true"))
chk("restore: the page mounts again", waitf(frame_mounted, 60))
chk("restore: the page the Job brought back reopens the conversation",
    waitf("(()=>{try{return document.getElementById('viewer').contentDocument.body.textContent.includes('SECOND_REPLY')}catch(e){return false}})()", 30))
pump(3)

# 3. Ghost session: a second page with its heartbeat switched off.
b2 <- ChromoteSession$new(width = 900, height = 640)
b2$Runtime$enable()
invisible(b2$Page$navigate(sprintf("http://127.0.0.1:%d/", app$port)))
chk("a second page connects", waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 60, s = b2))
invisible(ev("(()=>{const o=Shiny.setInputValue.bind(Shiny);Shiny.setInputValue=(n,v,p)=>{if(String(n).endsWith('_page_ping'))return;return o(n,v,p)};return true})()", b2))
pump(2 * HEARTBEAT + 3)
before <- if (file.exists(app$reopen_log)) length(readLines(app$reopen_log)) else 0L
left_at <- Sys.time()
invisible(ev("document.getElementById('viewer').src='about:blank';true"))
t <- Sys.time() + 15
while (Sys.time() < t && (if (file.exists(app$reopen_log)) length(readLines(app$reopen_log)) else 0L) <= before) pump(0.5)
after <- if (file.exists(app$reopen_log)) length(readLines(app$reopen_log)) else 0L
chk("ghost: the last page with a heartbeat leaving still asks for the page again", after > before,
    sprintf("%.1f s after it left", as.numeric(difftime(Sys.time(), left_at, units = "secs"))))
pl <- Filter(function(r) identical(r$event, "page_left"), rows_of(app$log))
# 0.5.9.9010: a session silent for 2 heartbeats leaves the open count (page_end
# reason=silent), so the last page with a heartbeat leaves with open_sessions=0.
silent_end <- Filter(function(r) identical(r$event, "page_end") && identical(r$reason, "silent"), rows_of(app$log))
chk("ghost: the silent ghost left the open count (page_end reason=silent)", length(silent_end) > 0L)
chk("ghost: page_left reason=last_page with the ghost no longer counted",
    length(pl) && identical(pl[[length(pl)]]$reason, "last_page") && identical(pl[[length(pl)]]$open_sessions, "0"),
    if (length(pl)) paste0(pl[[length(pl)]]$reason, " open=", pl[[length(pl)]]$open_sessions) else "none")
try(b2$close(), silent = TRUE); b2 <- NULL

# 4. Stable key: Job b on the same address reports what Job a's page left.
key_a <- store_key()
port <- app$port
app$proc$kill(); pump(1)
app_b <- start_app("b", port = port); apps[[length(apps) + 1L]] <- app_b
invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d/gate/ide.html", port))); pump(1)
chk("Job b's page mounts on the same address", waitf(frame_mounted, 60))
chk("the storage key is the same for the new Job", identical(store_key(), key_a), key_a)
t <- Sys.time() + 30
prev <- list()
while (Sys.time() < t) {
  prev <- Filter(function(r) r$event %in% c("network_event", "heartbeat_summary") &&
                   identical(r$metrics$replay, "previous_page"), diag_rows("b"))
  if (length(prev) && any(vapply(prev, function(r) identical(r$metrics$kind, "page_left"), TRUE))) break
  pump(0.5)
}
chk("Job b reports Job a's page records (page_left, heartbeat_summary)",
    any(vapply(prev, function(r) identical(r$metrics$kind, "page_left"), TRUE)) &&
      any(vapply(prev, function(r) identical(r$event, "heartbeat_summary"), TRUE)),
    sprintf("%d previous_page rows", length(prev)))

real_after <- lapply(real_home_dirs, function(d) if (dir.exists(d)) sort(list.files(d, all.files = TRUE, no.. = TRUE)) else character())
new_real <- unlist(Map(setdiff, real_after, real_before))
chk("nothing new in the user's real ~/.shinyassistantui", !length(new_real), paste(new_real, collapse = ","))
if (length(fail)) { cat(app$out(), "\n"); stop("FAILED: ", paste(fail, collapse = ", ")) }
cat("WHITESCREEN_WATCH_DONE\n")

# Plan 214 gate (0.5.8.9056): desktop notifications.
# Real installed package + ClaudeAgentSDK + headless Chromium against a local fake
# Claude CLI (tests/verify/fixtures/claude_desktop_notify.py); temporary HOME, no
# provider, nothing executed, nothing opened in an IDE. The notification permission
# is granted with CDP Browser.grantPermissions; a spy around `Notification` (added
# to every frame before page scripts) records each construction in localStorage.
# "Away" is real: a second tab brought to the front hides the page.
#   AUI_SHOTS=~/pwb_runs/desktop-notify Rscript tests/verify/verify_desktop_notify.R
# Checks: on by default (0.5.8.9056: a granted permission notifies with no Settings
# action; a never-asked permission is requested exactly once, on the first Send;
# denied is never asked; an explicit Off in Settings is kept); visible page = no
# notification; hidden page: reply done (thread title, first line, per-thread tag),
# approval card, error; click switches the thread; a reply that ends while its page
# is gone notifies once on the next page (no duplicate on a further reload); a
# same-origin parent page with the addin in an iframe (as the RStudio Viewer).
# Focus elsewhere in the IDE (0.5.9.9019): iframe without focus while the top window has it = away.
# Notify mode (0.5.8.9056, "When to notify"): on a visible, focused page showing B,
# A's reply notifies in "other" (default) and "always", not in "away"; B's own reply
# notifies only in "always"; the Settings select stores the mode; two tabs of the
# same Job with "always" fire one notification for one reply (the tab that ran it).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
source("tests/verify/browser_nav.R")
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x) || !length(x) || is.na(x[1])) y else x
shots <- path.expand(Sys.getenv("AUI_SHOTS", ""))
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
project <- normalizePath(".")
root <- tempfile("desktop-notify-"); dir.create(root, mode = "0700")
root <- normalizePath(root)
sessions <- setNames(paste0(c("51111111", "52222222", "53333333", "54444444", "55555555"), "-1111-4111-8111-111111111111"),
                     c("Alpha", "Beta", "Gamma", "Delta", "Echo"))
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(project, root, port, sessions) {
  config <- file.path(root, "claude-config")
  Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config, AUI_KEEP_ROOT = root,
             AUI_KEEP_SECONDS = "4", CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
             SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  options(shinyAssistantUI.claude_idle_start_delay = 0)
  stopifnot(file.copy(file.path(project, "tests/verify/fixtures/claude_desktop_notify.py"), file.path(root, "claude")))
  Sys.chmod(file.path(root, "claude"), "0755")
  Sys.setenv(PATH = paste(root, Sys.getenv("PATH"), sep = .Platform$path.sep))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI); library(ClaudeAgentSDK) })
  message("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=", packageVersion("shinyAssistantUI"))
  dir <- file.path(config, "projects", gsub("[^a-zA-Z0-9]", "-", root))
  dir.create(dir, recursive = TRUE)
  for (title in names(sessions)) {
    sid <- sessions[[title]]
    rec <- function(role, content, id, parent) as.character(jsonlite::toJSON(list(
      type = role, uuid = id, parentUuid = parent, sessionId = sid, cwd = root,
      timestamp = "2026-12-16T00:00:00Z", message = list(role = role, content = content)
    ), auto_unbox = TRUE, null = "null"))
    writeLines(c(rec("user", paste0("HELLO_", title), paste0(title, "-u"), NULL),
                 rec("assistant", list(list(type = "text", text = paste0("HISTORY_READY_", title))),
                     paste0(title, "-a"), paste0(title, "-u"))),
               file.path(dir, paste0(sid, ".jsonl")))
  }
  # A same-origin parent page holding the app in an iframe (like the IDE + Viewer).
  www <- file.path(root, "parent"); dir.create(www)
  writeLines('<!doctype html><html><body style="margin:0"><iframe id="viewer" src="/" style="border:0;width:100%;height:98vh"></iframe></body></html>',
             file.path(www, "index.html"))
  shiny::addResourcePath("ide-parent", www)
  handler <- make_claude_handler(
    options = ClaudeAgentOptions(cwd = root, include_partial_messages = TRUE,
                                 permission_mode = "default", permission_prompt_tool_name = "stdio"),
    session_map_path = file.path(root, "session-map.rds"),
    cwd_provider = function(...) root
  )
  # The addin declares this addon for every backend (R/addin.R).
  attr(handler, "ui_addons") <- c(attr(handler, "ui_addons") %||% list(), list(desktopNotify = list(version = 1L)))
  onStop(attr(handler, "cleanup"))
  ui <- bslib::page_fluid(tags$head(tags$link(rel = "icon", href = "data:,")),
                          assistantUIOutput("chat", height = "94vh"))
  server <- function(input, output, session) {
    loader <- make_claude_session_loader(file.path(root, "session-map.rds"))
    api <- assistantUIServer(
      "chat", handler, persistence = "server", show_thread_list = TRUE, max_concurrent_runs = 3L,
      keep_runs_on_disconnect = TRUE,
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
other <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit({ try(other$close(), silent = TRUE); cleanup(); unlink(root, recursive = TRUE) }, add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok); cat(sprintf("[%s] %-70s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
for (i in 1:300) {
  if (!app$is_alive() || (file.exists(stderr) && any(grepl("Listening on", readLines(stderr, warn = FALSE), fixed = TRUE)))) break
  Sys.sleep(0.1)
}
cat(grep("INSTALL=", readLines(stderr, warn = FALSE), value = TRUE), sep = "\n")
# No back/forward cache: a page that leaves must really go (pagehide, socket closed).
chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox",
                                   "--disable-gpu", "--disable-back-forward-cache")))
b <- ChromoteSession$new(width = 1200, height = 900)
origin <- sprintf("http://127.0.0.1:%d", port)
b$Browser$grantPermissions(permissions = list("notifications"), origin = origin)
spy <- "(()=>{try{const Real=window.Notification;if(!Real||Real.__auiSpy)return;
  const Spy=function(title,opts){const rec={title,body:opts&&opts.body,tag:opts&&opts.tag,
    frame:window===window.top?'top':'frame',visibility:document.visibilityState,at:Date.now()};
    const list=JSON.parse(localStorage.getItem('__aui_test_notes')||'[]');list.push(rec);
    localStorage.setItem('__aui_test_notes',JSON.stringify(list));
    let n;try{n=new Real(title,opts)}catch(e){n={close(){},onclick:null}}
    (window.__auiNoteObjs=window.__auiNoteObjs||[]).push(n);return n};
  Spy.__auiSpy=true;Spy.requestPermission=(...a)=>{const k='__aui_test_asks';
    localStorage.setItem(k,String(1+Number(localStorage.getItem(k)||0)));return Real.requestPermission(...a)};
  Object.defineProperty(Spy,'permission',{get:()=>Real.permission});window.Notification=Spy}catch(e){}})()"
b$Page$enable()  # without it the script below never runs in the top-level page
b$Page$addScriptToEvaluateOnNewDocument(source = spy)
errs <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, m$exceptionDetails$text %||% "exception"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
q <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
shot <- function(name) if (nzchar(shots)) writeBin(base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
# `D` is the app document: the page itself, or the iframe's document in the parent page.
D <- "document"
has <- function(text) sprintf("(%s.body?.innerText??'').includes(%s)", D, q(text))
notes <- function() fromJSON(ev("localStorage.getItem('__aui_test_notes')||'[]'"), simplifyVector = FALSE)
reset_notes <- function() ev("localStorage.removeItem('__aui_test_notes'); true")
# The new-document script is not applied again after a process swap (e.g. coming
# back from about:blank); install the spy again after each load (it is idempotent,
# and the notifier looks `Notification` up at each call).
respy <- function() ev(sprintf("(%s, true)", spy))
open_page <- function(path = "/") {
  aui_navigate(b, paste0(origin, path))
  ok <- waitf(sprintf("!!%s?.querySelector('[contenteditable=true]')", D), 40)
  respy()
  ok
}
select <- function(title) {
  waitf(sprintf("(()=>{const row=[...%s.querySelectorAll('[data-slot=aui_thread-list-item]')].find(x=>x.innerText.includes(%s));const btn=row?.querySelector('[data-slot=aui_thread-list-item-trigger]');if(!btn)return false;btn.click();return true})()",
                D, q(title)), 20) && waitf(has(paste0("HISTORY_READY_", title)), 20)
}
send <- function(text) aui_send(b, text, composer = "[contenteditable=true]", doc = D)
# Away = another tab in front (real `visibilityState === "hidden"`, no focus).
go_away <- function() {
  b$Emulation$setFocusEmulationEnabled(enabled = FALSE)
  if (is.null(other)) { other <<- b$new_session(); other$Page$navigate("about:blank"); Sys.sleep(0.5) }
  other$Page$bringToFront(); Sys.sleep(0.5)
  identical(ev("document.visibilityState"), "hidden")
}
come_back <- function() {
  b$Page$bringToFront(); b$Emulation$setFocusEmulationEnabled(enabled = TRUE); Sys.sleep(0.5)
  identical(ev("document.visibilityState"), "visible") && isTRUE(ev("document.hasFocus()"))
}
wait_notes <- function(n, secs = 30) { t <- Sys.time() + secs; while (Sys.time() < t) { if (length(notes()) >= n) return(TRUE); Sys.sleep(0.3) }; FALSE }
# Hold the end of the next SLOW_STREAM reply until release_stream() (see the fixture),
# so "the reply ends while the page is hidden" does not depend on timing.
hold_file <- file.path(root, "hold_stream")
hold_stream <- function() writeLines("hold", hold_file)
release_stream <- function() unlink(hold_file)
tag_of <- function(title, kind) sprintf("aui:%s:%s", sessions[[title]], kind)

asks <- function() as.integer(ev("Number(localStorage.getItem('__aui_test_asks')||0)") %||% -1L)
open_settings <- function() ev("document.querySelector('button[aria-label=Settings]').click(); true")
close_settings <- function() ev("document.querySelector('[aria-label=\"Close settings\"]')?.click(); true")
notify_state <- function() ev("document.querySelector('[data-slot=aui_desktop_notify_state]')?.dataset.state??null")
# A hidden page whose SLOW_STREAM reply ends; returns TRUE when the reply finished.
hidden_reply <- function(title) {
  ok <- select(title)
  send("SLOW_STREAM")
  ok <- ok && waitf(has("PART_01"), 30) && go_away()
  Sys.sleep(7)
  come_back()
  ok && waitf(has("SLOW_STREAM_DONE"), 20)
}

# 1) On by default: with the permission granted (CDP) it is on with no Settings action.
chk("page opens", open_page())
come_back()
chk("no stored preference", is.null(ev("localStorage.getItem('aui-desktop-notify:v1')")))
open_settings()
chk("Settings shows Desktop notifications checked by default",
    waitf("(()=>{const i=document.querySelector('[data-slot=aui_desktop_notify] input');return !!i&&i.checked})()", 10))
chk("state 'on' with no action (permission granted by CDP)", identical(notify_state(), "on"), notify_state() %||% "-")
shot("01-settings-on")
close_settings()
permission <- ev("JSON.stringify({page:Notification.permission})")

# 2) Visible and focused page: no notification.
reset_notes()
chk("Alpha opens", select("Alpha"))
send("QUICK_REPLY")
chk("visible: reply finishes", waitf(has("QUICK_DONE"), 30))
Sys.sleep(1.5)
chk("visible page: no notification", length(notes()) == 0L, sprintf("(%d)", length(notes())))

# 3) Hidden page: the reply ends -> one notification (title, first line, tag).
chk("Beta opens", select("Beta"))
hold_stream()
send("SLOW_STREAM")
chk("Beta streaming", waitf(has("PART_01"), 30))
chk("page hidden (other tab in front)", go_away())
chk("reply still running when the page is hidden", !isTRUE(ev(has("SLOW_STREAM_DONE"))))
release_stream()
chk("hidden: one notification when the reply ends", wait_notes(1, 30))
n <- notes()
first <- if (length(n)) n[[1L]] else list()
chk("done: title is the thread title", identical(first$title, "Beta"), first$title %||% "-")
chk("done: body is the reply's first line (<= 120 chars)",
    startsWith(first$body %||% "", "PART_00") && nchar(first$body %||% "") <= 120L, first$body %||% "-")
chk("done: tag per thread and kind", identical(first$tag, tag_of("Beta", "done")), first$tag %||% "-")
Sys.sleep(1.5)
chk("done: fired once", length(notes()) == 1L, sprintf("(%d)", length(notes())))

# 4) Click: focus + switch to that thread + close.
come_back()
chk("Alpha reopens (switch away from Beta)", select("Alpha"))
ev("window.__auiNoteObjs[window.__auiNoteObjs.length-1].onclick(); true")
chk("click switches to the notified thread", waitf(has("HISTORY_READY_Beta"), 15) && waitf(sprintf("!%s", has("HISTORY_READY_Alpha")), 5))
shot("02-after-click")

# 5) Hidden page: approval card and error.
reset_notes()
chk("Gamma opens", select("Gamma"))
send("SLOW_APPROVAL")
chk("approval card shown", waitf(has("Kept approval"), 30))
Sys.sleep(1)
chk("approval while visible: no notification", length(notes()) == 0L)
chk("Delta opens", select("Delta"))
send("FAIL_REPLY")
Sys.sleep(0.3)
go_away()
chk("hidden: error notification", wait_notes(1, 20))
n <- notes()
err <- Filter(function(x) identical(x$tag, tag_of("Delta", "error")), n)
chk("error: body starts with 'Error:'", length(err) == 1L && startsWith(err[[1L]]$body %||% "", "Error:"),
    if (length(err)) err[[1L]]$body else "-")
come_back()
chk("Echo opens", select("Echo"))
send("LATE_APPROVAL")
Sys.sleep(0.2)
go_away()
chk("hidden: approval notification", wait_notes(2, 30))
appr <- Filter(function(x) identical(x$tag, tag_of("Echo", "approval")), notes())
chk("approval: body names the tool", length(appr) == 1L && identical(appr[[1L]]$body, "Waiting for your approval: Bash"),
    if (length(appr)) appr[[1L]]$body else "-")
come_back()
shot("03-approval-error")

# 6) A reply that ends while its page is gone notifies once on the next page.
reset_notes()
chk("Alpha opens for catch-up", select("Alpha"))
send("SLOW_STREAM")
chk("Alpha streaming", waitf(has("PART_01"), 30))
b$Page$navigate("about:blank"); Sys.sleep(1)
t <- Sys.time() + 30
while (Sys.time() < t && !any(grepl("SLOW_STREAM_DONE", readLines(Sys.glob(file.path(root, "claude-config", "projects", "*",
  paste0(sessions[["Alpha"]], ".jsonl")))[1L], warn = FALSE), fixed = TRUE))) Sys.sleep(0.5)
go_away()
chk("next page opens while hidden", open_page())
chk("Alpha reopens with the finished reply", select("Alpha") && waitf(has("SLOW_STREAM_DONE"), 20))
chk("catch-up: one notification", wait_notes(1, 15))
cu <- Filter(function(x) identical(x$tag, tag_of("Alpha", "done")), notes())
chk("catch-up: thread title and the reply's first line",
    length(cu) == 1L && identical(cu[[1L]]$title, "Alpha") && startsWith(cu[[1L]]$body %||% "", "PART_00"),
    if (length(cu)) paste(cu[[1L]]$title, cu[[1L]]$body) else "-")
chk("catch-up page was hidden", length(cu) == 1L && identical(cu[[1L]]$visibility, "hidden"))
aui_reload(b)
chk("page reloads", waitf("!!document.querySelector('[contenteditable=true]')", 40))
respy()
chk("Alpha reopens again", select("Alpha"))
Sys.sleep(2)
chk("catch-up: no duplicate after another reload", length(notes()) == 1L, sprintf("(%d)", length(notes())))
come_back()

# 7) Same-origin parent page with the addin in an iframe (RStudio Viewer shape).
reset_notes()
D <- "document.getElementById('viewer')?.contentDocument"
chk("parent page with the app in an iframe opens", open_page("/ide-parent/index.html"))
come_back()
frame_info <- ev("(()=>{const w=document.getElementById('viewer').contentWindow;return JSON.stringify({frame:w.Notification.permission,top:Notification.permission,
  sameOrigin:(()=>{try{return w.top.document===document}catch(e){return false}})(),frameFocus:w.document.hasFocus(),topFocus:document.hasFocus()})})()")
cat("iframe permission:", frame_info, "\n")
chk("iframe sees the granted permission", isTRUE(fromJSON(frame_info)$frame == "granted"))
chk("Beta opens in the iframe", select("Beta"))
send("QUICK_REPLY")
chk("iframe visible: reply finishes", waitf(has("QUICK_DONE"), 30))
Sys.sleep(1.5)
chk("iframe, focus inside the addin: no notification", length(notes()) == 0L)
# 0.5.9.9019: focus in another IDE pane (top window focused, the addin frame not) = away.
hold_stream()
send("SLOW_STREAM")
chk("iframe streaming (focus elsewhere case)", waitf(has("PART_01"), 30))
# Wait for the run state first: the composer takes focus on run start (react-lexical FocusPlugin).
chk("iframe run shows Stop", waitf(sprintf("!!%s?.querySelector('[aria-label*=Stop i]')", D), 30))
Sys.sleep(0.5)
ev("document.activeElement?.blur(); window.focus(); true")
Sys.sleep(1)
focus_info <- fromJSON(ev("JSON.stringify({top:document.hasFocus(),frame:document.getElementById('viewer').contentWindow.document.hasFocus()})"))
chk("focus moved to the IDE page, not the addin frame", isTRUE(focus_info$top) && isFALSE(focus_info$frame),
    paste(unlist(focus_info), collapse = "/"))
release_stream()
chk("focus in another IDE pane: notification for the shown conversation", wait_notes(1, 30))
fo <- notes()
chk("focus elsewhere: right tag", length(fo) == 1L && identical(fo[[1L]]$tag, tag_of("Beta", "done")),
    if (length(fo)) fo[[1L]]$tag else "-")
reset_notes()
chk("Delta opens in the iframe", select("Delta"))
hold_stream()
send("SLOW_STREAM")
chk("iframe streaming", waitf(has("PART_01"), 30))
chk("iframe page hidden", go_away())
release_stream()
chk("iframe hidden: notification", wait_notes(1, 30))
fr <- notes()
chk("iframe: created in the frame, right tag",
    length(fr) == 1L && identical(fr[[1L]]$frame, "frame") && identical(fr[[1L]]$tag, tag_of("Delta", "done")),
    if (length(fr)) paste(fr[[1L]]$frame, fr[[1L]]$tag) else "-")
come_back()
shot("04-iframe")

# 8a) Notify mode on a visible, focused page.
D <- "document"
mode_key <- "aui-desktop-notify:v1:mode"
jsonl_of <- function(title) Sys.glob(file.path(root, "claude-config", "projects", "*", paste0(sessions[[title]], ".jsonl")))[1L]
done_count <- function(title) sum(grepl("SLOW_STREAM_DONE", readLines(jsonl_of(title), warn = FALSE), fixed = TRUE))
wait_done <- function(title, before, secs = 30) {
  t <- Sys.time() + secs
  while (Sys.time() < t) { if (done_count(title) > before) return(TRUE); Sys.sleep(0.3) }
  FALSE
}
tags <- function() vapply(notes(), function(x) x$tag %||% "", "")
for (mode in c("other", "always", "away")) {
  ev(sprintf("localStorage.setItem(%s, %s); true", q(mode_key), q(mode)))
  chk(sprintf("[%s] page opens", mode), open_page())
  chk(sprintf("[%s] page visible and focused", mode), come_back())
  if (identical(mode, "always")) {
    open_settings()
    chk("Settings shows When to notify = always",
        waitf("document.querySelector('[data-slot=aui_desktop_notify_mode] select')?.value==='always'", 10))
    shot("06-settings-mode")
    close_settings()
  }
  reset_notes()
  chk(sprintf("[%s] Alpha opens", mode), select("Alpha"))
  before <- done_count("Alpha")
  send("SLOW_STREAM")
  chk(sprintf("[%s] Alpha streaming", mode), waitf(has("PART_01"), 30))
  chk(sprintf("[%s] page now shows Beta", mode), select("Beta"))
  chk(sprintf("[%s] Alpha's reply ends in the background", mode), wait_done("Alpha", before))
  Sys.sleep(2)
  want <- !identical(mode, "away")
  got <- sum(tags() == tag_of("Alpha", "done"))
  chk(sprintf("[%s] other conversation's reply, visible page: %s", mode, if (want) "one notification" else "none"),
      got == as.integer(want), sprintf("(%d)", got))
  if (identical(mode, "other")) shot("07-mode-other-background-reply")
  reset_notes()
  b4 <- as.integer(ev(sprintf("(%s.body?.innerText??'').split(%s).length-1", D, q("QUICK_DONE"))) %||% 0L)
  send("QUICK_REPLY")
  chk(sprintf("[%s] Beta's own reply finishes", mode),
      waitf(sprintf("(%s.body?.innerText??'').split(%s).length-1>%d", D, q("QUICK_DONE"), b4), 30))
  Sys.sleep(2)
  want <- identical(mode, "always")
  got <- sum(tags() == tag_of("Beta", "done"))
  chk(sprintf("[%s] shown conversation's reply, visible page: %s", mode, if (want) "one notification" else "none"),
      got == as.integer(want), sprintf("(%d)", got))
}
# The Settings select writes the mode.
chk("page opens for the mode select", open_page())
come_back()
open_settings()
ev("(()=>{const s=document.querySelector('[data-slot=aui_desktop_notify_mode] select');
  Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype,'value').set.call(s,'always');
  s.dispatchEvent(new Event('change',{bubbles:true}));return true})()")
chk("Settings select stores 'always'", waitf(sprintf("localStorage.getItem(%s)==='always'", q(mode_key)), 10))
close_settings()

# 8b) Two tabs of the same Job, mode "always": one reply, one notification.
reset_notes()
tab2 <- b$new_session()
tab2$Page$enable()
tab2$Page$addScriptToEvaluateOnNewDocument(source = spy)
ev2 <- function(js) tryCatch(tab2$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
aui_navigate(tab2, origin)
t <- Sys.time() + 40
while (Sys.time() < t && !isTRUE(ev2("!!document.querySelector('[contenteditable=true]')"))) Sys.sleep(0.2)
ev2(sprintf("(%s, true)", spy))
t <- Sys.time() + 20
while (Sys.time() < t && !isTRUE(ev2(sprintf("(()=>{const row=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].find(x=>x.innerText.includes(%s));const btn=row?.querySelector('[data-slot=aui_thread-list-item-trigger]');if(!btn)return false;btn.click();return true})()", q("Alpha"))))) Sys.sleep(0.2)
chk("second tab shows Alpha", isTRUE({ t <- Sys.time() + 20; ok <- FALSE
  while (Sys.time() < t && !(ok <- isTRUE(ev2(sprintf("(document.body?.innerText??'').includes(%s)", q("HISTORY_READY_Alpha")))))) Sys.sleep(0.2); ok }))
b$Page$bringToFront(); Sys.sleep(0.5)
chk("first tab shows Alpha", select("Alpha"))
before <- done_count("Alpha")
send("SLOW_STREAM")
chk("two tabs: Alpha's reply ends", wait_done("Alpha", before))
Sys.sleep(3)
got <- sum(tags() == tag_of("Alpha", "done"))
chk("two tabs: exactly one notification for the reply", got == 1L,
    sprintf("(%d; frames %s)", got, paste(vapply(notes(), function(x) x$visibility %||% "-", ""), collapse = ",")))
try(tab2$close(), silent = TRUE)
ev(sprintf("localStorage.removeItem(%s); true", q(mode_key)))

# 8) Explicit Off in Settings is stored and respected.
reset_notes()
chk("page opens for Off", open_page())
come_back()
open_settings()
ev("document.querySelector('[data-slot=aui_desktop_notify] input').click(); true")
chk("turning it off shows 'off'", waitf("document.querySelector('[data-slot=aui_desktop_notify_state]')?.dataset.state==='off'", 10))
chk("Off is stored in this browser", identical(ev("localStorage.getItem('aui-desktop-notify:v1')"), "0"))
close_settings()
chk("Off kept after a reload", open_page() && { come_back(); open_settings();
  waitf("(()=>{const i=document.querySelector('[data-slot=aui_desktop_notify] input');return !!i&&!i.checked})()", 10) })
close_settings()
chk("Off: hidden reply finishes", hidden_reply("Beta"))
chk("Off: no notification", length(notes()) == 0L, sprintf("(%d)", length(notes())))
shot("05-off")

# 9) Denied: never asked, no notification, Settings explains the block.
ev("localStorage.removeItem('aui-desktop-notify:v1'); localStorage.removeItem('aui-desktop-notify:v1:asked'); localStorage.removeItem('__aui_test_asks'); true")
b$Browser$setPermission(permission = list(name = "notifications"), setting = "denied", origin = origin)
reset_notes()
chk("page opens with the permission denied", open_page())
come_back()
chk("denied: page sees denied", identical(ev("Notification.permission"), "denied"), ev("Notification.permission") %||% "-")
chk("denied: hidden reply finishes", hidden_reply("Delta"))
chk("denied: Send never asks", asks() == 0L, sprintf("(%d)", asks()))
chk("denied: no notification", length(notes()) == 0L, sprintf("(%d)", length(notes())))
open_settings()
chk("denied: Settings shows 'blocked'", waitf("document.querySelector('[data-slot=aui_desktop_notify_state]')?.dataset.state==='blocked'", 10))
close_settings()

# 10) Never asked: the first Send asks exactly once (a second Send and a reload do not).
b$Browser$setPermission(permission = list(name = "notifications"), setting = "prompt", origin = origin)
ev("localStorage.removeItem('aui-desktop-notify:v1'); localStorage.removeItem('aui-desktop-notify:v1:asked'); localStorage.removeItem('__aui_test_asks'); true")
chk("page opens with the permission never asked", open_page())
come_back()
first_permission <- ev("Notification.permission")
chk("never asked: page sees 'default'", identical(first_permission, "default"), first_permission %||% "-")
chk("never asked: nothing asked before Send", asks() == 0L, sprintf("(%d)", asks()))
count_of <- function(text) as.integer(ev(sprintf("(%s.body?.innerText??'').split(%s).length-1", D, q(text))) %||% -1L)
chk("Alpha opens to send", select("Alpha"))
before <- count_of("QUICK_DONE first line")
send("QUICK_REPLY")
chk("first Send: the reply is not held up", waitf(sprintf("(%s.body?.innerText??'').split(%s).length-1>%d", D, q("QUICK_DONE first line"), before), 30))
chk("first Send asks once", asks() == 1L, sprintf("(%d)", asks()))
chk("the ask is remembered", identical(ev("localStorage.getItem('aui-desktop-notify:v1:asked')"), "1"))
send("QUICK_REPLY"); Sys.sleep(2)
chk("second Send does not ask again", asks() == 1L, sprintf("(%d)", asks()))
chk("page reloads after the ask", open_page())
come_back()
chk("Beta opens to send", select("Beta"))
send("QUICK_REPLY"); Sys.sleep(2)
chk("after a reload Send does not ask again", asks() == 1L, sprintf("(%d)", asks()))
cat("never-asked permission after the headless prompt:", ev("Notification.permission") %||% "-", "\n")

chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
cat("FINDING permission:", permission %||% "-", "| iframe:", frame_info %||% "-", "\n")
if (length(fail)) {
  cat("notes:", toJSON(notes(), auto_unbox = TRUE), "\n")
  cat(tail(readLines(stderr, warn = FALSE), 40), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("DESKTOP_NOTIFY_DONE\n")

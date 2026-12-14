#!/usr/bin/env Rscript
# Plan 196 — right-hand inspector drawer: wide widgets push the chat aside (the
# composer stays usable, the reader's row does not move), narrow ones overlay or
# cover; Escape / × close it. Activity comes from the composer activity popover;
# Performance from the Orb (Background Job app, temporary HOME).
#   Rscript tests/verify/verify_inspector_drawer.R
#   AUI_SHOTS=/tmp/plan196-shots Rscript tests/verify/verify_inspector_drawer.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
root <- normalizePath(".")
work <- tempfile("inspector-"); dir.create(file.path(work, "home"), recursive = TRUE); dir.create(file.path(work, "proj"))
wait_http <- function(port, proc) for (i in 1:300) { if (!proc$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }
port1 <- httpuv::randomPort()
app1 <- callr::r_bg(function(root, port) { setwd(root); suppressMessages(library(shiny))
  shiny::runApp("tests/verify/background_activity_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, port = port1), supervise = TRUE)
wait_http(port1, app1)
spec <- file.path(work, "spec.rds")
saveRDS(list(project = normalizePath(file.path(work, "proj")), prewarm = FALSE, permission_mode = "default",
             .claude_bg_nonce = "inspector", .claude_bg_mode = "chat"), spec)
port2 <- httpuv::randomPort()
app2 <- callr::r_bg(function(spec, port, work) {
  Sys.setenv(HOME = file.path(work, "home"), SHINYASSISTANTUI_HOME = file.path(work, "home", ".shinyassistantui"))
  getFromNamespace(".claude_run_in_job", "shinyAssistantUI")(spec, port, nonce = "inspector", mode = "chat")
}, args = list(spec = spec, port = port2, work = work), supervise = TRUE)
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app1)
on.exit(cleanup(), add = TRUE)
on.exit(try(app2$kill_tree(), silent = TRUE), add = TRUE)
wait_http(port2, app2)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-64s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
b <- ChromoteSession$new(width = 1300, height = 820)
errs <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, "exception"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 10) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.15) }; FALSE }
shot <- function(name) if (nzchar(shots)) writeBin(
  jsonlite::base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
size <- function(w, h) { b$Emulation$setDeviceMetricsOverride(width = w, height = h, deviceScaleFactor = 1, mobile = FALSE); Sys.sleep(0.6) }
send <- function(text, done) {
  ev("(()=>{const e=document.querySelector('.aui-lexical-input[contenteditable=true]');e.focus();return 1})()"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  waitf(sprintf("document.body.innerText.includes(%s)", jsonlite::toJSON(done, auto_unbox = TRUE)), 15)
}
drawer <- "document.querySelector('[data-slot=aui_inspector]')"
reading_row <- paste0("(()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');const h=document.querySelector('[data-slot=aui_current_question]');",
  "const top=Math.max(v.getBoundingClientRect().top,h?h.getBoundingClientRect().bottom:0);",
  "const r=[...v.querySelectorAll('[data-slot=aui_message-slot]')].find(e=>e.getBoundingClientRect().bottom>top+4);",
  "return r?{id:r.getAttribute('data-message-id'),top:Math.round(r.getBoundingClientRect().top)}:null})()")
row_top <- function(id) ev(sprintf("(()=>{const r=[...document.querySelectorAll('[data-message-id]')].find(e=>e.getAttribute('data-message-id')===%s);return r?Math.round(r.getBoundingClientRect().top):null})()", jsonlite::toJSON(id, auto_unbox = TRUE)))
open_activity_panel <- function() {
  ev("(()=>{const b=document.querySelector('[data-slot=aui_background_activity]');if(b&&b.getAttribute('aria-expanded')==='false')b.click();return 1})()")
  waitf("!!document.querySelector('[data-slot=aui_background_open_panel]')", 3)
  ev("document.querySelector('[data-slot=aui_background_open_panel]').click()")
  waitf(paste0("!!", drawer), 3)
}

# ── Activity, wide: the drawer pushes the chat aside ────────────────────────────
b$Page$navigate(sprintf("http://127.0.0.1:%d/", port1)); b$Page$loadEventFired()
waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30)
chk("long reply rendered", send("long", "Paragraph 40"))
chk("background tasks launched", send("launch", "Launched two prototypes"))
# The reader scrolls up into the long reply.
p <- ev("(()=>{const r=document.querySelector('[data-slot=aui_thread-viewport]').getBoundingClientRect();return {x:r.left+r.width/2,y:r.top+r.height/2}})()")
for (k in 1:6) { b$Input$dispatchMouseEvent(type = "mouseWheel", x = p$x, y = p$y, deltaX = 0, deltaY = -250); Sys.sleep(0.1) }
Sys.sleep(0.6)
before <- ev(reading_row)
chk("Open in panel opens the Activity tab", open_activity_panel() &&
      isTRUE(ev(paste0(drawer, ".getAttribute('data-tab')==='activity'"))))
Sys.sleep(0.8)
chk("wide widget: the drawer is pushed next to the chat", isTRUE(ev(paste0(drawer, ".getAttribute('data-mode')==='push'"))))
chk("the composer stays visible beside the drawer", isTRUE(ev(paste0(
  "(()=>{const c=document.querySelector('.aui-lexical-input').getBoundingClientRect();const d=", drawer,
  ".getBoundingClientRect();return c.right<=d.left+1&&c.width>300})()"))))
after_open <- if (is.list(before)) row_top(before$id) else NULL
chk("the reader's row does not move when the drawer opens",
    is.list(before) && is.numeric(after_open) && abs(after_open - before$top) <= 6,
    sprintf("(%s -> %s)", before$top %||% "NA", after_open %||% "NA"))
chk("the drawer lists the agents and their shells", isTRUE(ev(paste0(
  "(()=>{const ids=[...", drawer, ".querySelectorAll('[data-slot=aui_task_card]')].map(e=>e.getAttribute('data-task-id'));",
  "return ['agent-a','agent-b','sh-b1','sh-b2','sh-main'].every(id=>ids.includes(id))})()"))))
shot("70-drawer-push-activity")
ev("document.querySelector('[data-slot=aui_inspector_close]').click()")
chk("× closes the drawer", waitf(paste0("!", drawer), 3))
Sys.sleep(0.8)
after_close <- if (is.list(before)) row_top(before$id) else NULL
chk("the reader's row does not move when the drawer closes",
    is.list(before) && is.numeric(after_close) && abs(after_close - before$top) <= 6,
    sprintf("(%s -> %s)", before$top %||% "NA", after_close %||% "NA"))

# ── Narrow: overlay, then full width; Escape closes ────────────────────────────
size(720, 760)
open_activity_panel()
chk("narrow widget: the drawer overlays the chat", isTRUE(ev(paste0(drawer, "?.getAttribute('data-mode')==='overlay'"))))
shot("71-drawer-overlay")
b$Input$dispatchKeyEvent(type = "keyDown", key = "Escape", code = "Escape", windowsVirtualKeyCode = 27L)
b$Input$dispatchKeyEvent(type = "keyUp", key = "Escape", code = "Escape", windowsVirtualKeyCode = 27L)
chk("Escape closes the drawer", waitf(paste0("!", drawer), 3))
size(460, 760)
open_activity_panel()
tiny_state <- ev(paste0("(()=>{const d=", drawer, ";const root=document.querySelector('.aui-root').getBoundingClientRect();return d?JSON.stringify({mode:d.getAttribute('data-mode'),w:Math.round(d.getBoundingClientRect().width),root:Math.round(root.width)}):'no drawer; bar='+!!document.querySelector('[data-slot=aui_background_activity]')})()"))
chk("tiny widget: the drawer covers the whole widget", isTRUE(ev(paste0(
  "(()=>{const d=", drawer, ";if(!d)return false;const r=d.getBoundingClientRect();const root=document.querySelector('.aui-root').getBoundingClientRect();return d.getAttribute('data-mode')==='full'&&Math.abs(r.width-root.width)<=1})()"))), tiny_state %||% "")
shot("72-drawer-full")
ev("document.querySelector('[data-slot=aui_inspector_close]').click()")

# ── Performance, from the Orb (Background Job app) ─────────────────────────────
size(1300, 820)
b$Page$navigate(sprintf("http://127.0.0.1:%d/", port2)); b$Page$loadEventFired()
waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 40)
chk("the Orb is offered", waitf("!!document.querySelector('[aria-label=\"Performance diagnostics\"]')", 15))
ev("document.querySelector('[aria-label=\"Performance diagnostics\"]').click()")
chk("the Orb popover offers Open in panel", waitf("!!document.querySelector('[data-slot=aui_performance_open_panel]')", 5))
ev("document.querySelector('[data-slot=aui_performance_open_panel]').click()")
chk("Performance opens in the drawer", waitf(paste0(drawer, "?.getAttribute('data-tab')==='performance'&&!!", drawer,
  ".querySelector('[data-slot=aui_backend_memory]')"), 5))
chk("the Orb popover is not shown twice", isTRUE(ev("!document.querySelector('[data-slot=aui_performance_orb] [data-slot=aui_backend_memory]')")))
# Plans 197/199: the Claude addin also offers Context and MCP; 0.5.8.9011: and Project.
drawer_tabs <- unlist(ev(paste0("[...", drawer, ".querySelectorAll('[data-slot=aui_inspector_tab]')].map(t=>t.getAttribute('data-tab'))")))
chk("the Claude addin offers its tabs", identical(drawer_tabs, c("activity", "context", "mcp", "performance", "project")),
    paste(drawer_tabs, collapse = ","))
shot("73-drawer-performance")
ev("document.querySelector('[data-slot=aui_inspector_close]').click()")
chk("closing the drawer leaves the Orb closed", waitf(paste0("!", drawer, "&&!document.querySelector('[data-slot=aui_backend_memory]')"), 3))
# The full addin layout (Background Job app) offers the toggle; the last tab was Performance.
# ── Plan 202: toggle at the top right reopens the last tab ─────────────────────
toggle <- "document.querySelector('[data-slot=aui_inspector_toggle]')"
chk("toggle is offered at the top right while the drawer is closed", isTRUE(ev(paste0(
  "(()=>{const t=", toggle, ";if(!t)return false;const r=t.getBoundingClientRect();const p=t.closest('.aui-root').getBoundingClientRect();",
  "return r.top-p.top<24&&p.right-r.right<24})()"))))
ev(paste0(toggle, ".click()"))
chk("toggle opens the drawer on the last tab", waitf(paste0(drawer, "?.getAttribute('data-tab')==='performance'"), 3))
chk("toggle hides while the drawer is open", isTRUE(ev(paste0("!", toggle))))
chk("the drawer's × stays at the right end of its header", isTRUE(ev(paste0(
  "(()=>{const b=[...", drawer, ".querySelector('[role=tablist]').querySelectorAll('button')];return b[b.length-1].getAttribute('data-slot')==='aui_inspector_close'})()"))))
shot("74-toggle-open")
ev("document.querySelector('[data-slot=aui_inspector_close]').click()")
chk("closing brings the toggle back", waitf(paste0("!!", toggle), 3))

chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("INSPECTOR_DRAWER_DONE\n")

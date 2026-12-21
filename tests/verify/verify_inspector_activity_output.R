#!/usr/bin/env Rscript
# Plan 198 — live sub-agent output in the inspector's Activity tab: forwarded
# text reaches the task its Agent call started, shows as a last-line preview,
# expands to the full text, never enters the chat, and is not in the popover.
#   Rscript tests/verify/verify_inspector_activity_output.R
#   AUI_SHOTS=/tmp/plan198-shots Rscript tests/verify/verify_inspector_activity_output.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
root <- normalizePath(".")
port <- httpuv::randomPort()
app <- callr::r_bg(function(root, port) { setwd(root); suppressMessages(library(shiny))
  shiny::runApp("tests/verify/background_activity_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, port = port), supervise = TRUE)
for (i in 1:300) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit(cleanup(), add = TRUE)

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
send <- function(text, done) {
  ev("(()=>{const e=document.querySelector('.aui-lexical-input[contenteditable=true]');e.focus();return 1})()"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  waitf(sprintf("document.body.innerText.includes(%s)", toJSON(done, auto_unbox = TRUE)), 15)
}
drawer <- "document.querySelector('[data-slot=aui_inspector]')"
row <- "document.querySelector('[data-slot=aui_inspector] [data-slot=aui_task_output_root][data-task-id=agent-a]')"

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30)
chk("background tasks launched", send("launch", "Launched two prototypes"))
chk("sub-agent text arrives", send("talk", "Agent A reported progress"))
chk("forwarded text never enters the chat", isTRUE(ev("!document.querySelector('[data-slot=aui_thread-viewport]').innerText.includes('lazy loading cut startup')")))
ev("document.querySelector('[data-slot=aui_background_activity]').click()")
waitf("!!document.querySelector('[data-slot=aui_background_panel]')", 4)
chk("the popover stays compact (no output)", isTRUE(ev("!document.querySelector('[data-slot=aui_background_panel] [data-slot=aui_task_output_root]')")))
ev("document.querySelector('[data-slot=aui_background_open_panel]').click()")
chk("the Activity tab opens", waitf(paste0(drawer, "?.getAttribute('data-tab')==='activity'"), 4))
chk("agent A shows an output preview with its last line", waitf(paste0(row, "?.querySelector('[data-slot=aui_task_output_preview]')?.textContent.includes('2.0 s')"), 4))
chk("agents without text show none", isTRUE(ev(paste0("!", drawer, ".querySelector('[data-slot=aui_task_output_root][data-task-id=agent-b]')"))))
chk("stray text for an unknown call is dropped", isTRUE(ev("!document.body.innerText.includes('STRAY_SUBAGENT_TEXT')")))
shot("85-activity-output-collapsed")
ev(paste0(row, ".querySelector('[data-slot=aui_task_output_toggle]').click()"))
chk("expanding shows both turns", waitf(paste0("(()=>{const t=", row, "?.querySelector('[data-slot=aui_task_output]')?.textContent||'';return t.includes('Found 12 modules')&&t.includes('2.0 s')&&t.indexOf('Found')<t.indexOf('2.0 s')})()"), 4))
chk("the output box scrolls inside the drawer", isTRUE(ev(paste0("(()=>{const p=", row, ".querySelector('[data-slot=aui_task_output]');const s=getComputedStyle(p);return s.overflowY==='auto'&&p.getBoundingClientRect().right<=", drawer, ".getBoundingClientRect().right+1})()"))))
shot("86-activity-output-open")
chk("finished agent keeps its output in Recently finished", send("finish", "All background work finished") &&
      waitf(paste0("!!", drawer, ".querySelector('[data-slot=aui_task_recent][data-task-id=agent-a] [data-slot=aui_task_output_root]')"), 6))
shot("87-activity-output-finished")
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("INSPECTOR_ACTIVITY_OUTPUT_DONE\n")

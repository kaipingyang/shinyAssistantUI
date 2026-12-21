#!/usr/bin/env Rscript
# Plan 192 — "Quit addin" really ends the Background Job app, and the composer
# footer shows the absolute project path. The app is started the way the
# Background Job starts it (`.claude_run_in_job`, lifecycle nonce set) in a
# separate R process; no RStudio needed. Storage goes to a temporary home.
#   Rscript tests/verify/verify_addin_quit.R
#   AUI_SHOTS=/tmp/plan192-shots Rscript tests/verify/verify_addin_quit.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
source("tests/verify/window_error_capture.R")
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
work <- tempfile("addin-quit-")
project <- file.path(work, "projects", "quit-demo-project")
dir.create(project, recursive = TRUE)
project <- normalizePath(project)
storage <- file.path(work, "storage")
spec_path <- file.path(work, "spec.rds")
log_path <- file.path(work, "job.log")
saveRDS(list(project = project, prewarm = FALSE, permission_mode = "default",
             .claude_bg_nonce = "verify-quit-nonce", .claude_bg_mode = "chat"), spec_path)
port <- httpuv::randomPort()
app <- callr::r_bg(function(spec_path, port, log_path, storage) {
  # A temporary HOME (set after the libraries are found) keeps the gate away from
  # the real claude-kiro launcher and its long-lived Kiro proxy.
  home <- file.path(dirname(storage), "home")
  dir.create(home, showWarnings = FALSE)
  Sys.setenv(SHINYASSISTANTUI_HOME = storage, HOME = home)
  run <- getFromNamespace(".claude_run_in_job", "shinyAssistantUI")
  run(spec_path, port, log_path = log_path, nonce = "verify-quit-nonce", mode = "chat")
  cat("RUN_IN_JOB_RETURNED\n")
}, args = list(spec_path = spec_path, port = port, log_path = log_path, storage = storage),
supervise = TRUE, stdout = file.path(work, "out.txt"), stderr = file.path(work, "err.txt"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit(cleanup(), add = TRUE)
for (i in 1:300) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-62s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
chk("app started like a Background Job", app$is_alive(),
    if (!app$is_alive()) paste(tail(readLines(file.path(work, "err.txt"), warn = FALSE), 5), collapse = " | ") else "")
b <- ChromoteSession$new(width = 1100, height = 760)
errs <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, "exception"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.1) }; FALSE }
shot <- function(name) if (nzchar(shots)) writeBin(
  jsonlite::base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 40)

# Project path under the composer.
chk("project path is shown under the composer",
    waitf(sprintf("document.querySelector('[data-slot=aui_project_path]')?.getAttribute('data-path')===%s",
                  jsonlite::toJSON(project, auto_unbox = TRUE)), 10),
    ev("document.querySelector('[data-slot=aui_project_path]')?.getAttribute('data-path')") %||% "missing")
chk("the folder name stays visible", isTRUE(ev(paste0(
  "(()=>{const b=document.querySelector('[data-slot=aui_project_path]');const n=b.querySelector('span > span:last-child');",
  "const r=n.getBoundingClientRect();return n.textContent==='quit-demo-project'&&r.width>20&&r.right<=b.getBoundingClientRect().right+1})()"))))
chk("the path sits below the input",
    isTRUE(ev("document.querySelector('[data-slot=aui_project_path]').getBoundingClientRect().top>=document.querySelector('.aui-lexical-input').getBoundingClientRect().bottom")))
# A narrow RStudio pane: the parent path truncates, the folder name and the footer fit.
b$Emulation$setDeviceMetricsOverride(width = 420, height = 700, deviceScaleFactor = 1, mobile = FALSE)
Sys.sleep(0.6)
chk("narrow pane: footer fits and the folder name stays visible", isTRUE(ev(paste0(
  "(()=>{const f=document.querySelector('[data-slot=aui_composer_meta_footer]');const b=f.querySelector('[data-slot=aui_project_path]');",
  "const n=b.querySelector('span > span:last-child').getBoundingClientRect();",
  "return f.scrollWidth<=f.clientWidth+1&&n.width>20&&n.right<=f.getBoundingClientRect().right+1&&document.documentElement.scrollWidth<=innerWidth+1})()"))))
shot("39-path-narrow")
# The temporary HOME has no claude-kiro, so the notices show: their text must keep a
# readable width (buttons wrap below) instead of a one-word column.
chk("narrow pane: notice text keeps a readable width beside its icon", isTRUE(ev(paste0(
  "(()=>{const ts=[...document.querySelectorAll('.aui-notice-text')];if(!ts.length)return false;",
  "return ts.every(t=>{const box=t.parentElement.getBoundingClientRect();const icon=t.previousElementSibling;",
  "const ir=icon&&icon.getBoundingClientRect(),tr=t.getBoundingClientRect();const sameRow=!icon||(ir.right<=tr.left+1&&ir.top<tr.bottom&&ir.bottom>tr.top);",
  "return sameRow&&t.getBoundingClientRect().width>=Math.min(box.width-60,200)})})()"))),
  ev("[...document.querySelectorAll('.aui-notice-text')].map(t=>Math.round(t.getBoundingClientRect().width)+'/'+Math.round(t.parentElement.getBoundingClientRect().width)).join(',')") %||% "")
b$Emulation$setDeviceMetricsOverride(width = 1100, height = 760, deviceScaleFactor = 1, mobile = FALSE)
Sys.sleep(0.4)
chk("project path is green and readable", isTRUE(ev(paste0(
  "(()=>{const b=document.querySelector('[data-slot=aui_project_path]');const cv=document.createElement('canvas');cv.width=cv.height=1;const g=cv.getContext('2d');g.fillStyle=getComputedStyle(b).color;g.fillRect(0,0,1,1);const c=[...g.getImageData(0,0,1,1).data].slice(0,3);",
  "const lum=v=>{v/=255;return v<=0.03928?v/12.92:Math.pow((v+0.055)/1.055,2.4)};const L=0.2126*lum(c[0])+0.7152*lum(c[1])+0.0722*lum(c[2]);",
  "return c[1]>c[0]&&c[1]>c[2]&&(1.05/(L+0.05))>=4.5&&parseInt(getComputedStyle(b).fontWeight)>=500})()"))),
  ev("getComputedStyle(document.querySelector('[data-slot=aui_project_path]')).color") %||% "")

# Quit next to the sidebar controls, also when the sidebar is collapsed.
chk("Quit addin button is offered in the Background Job app",
    waitf("!!document.querySelector('[data-slot=aui_addin_quit]')", 10))
# With the sidebar expanded the button sits in the sidebar header, which clips
# overflow: the confirmation must still be fully visible and clickable.
# Plan 202: Quit is the leftmost control at the top of the addin.
leftmost <- paste0("(()=>{const q=document.querySelector('[data-slot=aui_addin_quit]');if(!q)return false;const r=q.getBoundingClientRect();",
  "const others=[...document.querySelectorAll('.aui-root button')].filter(b=>b!==q&&b.offsetParent!==null).filter(b=>{const o=b.getBoundingClientRect();return o.width>0&&Math.abs(o.top-r.top)<12});",
  "return r.left<=24&&others.every(b=>b.getBoundingClientRect().left>r.left)})()")
chk("sidebar expanded: Quit is the leftmost control in the top row", isTRUE(ev(leftmost)))
ev("document.querySelector('[data-slot=aui_addin_quit]').click()")
chk("sidebar expanded: the confirmation is fully visible and on top",
    waitf(paste0("(()=>{const d=document.querySelector('[data-slot=aui_addin_quit_confirm]');if(!d)return false;const r=d.getBoundingClientRect();",
      "const b=document.querySelector('[data-slot=aui_addin_quit_confirm_button]').getBoundingClientRect();",
      "const hit=document.elementFromPoint(b.left+b.width/2,b.top+b.height/2);",
      "return r.left>=0&&r.right<=innerWidth&&!!hit&&d.contains(hit)})()"), 3))
shot("38-quit-confirm-expanded")
ev("document.querySelector('[data-slot=aui_addin_quit_cancel]').click()")
Sys.sleep(0.3)
ev("document.querySelector('[data-slot=aui_sidebar-toggle],[aria-label=\"Collapse sidebar\"]')?.click()")
Sys.sleep(0.5)
chk("Quit stays visible with the sidebar collapsed",
    isTRUE(ev("(()=>{const b=document.querySelector('[data-slot=aui_addin_quit]');if(!b)return false;const r=b.getBoundingClientRect();return r.width>0&&r.top>=0&&r.left>=0})()")))
chk("sidebar collapsed: Quit is the leftmost control in the top row", isTRUE(ev(leftmost)))
shot("40-quit-collapsed")
ev("document.querySelector('[data-slot=aui_addin_quit]').click()")
chk("sidebar collapsed: the confirmation is fully visible and clickable",
    waitf(paste0("(()=>{const d=document.querySelector('[data-slot=aui_addin_quit_confirm]');if(!d)return false;const r=d.getBoundingClientRect();",
      "const b=document.querySelector('[data-slot=aui_addin_quit_confirm_button]').getBoundingClientRect();",
      "const hit=document.elementFromPoint(b.left+b.width/2,b.top+b.height/2);",
      "return r.left>=0&&r.right<=innerWidth&&r.bottom<=innerHeight&&!!hit&&d.contains(hit)})()"), 3))
chk("Quit asks for confirmation first", waitf("!!document.querySelector('[data-slot=aui_addin_quit_confirm]')", 3),
    ev("document.querySelector('[data-slot=aui_addin_quit_warning]')?.textContent") %||% "")
shot("41-quit-confirm")
ev("document.querySelector('[data-slot=aui_addin_quit_cancel]').click()")
Sys.sleep(0.5)
chk("Cancel keeps the app running", app$is_alive() && isTRUE(ev("!document.querySelector('[data-slot=aui_addin_stopped]')")))
ev("document.querySelector('[data-slot=aui_addin_quit]').click()")
waitf("!!document.querySelector('[data-slot=aui_addin_quit_confirm_button]')", 3)
ev("document.querySelector('[data-slot=aui_addin_quit_confirm_button]').click()")
chk("page shows that the addin stopped",
    waitf("document.querySelector('[data-slot=aui_addin_stopped]')?.getAttribute('data-phase')==='stopped'", 10))
shot("42-stopped")
exited <- FALSE
for (i in 1:150) { if (!app$is_alive()) { exited <- TRUE; break }; Sys.sleep(0.1) }
chk("the job process ends by itself", exited)
out <- if (file.exists(file.path(work, "out.txt"))) readLines(file.path(work, "out.txt"), warn = FALSE) else character()
chk("runApp returned normally", any(grepl("RUN_IN_JOB_RETURNED", out, fixed = TRUE)))
log_lines <- if (file.exists(log_path)) readLines(log_path, warn = FALSE) else character()
# Plan 204: a Quit is recorded as its own exit reason, with exit code 0.
chk("job log records the quit", any(grepl("event=quit", log_lines, fixed = TRUE) &
                                      grepl("reason=quit", log_lines, fixed = TRUE) &
                                      grepl("exit_code=0", log_lines, fixed = TRUE)),
    paste(utils::tail(log_lines, 2), collapse = " | "))
chk("the instance file is removed at exit",
    !file.exists(paste0(log_path, ".instance.json")))
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("ADDIN_QUIT_DONE\n")

#!/usr/bin/env Rscript
# Plan 200 — artifacts in the inspector drawer: a new artifact opens the
# Artifacts tab (wider than other tabs, chat stays usable), a switcher for several,
# × closes; the status-line entry reopens it; status entries share one style.
#   Rscript tests/verify/verify_inspector_artifacts.R
#   AUI_SHOTS=/tmp/plan200-shots Rscript tests/verify/verify_inspector_artifacts.R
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
home <- tempfile("inspector-artifacts-home-"); dir.create(home)
port <- httpuv::randomPort()
app <- callr::r_bg(function(root, port, home) {
  Sys.setenv(HOME = home, SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"))
  setwd(root); suppressMessages(library(shiny))
  shiny::runApp("tests/verify/inspector_artifacts_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, port = port, home = home), supervise = TRUE)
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
size <- function(w, h) { b$Emulation$setDeviceMetricsOverride(width = w, height = h, deviceScaleFactor = 1, mobile = FALSE); Sys.sleep(0.6) }
click <- function(sel) ev(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return false;e.click();return true})()", toJSON(sel, auto_unbox = TRUE)))
send <- function(text, done) {
  ev("(()=>{const e=document.querySelector('.aui-lexical-input[contenteditable=true]');e.focus();return 1})()"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  waitf(sprintf("document.body.innerText.includes(%s)", toJSON(done, auto_unbox = TRUE)), 15)
}
drawer <- "document.querySelector('[data-slot=aui_inspector]')"
entry <- "document.querySelector('[data-slot=aui_artifacts_status]')"
b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30)
chk("no artifacts entry before any artifact", isTRUE(ev(paste0("!", entry))))
chk("first artifact arrives", send("doc", "Drafted a plan"))
chk("the drawer opens on the Artifacts tab", waitf(paste0(drawer, "?.getAttribute('data-tab')==='artifacts'"), 6))
chk("no separate 45% side panel any more", isTRUE(ev("document.querySelectorAll('.aui-artifact-panel').length===1&&!!document.querySelector('[data-slot=aui_inspector] .aui-artifact-panel')")))
chk("markdown renders in the drawer", isTRUE(ev(paste0(drawer, ".querySelector('.aui-artifact-markdown h1')?.textContent==='Project Plan'"))))
wide <- ev(paste0("(()=>{const d=", drawer, ".getBoundingClientRect();const r=document.querySelector('.aui-root').getBoundingClientRect();const c=document.querySelector('.aui-lexical-input').getBoundingClientRect();return JSON.stringify({w:Math.round(d.width),root:Math.round(r.width),mode:", drawer, ".getAttribute('data-mode'),cr:Math.round(c.right),dl:Math.round(d.left)})})()"))
wd <- jsonlite::fromJSON(wide)
chk("wide push: about 45% of the widget, between 360 and 720 px", wd$mode == "push" && wd$w >= 360 && wd$w <= 720 && abs(wd$w - 0.45 * wd$root) <= 4, wide)
chk("the composer stays beside the drawer", wd$cr <= wd$dl + 1, wide)
chk("one artifact needs no switcher", isTRUE(ev(paste0("!", drawer, ".querySelector('[data-slot=aui_artifact_list]')"))))
chk("status entry: 1 artifact", isTRUE(ev(paste0(entry, "?.textContent==='1 artifact'"))))
shot("95-artifacts-tab")
chk("second artifact arrives", send("page", "Built a page"))
chk("the HTML artifact is shown, sandboxed", waitf(paste0("(()=>{const f=", drawer, ".querySelector('iframe.aui-artifact-html');return !!f&&f.getAttribute('sandbox')===''})()"), 6))
chk("a switcher lists both", isTRUE(ev(paste0(drawer, ".querySelectorAll('[data-slot=aui_artifact_item]').length===2"))))
ev(paste0(drawer, ".querySelector('[data-slot=aui_artifact_item][data-artifact-id=\"doc-1\"]').click()"))
chk("switching shows the plan again", waitf(paste0(drawer, ".querySelector('.aui-artifact-title')?.textContent==='Project Plan'"), 4))
shot("96-artifacts-switcher")
ev(paste0(drawer, ".querySelector('.aui-artifact-close').click()"))
chk("× closes the artifact and the drawer", waitf(paste0("!", drawer), 4))
chk("status entry: 2 artifacts", isTRUE(ev(paste0(entry, "?.textContent==='2 artifacts'"))))
ev(paste0(entry, ".click()"))
chk("the entry reopens the tab with the list", waitf(paste0(drawer, "?.getAttribute('data-tab')==='artifacts'&&", drawer, ".querySelectorAll('[data-slot=aui_artifact_item]').length===2"), 4))
chk("tabs: activity, artifacts", identical(unlist(ev(paste0("[...", drawer, ".querySelectorAll('[data-slot=aui_inspector_tab]')].map(t=>t.getAttribute('data-tab'))"))), c("activity", "artifacts")))
ev(paste0(drawer, ".querySelector('[data-slot=aui_inspector_tab][data-tab=activity]').click()"))
chk("other tabs keep the normal width", waitf(paste0("Math.round(", drawer, ".getBoundingClientRect().width)===360"), 4))
ev("document.querySelector('[data-slot=aui_inspector_close]').click()")
chk("status entries share one font size", isTRUE(ev("(()=>{const s=[...document.querySelectorAll('.aui-status-entry')].map(e=>getComputedStyle(e).fontSize);return s.length>=1&&s.every(v=>v==='12px')})()")),
    paste(unlist(ev("[...document.querySelectorAll('.aui-status-entry')].map(e=>getComputedStyle(e).fontSize)")), collapse = ","))
size(460, 760)
ev(paste0(entry, ".click()"))
chk("narrow: the Artifacts tab covers the widget", waitf(paste0(drawer, "?.getAttribute('data-mode')==='full'"), 4))
shot("97-artifacts-narrow")
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("INSPECTOR_ARTIFACTS_DONE\n")

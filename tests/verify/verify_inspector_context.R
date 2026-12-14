#!/usr/bin/env Rscript
# Plan 199 — inspector Context tab (0.5.8.9021: the entry is the composer ring; the
# status line has none): ring from the turn's usage,
# quick popover, Open in panel, categories / breakdown / memory files through the
# real R context_view path with a fake SDK client; memory file paths are reduced
# to base names.
#   Rscript tests/verify/verify_inspector_context.R
#   AUI_SHOTS=/tmp/plan199-shots Rscript tests/verify/verify_inspector_context.R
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
home <- tempfile("inspector-context-home-"); dir.create(home)
port <- httpuv::randomPort()
app <- callr::r_bg(function(root, port, home) {
  Sys.setenv(HOME = home, SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"))
  setwd(root); suppressMessages(library(shiny))
  shiny::runApp("tests/verify/inspector_mcp_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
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
ring <- "document.querySelector('.aui-composer-action-wrapper [data-context-entry]')"
drawer <- "document.querySelector('[data-slot=aui_inspector]')"

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30)
chk("before any usage the composer entry reads Context", waitf(paste0(ring, "?.textContent==='Context'"), 8))
chk("first reply arrives", send("hello", "Echo: hello"))
chk("150k of the 187k auto-compact threshold is Warning: 37k left", waitf(paste0(ring, "?.textContent==='37k left'&&", ring, ".dataset.status==='warning'"), 8),
    ev(paste0(ring, "?.textContent")) %||% "")
chk("no context ring in the status line", isTRUE(ev("!document.querySelector('[data-slot=aui_composer_meta_footer] [data-slot=aui_context_ring]')")))
click(".aui-composer-action-wrapper [data-context-entry]")
chk("popover shows tokens and the summary", waitf("(()=>{const p=document.querySelector('[data-slot=aui_context_panel]');return !!p&&p.innerText.includes('150k / 200k tokens')&&!!p.querySelector('[data-slot=aui_context_summary]')})()", 6))
shot("90-context-popover")
click("[data-slot=aui_context_open_panel]")
chk("Open in panel opens the Context tab", waitf(paste0(drawer, "?.getAttribute('data-tab')==='context'&&!!", drawer, ".querySelector('[data-slot=aui_context_categories]')"), 6))
chk("tabs: activity, context, mcp", identical(unlist(ev(paste0("[...", drawer, ".querySelectorAll('[data-slot=aui_inspector_tab]')].map(t=>t.getAttribute('data-tab'))"))), c("activity", "context", "mcp")))
chk("categories plus the derived auto-compact buffer listed", isTRUE(ev(paste0(drawer, ".querySelectorAll('[data-slot=aui_context_category]').length===5"))))
chk("free space is muted", isTRUE(ev(paste0(drawer, ".querySelector('[data-slot=aui_context_category][data-name=\"Free space\"]').dataset.reserve==='true'"))))
chk("message breakdown shown", isTRUE(ev(paste0(drawer, ".querySelector('[data-slot=aui_context_breakdown]')?.innerText.includes('Tool results')"))))
chk("memory file by base name only", isTRUE(ev(paste0(drawer, ".querySelector('[data-slot=aui_context_memory]')?.innerText.includes('CLAUDE.md')"))))
chk("auto-compact line", isTRUE(ev(paste0(drawer, ".querySelector('[data-slot=aui_context_autocompact]')?.textContent.includes('on at 187k')"))))
chk("categories are not indented by host list styles", isTRUE(ev(paste0("(()=>{const t=", drawer, ".querySelector('[data-slot=aui_context_tab]').getBoundingClientRect();const c=", drawer, ".querySelector('[data-slot=aui_context_category]').getBoundingClientRect();return c.left-t.left<=16})()"))))
shot("91-context-tab")
ev("document.querySelector('[data-slot=aui_context_refresh]').click()")
chk("refresh keeps the data", waitf(paste0(drawer, ".querySelectorAll('[data-slot=aui_context_category]').length===5&&!", drawer, ".querySelector('[data-slot=aui_context_refresh]').disabled"), 6))
html <- ev("document.documentElement.outerHTML")
chk("memory file paths never reach the page", is.character(html) && !grepl("CONTEXT_PATH_PRIVACY_SENTINEL", html, fixed = TRUE))
chk("no chat bubble for the context request", isTRUE(ev("!document.querySelector('[data-slot=aui_thread-viewport]').innerText.includes('Context usage')")))
ev("document.querySelector('[data-slot=aui_inspector_close]').click()")
size(460, 760)
chk("narrow: footer has no horizontal overflow", isTRUE(ev("(()=>{const f=document.querySelector('[data-slot=aui_composer_meta_footer]');return f&&f.scrollWidth<=f.clientWidth+1})()")))
chk("narrow: ring and MCP stay visible", isTRUE(ev("(()=>{const root=document.querySelector('.aui-root').getBoundingClientRect();return ['context-display-trigger','aui_mcp_status'].every(s=>{const r=document.querySelector('[data-slot='+s+']')?.getBoundingClientRect();return r&&r.width>0&&r.right<=root.right+1})})()")))
shot("92-context-narrow")
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("INSPECTOR_CONTEXT_DONE\n")

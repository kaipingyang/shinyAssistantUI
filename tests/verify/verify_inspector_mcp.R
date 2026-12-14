#!/usr/bin/env Rscript
# Plan 197 — inspector MCP tab: status-line entry "MCP n/m", quick popover,
# Open in panel, Reconnect / Disable through the real R MCP code path with a fake
# SDK client; server config (with a secret sentinel) never reaches the page.
#   Rscript tests/verify/verify_inspector_mcp.R
#   AUI_SHOTS=/tmp/plan197-shots Rscript tests/verify/verify_inspector_mcp.R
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
home <- tempfile("inspector-mcp-home-"); dir.create(home)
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
chip <- "document.querySelector('[data-slot=aui_mcp_status]')"
drawer <- "document.querySelector('[data-slot=aui_inspector]')"
server_status <- function(name) ev(sprintf(
  "document.querySelector('[data-slot=aui_inspector] [data-server=%s]')?.getAttribute('data-status')", name))

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30)
chk("the MCP entry is offered before the first reply", waitf(paste0("!!", chip), 10))
chk("before a session it reads plain MCP", isTRUE(ev(paste0(chip, ".textContent.trim()==='MCP'"))))
chk("first reply arrives", send("hello", "Echo: hello"))
chk("status refreshes after the turn: MCP 1/2, amber", waitf(paste0(
  chip, ".textContent.includes('MCP 1/2')&&", chip, ".getAttribute('data-severity')==='warn'"), 8))
click("[data-slot=aui_mcp_status]")
chk("popover lists the three servers", waitf("document.querySelectorAll('[data-slot=aui_mcp_panel] [data-slot=aui_mcp_server]').length===3", 5))
chk("popover shows the failure reason", isTRUE(ev("document.querySelector('[data-slot=aui_mcp_panel] [data-slot=aui_mcp_error]')?.textContent.includes('ENOENT')")))
chk("popover has no action buttons", isTRUE(ev("!document.querySelector('[data-slot=aui_mcp_panel] [data-slot=aui_mcp_reconnect]')")))
chk("tool count shown", isTRUE(ev("document.querySelector('[data-slot=aui_mcp_panel] [data-server=r_session] [data-slot=aui_mcp_tools]')?.textContent==='3 tools'")))
shot("80-mcp-popover")
click("[data-slot=aui_mcp_open_panel]")
chk("Open in panel opens the MCP tab", waitf(paste0(drawer, "?.getAttribute('data-tab')==='mcp'&&!!", drawer, ".querySelector('[data-slot=aui_mcp_tab] [data-slot=aui_mcp_list]')"), 6))
chk("the popover closes", isTRUE(ev("!document.querySelector('[data-slot=aui_mcp_panel]')")))
chk("drawer tabs: activity, context, mcp", identical(unlist(ev(paste0("[...", drawer, ".querySelectorAll('[data-slot=aui_inspector_tab]')].map(t=>t.getAttribute('data-tab'))"))), c("activity", "context", "mcp")))
chk("server cards are not indented by host list styles", isTRUE(ev(paste0("(()=>{const t=", drawer, ".querySelector('[data-slot=aui_mcp_tab]').getBoundingClientRect();const c=", drawer, ".querySelector('[data-slot=aui_mcp_server]').getBoundingClientRect();return Math.abs(c.left-t.left)<=2})()"))))
shot("81-mcp-tab")
ev("document.querySelector('[data-slot=aui_inspector] [data-server=github] [data-slot=aui_mcp_reconnect]').click()")
chk("Reconnect shows progress", waitf("!!document.querySelector('[data-slot=aui_inspector] [data-server=github] [data-slot=aui_mcp_busy]')", 4))
chk("Reconnect settles to connected", waitf("document.querySelector('[data-slot=aui_inspector] [data-server=github]')?.getAttribute('data-status')==='connected'&&!document.querySelector('[data-slot=aui_inspector] [data-slot=aui_mcp_busy]')", 8),
    server_status("github") %||% "")
chk("the entry turns green: MCP 2/2", waitf(paste0(chip, ".textContent.includes('MCP 2/2')&&", chip, ".getAttribute('data-severity')==='ok'"), 4))
ev("document.querySelector('[data-slot=aui_inspector] [data-server=r_session] [data-slot=aui_mcp_toggle]').click()")
chk("Disable settles to disabled", waitf("document.querySelector('[data-slot=aui_inspector] [data-server=r_session]')?.getAttribute('data-status')==='disabled'", 8))
chk("a disabled server offers Enable and no Reconnect", isTRUE(ev("(()=>{const r=document.querySelector('[data-slot=aui_inspector] [data-server=r_session]');return r.querySelector('[data-slot=aui_mcp_toggle]').textContent==='Enable'&&!r.querySelector('[data-slot=aui_mcp_reconnect]')})()")))
chk("the entry counts enabled servers: MCP 1/1", waitf(paste0(chip, ".textContent.includes('MCP 1/1')"), 4))
ev("document.querySelector('[data-slot=aui_mcp_refresh]').click()")
chk("Refresh keeps the list", waitf("document.querySelectorAll('[data-slot=aui_inspector] [data-slot=aui_mcp_server]').length===3", 4))
shot("82-mcp-after-actions")
page_text <- ev("document.documentElement.outerHTML")
chk("server config never reaches the page", is.character(page_text) && !grepl("MCP_CONFIG_SECRET_SENTINEL", page_text, fixed = TRUE))
chk("the MCP actions add no chat bubbles", isTRUE(ev("!document.body.innerText.includes('MCP server')")))
ev("document.querySelector('[data-slot=aui_inspector_close]').click()")
size(460, 760)
chk("narrow: the entry stays visible in the footer", waitf(paste0("(()=>{const c=", chip, ";if(!c)return false;const r=c.getBoundingClientRect();const root=document.querySelector('.aui-root').getBoundingClientRect();return r.width>0&&r.right<=root.right+1})()"), 4))
chk("narrow: footer has no horizontal overflow", isTRUE(ev("(()=>{const f=document.querySelector('[data-slot=aui_composer_meta_footer]');return f&&f.scrollWidth<=f.clientWidth+1})()")))
shot("83-mcp-narrow")
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("INSPECTOR_MCP_DONE\n")

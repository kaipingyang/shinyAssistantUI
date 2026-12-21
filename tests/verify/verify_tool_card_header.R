#!/usr/bin/env Rscript
# Plan 205 — tool card header in the Claude Code CLI style: `Tool(args)` with a
# line icon and a result summary, no "Used tool:"; consecutive calls of one tool
# merge into "Tool ×N" that expands; only a card awaiting approval stays visible
# in a closed run (0.5.8.9052; failed cards hide too).
#   Rscript tests/verify/verify_tool_card_header.R
#   AUI_SHOTS=/tmp/plan205-shots Rscript tests/verify/verify_tool_card_header.R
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
app <- callr::r_bg(function(root, port) {
  setwd(root); suppressMessages(library(shiny))
  shiny::runApp("tests/verify/tool_card_header_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, port = port), supervise = TRUE)
for (i in 1:300) {
  if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE },
                                  error = function(e) FALSE)) break
  Sys.sleep(0.1)
}
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit(cleanup(), add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-66s %s\n", if (ok) "PASS" else "FAIL", name, paste(detail, collapse = " ")))
  if (!ok) fail <<- c(fail, name)
}
b <- ChromoteSession$new(width = 1100, height = 900)
errs <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, "exception"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 15) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.15) }; FALSE }
shot <- function(name) if (nzchar(shots)) writeBin(
  jsonlite::base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
send <- function(text, done) {
  ev("(()=>{const e=document.querySelector('.aui-lexical-input[contenteditable=true]');e.focus();return 1})()"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  waitf(sprintf("document.body.innerText.includes(%s)", toJSON(done, auto_unbox = TRUE)), 20)
}
# A run is a header button; its cards live in the messages tagged with its run id
# (one tool call per message), or inside [data-slot=aui_tool_run] within one message.
trig <- function(name, extra = "") sprintf("[...document.querySelectorAll('[data-slot=aui_tool_run_trigger][data-tool-name=%s]')]%s", name, extra)
cards_of <- function(name) sprintf("(()=>{const t=%s;if(!t)return [];const id=t.dataset.toolRunId;const box=t.closest('[data-slot=aui_tool_run]');return id?[...document.querySelectorAll('[data-tool-run=\"'+id+'\"] .aui-shiny-tool')]:box?[...box.querySelectorAll('.aui-shiny-tool')]:[]})()", trig(name, "[0]"))
visible <- function(sel) sprintf("(()=>{const e=document.querySelector(%s);return !!e&&e.getClientRects().length>0})()", toJSON(sel, auto_unbox = TRUE))
card_title <- function(id) sprintf("(()=>{const r=[...document.querySelectorAll('.aui-shiny-tool')].find(e=>e.querySelector('[data-slot=tool-fallback-trigger]')?.getAttribute('aria-label')?.includes(%s));return r?r.querySelector('[data-slot=tool-fallback-trigger]').innerText:null})()", toJSON(id, auto_unbox = TRUE))

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 40)
chk("tool reply rendered", send("tools", "DONE_TOOLS"))
Sys.sleep(0.8)
chk("no visible 'Used tool:' text", isTRUE(ev("![...document.querySelectorAll('[data-slot=tool-fallback-trigger],[data-slot=aui_tool_run_trigger]')].some(t=>t.innerText.includes('Used tool'))")))
chk("aria-labels keep 'Used tool: …' for tools and tests", isTRUE(ev("!!document.querySelector('[aria-label=\"Used tool: Bash(ls -la)\"]')")))
chk("WebSearch ×4 merged into one run (ToolSearch joined it)", isTRUE(ev(paste0(trig("WebSearch", "[0]"), "?.dataset.count==='4'&&", cards_of("WebSearch"), ".length===5"))), ev(paste0("JSON.stringify({n:", trig("WebSearch", ".length"), ",cards:", cards_of("WebSearch"), ".length})")))
chk("the run header reads WebSearch ×4", isTRUE(ev(paste0("/WebSearch\\s*×4/.test(", trig("WebSearch", "[0]"), "?.innerText||'')"))))
chk("collapsed run hides its finished cards", isTRUE(ev(paste0(cards_of("WebSearch"), ".every(e=>e.getClientRects().length===0)"))))
chk("collapsed run leaves no blank rows", isTRUE(ev("(()=>{const t=document.querySelector('[data-slot=aui_tool_run_trigger][data-tool-name=WebSearch]');const id=t.dataset.toolRunId;return [...document.querySelectorAll('[data-tool-run-role=member][data-tool-run=\"'+id+'\"]')].every(m=>m.closest('[data-slot=aui_message-slot]').getClientRects().length===0)})()")))
shot("01-collapsed")
ev(paste0(trig("WebSearch", "[0]"), ".click()"))
chk("expanding shows every call, ToolSearch included", waitf(paste0(cards_of("WebSearch"), ".filter(e=>e.getClientRects().length>0).length===5"), 5))
shot("02-expanded")
ev(paste0(trig("WebSearch", "[0]"), ".click()"))

# Bash ok + Bash fail form one run; 0.5.8.9052: the failed one hides with the run.
chk("Bash ok/fail run shows 1 failed", isTRUE(ev(paste0(trig("Bash", ".some(t=>/1 failed/.test(t.innerText))")))))
chk("the failed Bash hides in a collapsed run", isTRUE(ev("(()=>{const t=[...document.querySelectorAll('[data-slot=tool-fallback-trigger]')].find(t=>t.getAttribute('aria-label')?.includes('Bash(false)'));return !!t&&t.getClientRects().length===0})()")))
ev("[...document.querySelectorAll('[data-slot=aui_tool_run_trigger][aria-expanded=false]')].forEach(t=>t.click())")
Sys.sleep(0.5)
chk("Bash ok summary is exit 0", isTRUE(ev("(()=>{const r=[...document.querySelectorAll('.aui-shiny-tool')].find(e=>e.querySelector('[aria-label*=\"Bash(ls -la)\"]'));return r?.querySelector('[data-slot=tool-fallback-summary]')?.innerText==='exit 0'})()")))
chk("Bash fail summary is a red exit 1", isTRUE(ev("(()=>{const r=[...document.querySelectorAll('.aui-shiny-tool')].find(e=>e.querySelector('[aria-label*=\"Bash(false)\"]'));const s=r?.querySelector('[data-slot=tool-fallback-summary]');return s?.innerText==='exit 1'&&s.dataset.tone==='error'})()")))
chk("Read shows 3 lines with a file icon", isTRUE(ev("(()=>{const r=[...document.querySelectorAll('.aui-shiny-tool')].find(e=>e.dataset.toolName==='Read');return r?.querySelector('[data-slot=tool-fallback-summary]')?.innerText==='3 lines'&&!!r.querySelector('[data-tool-kind=file]')})()")))
chk("Edit shows +2 −1", isTRUE(ev("(()=>{const r=[...document.querySelectorAll('.aui-shiny-tool')].find(e=>e.dataset.toolName==='Edit');return r?.querySelector('[data-slot=tool-fallback-summary]')?.innerText==='+2 −1'})()")))
chk("MCP tool reads r_session · run_r with a plug icon", isTRUE(ev("(()=>{const r=[...document.querySelectorAll('.aui-shiny-tool')].find(e=>e.dataset.toolName==='mcp__r_session__run_r');return r?.querySelector('[data-slot=tool-fallback-name]')?.innerText==='r_session · run_r'&&!!r.querySelector('[data-tool-kind=mcp]')})()")))
chk("sub-agent Bash calls merge under the agent, indented like their cards", isTRUE(ev("(()=>{const t=[...document.querySelectorAll('[data-slot=aui_tool_run_trigger][data-tool-name=Bash]')].find(t=>t.style.getPropertyValue('--aui-tool-depth')==='1'&&getComputedStyle(t).paddingInlineStart==='16px');if(!t)return false;const id=t.dataset.toolRunId;const cards=[...document.querySelectorAll('[data-tool-run=\"'+id+'\"] .aui-shiny-tool')];return t.dataset.count==='2'&&cards.length===2&&cards.every(c=>c.dataset.toolDepth==='1')})()")))
chk("WebSearch summary shows result count and domains, no query string", isTRUE(ev("(()=>{const r=[...document.querySelectorAll('.aui-shiny-tool')].find(e=>e.dataset.toolName==='WebSearch');const t=r?.querySelector('[data-slot=tool-fallback-summary]')?.textContent;return t==='2 results · example.org, docs.example.com'})()")), ev("[...document.querySelectorAll('.aui-shiny-tool')].find(e=>e.dataset.toolName==='WebSearch')?.querySelector('[data-slot=tool-fallback-summary]')?.textContent"))
chk("the WebSearch run header shows 8 results in total", isTRUE(ev(paste0(trig("WebSearch", "[0]"), "?.querySelector('[data-slot=aui_tool_run_results]')?.textContent==='8 results'"))))
chk("WebFetch summary shows only the domain", isTRUE(ev("(()=>{const r=[...document.querySelectorAll('.aui-shiny-tool')].find(e=>e.dataset.toolName==='WebFetch');return r?.querySelector('[data-slot=tool-fallback-summary]')?.textContent==='cran.r-project.org'})()")))
chk("args are monospace and truncated on one line", isTRUE(ev("(()=>{const a=document.querySelector('[data-slot=tool-fallback-args]');const s=getComputedStyle(a);return /mono/i.test(s.fontFamily)&&s.whiteSpace==='nowrap'&&s.textOverflow==='ellipsis'})()")))
shot("03-all-expanded")

# A run holding an approval keeps the approval card visible and clickable.
chk("approval reply started", waitf("true", 1) && send("approve", "rm scratch.txt"))
chk("the approval card is visible inside its collapsed run", waitf("(()=>{const b=[...document.querySelectorAll('button')].find(b=>b.innerText.trim()==='Approve'&&!b.disabled);return !!b&&b.getClientRects().length>0})()", 10))
shot("04-approval")
ev("[...document.querySelectorAll('button')].find(b=>b.innerText.trim()==='Approve'&&!b.disabled).click()")
chk("approving completes the reply", waitf("document.body.innerText.includes('APPROVAL_SETTLED')", 10))

b$Emulation$setDeviceMetricsOverride(width = 420, height = 800, deviceScaleFactor = 1, mobile = FALSE); Sys.sleep(0.8)
chk("narrow: no tool header overflows the widget", isTRUE(ev("(()=>{const w=document.querySelector('.aui-root').getBoundingClientRect().right+1;return [...document.querySelectorAll('[data-slot=tool-fallback-trigger],[data-slot=aui_tool_run_trigger]')].filter(t=>t.getClientRects().length).every(t=>t.getBoundingClientRect().right<=w)})()")))
shot("05-narrow")
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("TOOL_CARD_HEADER_DONE\n")

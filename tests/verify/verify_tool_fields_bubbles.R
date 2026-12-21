#!/usr/bin/env Rscript
# 0.5.8.9012 gate: generic field view for tools without a dedicated view, the
# SendMessage card, and long user bubbles (collapsed / Show more, stable height on
# hover, no content reversal while wheel scrolling a 200-row history).
#   Rscript tests/verify/verify_tool_fields_bubbles.R
#   AUI_SHOTS=/tmp/fields-shots Rscript tests/verify/verify_tool_fields_bubbles.R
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
root <- normalizePath(".")
installed <- find.package("shinyAssistantUI")
for (file in c("shinyAssistantUI.js", "style.css")) {
  if (!identical(unname(tools::md5sum(file.path(root, "inst/www", file))),
                 unname(tools::md5sum(file.path(installed, "www", file))))) {
    stop("installed ", file, " differs from inst/www; build + R CMD INSTALL first")
  }
}
cat("installed=", installed, "\n", sep = "")
port <- httpuv::randomPort()
logs <- c(tempfile("aui-fields-out-"), tempfile("aui-fields-err-"))
app <- callr::r_bg(function(root, port) {
  setwd(root); suppressMessages(library(shiny))
  shiny::runApp("tests/verify/tool_fields_bubbles_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, port = port), stdout = logs[[1L]], stderr = logs[[2L]], supervise = TRUE)
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app, logs)
on.exit(cleanup(), add = TRUE)
for (i in seq_len(300L)) {
  if (!app$is_alive()) stop(paste(readLines(logs[[2L]], warn = FALSE), collapse = "\n"))
  if (any(grepl("Listening on", readLines(logs[[2L]], warn = FALSE)))) break
  Sys.sleep(0.1)
}

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-66s %s\n", if (ok) "PASS" else "FAIL", name, paste(detail, collapse = " ")))
  if (!ok) fail <<- c(fail, name)
}
chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), "--disable-dev-shm-usage",
                                   "--no-sandbox", "--disable-gpu")))
b <- ChromoteSession$new(width = 1000, height = 760)
stage <- "boot"
window_errors <- capture_browser_window_errors(b, function() stage)
errs <- character()
b$Runtime$consoleAPICalled(callback_ = function(e) if (identical(e$type, "error")) {
  errs <<- c(errs, paste(stage, paste(vapply(e$args, function(a)
    as.character(a$value %||% a$description %||% ""), ""), collapse = " ")))
})
b$Runtime$exceptionThrown(callback_ = function(e) {
  errs <<- c(errs, paste(stage, e$exceptionDetails$exception$description %||% e$exceptionDetails$text))
})
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 15) {
  t <- Sys.time() + secs
  while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.15) }
  FALSE
}
shot <- function(name) if (nzchar(shots)) writeBin(
  jsonlite::base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
send <- function(text, done) {
  ev("(()=>{const e=document.querySelector('.aui-lexical-input[contenteditable=true]');e.focus();return 1})()"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.3)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  waitf(sprintf("document.body.innerText.includes(%s)", toJSON(done, auto_unbox = TRUE)), 20)
}
card <- function(name) sprintf("[...document.querySelectorAll('.aui-shiny-tool')].find(e=>e.dataset.toolName===%s)",
                               toJSON(name, auto_unbox = TRUE))

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
chk("composer ready", waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 40))

stage <- "tools"
chk("tool reply rendered", send("tools", "DONE_TOOLS"))
Sys.sleep(0.8)
ev("[...document.querySelectorAll('[data-slot=aui_tool_run_trigger][aria-expanded=false]')].forEach(t=>t.click())")
Sys.sleep(0.4)
sm <- card("SendMessage")
chk("SendMessage header reads → researcher", isTRUE(ev(sprintf(
  "(()=>{const c=%s;return !!c&&/→ researcher/.test(c.querySelector('[data-slot=tool-fallback-trigger]')?.innerText||'')})()", sm))))
chk("SendMessage header summary is delivered", isTRUE(ev(sprintf(
  "(()=>{const c=%s;return c?.querySelector('[data-slot=tool-fallback-summary]')?.innerText==='delivered'})()", sm))))
chk("SendMessage body renders the message as Markdown", isTRUE(ev(sprintf(
  "(()=>{const c=%s;const b=c?.querySelector('[data-arg-view=message] [data-slot=aui_message_body]');return !!b&&b.querySelector('strong')?.innerText==='check'&&b.querySelectorAll('li').length===2})()", sm))))
chk("SendMessage shows the summary as subtitle and hides echo fields", isTRUE(ev(sprintf(
  "(()=>{const c=%s;const v=c?.querySelector('[data-arg-view=message]');return !!v&&v.querySelector('[data-slot=aui_message_subtitle]')?.innerText==='check build logs'&&!/recipient_kind/.test(v.innerText)})()", sm))))
chk("SendMessage result is one line with Raw", isTRUE(ev(sprintf(
  "(()=>{const c=%s;const r=c?.querySelector('[data-result-view=send-message]');return !!r&&r.querySelector('[data-slot=aui_send_message_summary]')?.innerText==='delivered'&&!r.querySelector('[data-result-view=json]')})()", sm))))
ev(sprintf("%s?.querySelector('[data-result-view=send-message] [data-slot=aui_fields_raw_toggle]')?.click()", sm))
chk("SendMessage Raw shows the full result", waitf(sprintf(
  "(()=>{const c=%s;return /inbox/.test(c?.querySelector('[data-result-view=send-message]')?.innerText||'')})()", sm), 3))

mcp <- card("mcp__docs__search")
chk("MCP tool args render as fields", isTRUE(ev(sprintf(
  "(()=>{const v=%s?.querySelector('[data-arg-view=fields]');return !!v&&v.querySelector('[data-slot=aui_fields_table] [data-field-key=query]')?.innerText.includes('htmlwidgets')&&!!v.querySelector('[data-field-key=limit]')})()", mcp))))
chk("nested args start collapsed and open on click", isTRUE(ev(sprintf(
  "(()=>{const n=%s?.querySelector('[data-field-key=filters][data-field-type=json]');if(!n||n.dataset.jsonOpen!=='false')return false;n.querySelector('button').click();return true})()", mcp))) &&
    waitf(sprintf("%s?.querySelector('[data-field-key=filters]')?.dataset.jsonOpen==='true'", mcp), 3))
chk("long text field is Markdown, collapsed with Show more", isTRUE(ev(sprintf(
  "(()=>{const t=%s?.querySelector('[data-field-key=notes] [data-slot=aui_field_text]');return t?.dataset.collapsed==='true'&&t.querySelector('[data-slot=aui_field_text_toggle]')?.innerText==='Show more'})()", mcp))))
chk("Raw toggle shows the full args JSON", isTRUE(ev(sprintf(
  "(()=>{const v=%s?.querySelector('[data-arg-view=fields]');v.querySelector(':scope > [data-slot=aui_fields_raw_toggle]').click();return true})()", mcp))) &&
    waitf(sprintf("/\"tags\"/.test(%s?.querySelector('[data-slot=aui_fields_raw]')?.innerText||'')", mcp), 3))
chk("object result renders as fields", isTRUE(ev(sprintf(
  "(()=>{const r=%s?.querySelector('[data-result-view=fields]');return !!r&&!!r.querySelector('[data-field-key=status]')&&!!r.querySelector('[data-field-key=hits][data-field-type=json]')})()", mcp))))
chk("TaskStop shows the target task id", isTRUE(ev(sprintf(
  "(()=>{const v=%s?.querySelector('[data-arg-view=task]');return v?.dataset.taskRef==='bg-123'&&v.querySelector('[data-slot=aui_task_ref_id]')?.innerText==='bg-123'})()", card("TaskStop")))))
shot("01-tools")

stage <- "long-prompt"
long <- paste0("LONGPROMPT_START ", paste(rep("pasted words that make a very long single line prompt", 20), collapse = " "), " LONGPROMPT_END")
chk("long prompt sent", send(long, "Echo: LONGPROMPT_START"))
Sys.sleep(0.6)
bubble <- "[...document.querySelectorAll('[data-slot=aui_user-message-collapsible]')].find(e=>e.innerText.includes('LONGPROMPT_START'))"
chk("long user bubble is collapsed to 6 lines", isTRUE(ev(sprintf(
  "(()=>{const b=%s;if(!b||b.dataset.collapsed!=='true')return false;const clip=b.querySelector('[data-slot=aui_user-message-clip]');const lh=parseFloat(getComputedStyle(clip).lineHeight);return Math.abs(clip.getBoundingClientRect().height-6*lh)<2})()", bubble))),
  ev(sprintf("(()=>{const b=%s;const c=b?.querySelector('[data-slot=aui_user-message-clip]');return c?c.getBoundingClientRect().height+'/'+getComputedStyle(c).lineHeight:'none'})()", bubble)))
chk("full text stays in the DOM while collapsed", isTRUE(ev(sprintf("(%s)?.textContent.includes('LONGPROMPT_END')", bubble))))
h0 <- ev(sprintf("(%s).getBoundingClientRect().height", bubble))
p <- ev(sprintf("(()=>{const r=(%s).getBoundingClientRect();return {x:r.left+r.width/2,y:r.top+r.height/2}})()", bubble))
b$Input$dispatchMouseEvent(type = "mouseMoved", x = p$x, y = p$y); Sys.sleep(0.5)
h1 <- ev(sprintf("(%s).getBoundingClientRect().height", bubble))
chk("hovering the bubble does not change its height", abs(h1 - h0) < 0.5, sprintf("%.1f -> %.1f", h0, h1))
ev(sprintf("(%s).querySelector('[data-slot=aui_user-message-toggle]').click()", bubble)); Sys.sleep(0.4)
chk("Show more expands the bubble", isTRUE(ev(sprintf("(()=>{const b=%s;return b.dataset.collapsed==='false'&&b.getBoundingClientRect().height>%f+20&&b.querySelector('[data-slot=aui_user-message-toggle]').innerText==='Show less'})()", bubble, h0))))
ev(sprintf("(%s).querySelector('[data-slot=aui_user-message-toggle]').click()", bubble)); Sys.sleep(0.4)
chk("Show less collapses it again", isTRUE(ev(sprintf("(%s).dataset.collapsed==='true'", bubble))))
shot("02-bubble")

stage <- "history"
ev("(()=>{const row=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].find(e=>e.innerText.includes('Long History'));const t=row?.querySelector('[data-slot=aui_thread-list-item-trigger]')||row;t?.click();return !!t})()")
chk("200-row history loaded", waitf("document.querySelector('[data-slot=aui_virtualized-messages]')?.dataset.messageCount==='200'", 25))
Sys.sleep(1.5)
chk("conversation switch resets expansion (history bubbles collapsed)", isTRUE(ev(
  "(()=>{const bs=[...document.querySelectorAll('[data-slot=aui_user-message-collapsible]')];return bs.length>0&&bs.every(b=>b.dataset.collapsed==='true')})()")))
# Wheel up through the history while the pointer crosses rows (hover footers, collapsed
# bubbles). A content reversal = the anchor row moves up while the wheel scrolls up.
probe <- "(()=>{const vp=document.querySelector('[data-slot=aui_thread-viewport]');const vr=vp.getBoundingClientRect();const mid=vr.top+vr.height/2;let best=null;for(const r of document.querySelectorAll('[data-slot=aui_message-slot]')){const rr=r.getBoundingClientRect();if(rr.top<=mid&&rr.bottom>=mid){best={id:r.dataset.messageId,top:rr.top};break}}return {best,scrollTop:vp.scrollTop,cx:vr.left+vr.width/2,cy:mid}})()"
reversals <- 0; worst <- 0; steps <- 0
start <- ev(probe)
for (k in seq_len(40L)) {
  before <- ev(probe)
  y <- before$cy + ((k %% 5L) - 2L) * 60
  b$Input$dispatchMouseEvent(type = "mouseMoved", x = before$cx, y = y)
  b$Input$dispatchMouseEvent(type = "mouseWheel", x = before$cx, y = y, deltaX = 0, deltaY = -240)
  Sys.sleep(0.25)
  after <- ev(sprintf("(()=>{const r=document.querySelector('[data-message-id=%s]');return r?r.getBoundingClientRect().top:null})()",
                      toJSON(before$best$id %||% "", auto_unbox = TRUE)))
  if (is.null(before$best) || is.null(after)) next
  steps <- steps + 1
  d <- after - before$best$top
  if (d < -1) { reversals <- reversals + 1; worst <- min(worst, d) }
}
end <- ev(probe)
chk("wheel actually scrolled up", end$scrollTop < start$scrollTop - 2000, sprintf("%.0f -> %.0f", start$scrollTop, end$scrollTop))
chk("wheel-scroll content reversals = 0", reversals == 0 && steps >= 30, sprintf("reversals=%d worst=%.1fpx steps=%d", reversals, worst, steps))
shot("03-history")

stage <- "end"
chk("no console errors or exceptions", length(errs) == 0, paste(head(errs, 3), collapse = " | "))
chk("no window error events", length(window_errors()) == 0)
cat(sprintf("\n%d failure(s)\n", length(fail)))
if (length(fail)) quit(status = 1)

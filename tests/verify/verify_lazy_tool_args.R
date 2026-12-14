#!/usr/bin/env Rscript
# Gate for OPT-005 (Plan 179): large tool arguments and html results travel as lazy
# descriptors (history + live), fetch only when near the viewport, and render
# completely once fetched. No AI backend is contacted.
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x
project <- aui_source_root()
setwd(project)
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
source("tests/verify/window_error_capture.R")
home_library <- Sys.getenv("AUI_VERIFY_LIB", .libPaths()[1])
port <- 9745L
out_path <- "/tmp/aui-lazy-args.out"; err_path <- "/tmp/aui-lazy-args.err"
unlink(c(out_path, err_path))
failures <- character()
chk <- function(name, cond, detail = "") {
  ok <- isTRUE(cond)
  cat(sprintf("[%s] %-66s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) failures <<- c(failures, name)
  invisible(ok)
}

app <- callr::r_bg(function(project, port, home_library) {
  .libPaths(c(home_library, .libPaths()))
  setwd(project); suppressPackageStartupMessages(library(shiny))
  shiny::runApp("tests/verify/lazy_tool_args_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(project = project, port = port, home_library = home_library),
stdout = out_path, stderr = err_path)
on.exit(try(app$kill(), silent = TRUE), add = TRUE)
for (i in 1:160) {
  if (!app$is_alive()) break
  if (file.exists(err_path) && any(grepl("Listening on", readLines(err_path, warn = FALSE)))) break
  Sys.sleep(0.25)
}
if (!app$is_alive()) { cat(tail(readLines(err_path, warn = FALSE), 30), sep = "\n"); stop("fixture failed to start") }
chk("fixture uses the installed HOME package",
    any(grepl(paste0("installed=", home_library), readLines(out_path, warn = FALSE), fixed = TRUE)))

chromote::set_chrome_args(unique(c(chromote::default_chrome_args(),
                                   "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
browser <- ChromoteSession$new(width = 1100, height = 900)
on.exit({
  try(browser$close(), silent = TRUE)
  try(browser$parent$get_browser()$get_process()$kill(), silent = TRUE)
}, add = TRUE)
console_errors <- character()
browser$Runtime$enable()
browser$Runtime$consoleAPICalled(callback_ = function(m) if (identical(m$type, "error"))
  console_errors <<- c(console_errors, paste(vapply(m$args, function(a) as.character(a$value %||% a$description %||% ""), ""), collapse = " ")))
browser$Runtime$exceptionThrown(callback_ = function(m) console_errors <<- c(console_errors, m$exceptionDetails$text %||% "exception"))
window_errors <- capture_browser_window_errors(browser)
frames <- list()
browser$Network$enable()
browser$Network$webSocketFrameReceived(callback_ = function(m) {
  payload <- m$response$payloadData %||% ""
  type <- regmatches(payload, regexpr(":[a-z-]+\\\"", substr(payload, 1, 200)))
  frames[[length(frames) + 1L]] <<- list(bytes = nchar(payload, type = "bytes"),
                                         type = if (length(type)) gsub("[:\\\"]", "", type) else "",
                                         delta = grepl("tool-call-delta", payload, fixed = TRUE))
})
# Lazy chunk responses are bounded separately (<= 256 KiB text each); every other
# message (history page, tool-call, tool-result) must stay small.
max_frame <- function(since, types = NULL) {
  keep <- frames[seq_along(frames) > since]
  if (!is.null(types)) keep <- Filter(function(f) f$type %in% types, keep)
  sizes <- vapply(keep, function(f) f$bytes, numeric(1))
  if (length(sizes)) max(sizes) else 0
}
pump <- function(seconds) {
  deadline <- Sys.time() + seconds
  while (Sys.time() < deadline) { browser$Runtime$evaluate("1"); Sys.sleep(0.1) }
}

value <- function(js, timeout = 60) {
  r <- browser$Runtime$evaluate(js, returnByValue = TRUE, awaitPromise = TRUE, timeout_ = timeout)
  if (!is.null(r$exceptionDetails)) stop(r$exceptionDetails$text)
  r$result$value
}
wait_for <- function(js, t = 20) {
  deadline <- Sys.time() + t
  repeat {
    if (isTRUE(tryCatch(value(js), error = function(e) FALSE))) return(TRUE)
    if (Sys.time() >= deadline) return(FALSE)
    Sys.sleep(0.1)
  }
}
click_point <- function(js) {
  pt <- value(js)
  if (is.null(pt)) return(FALSE)
  pt <- fromJSON(pt)
  browser$Input$dispatchMouseEvent(type = "mousePressed", x = pt$x, y = pt$y, button = "left", clickCount = 1L)
  browser$Input$dispatchMouseEvent(type = "mouseReleased", x = pt$x, y = pt$y, button = "left", clickCount = 1L)
  TRUE
}
requests_js <- "JSON.stringify(window.__lazyRequests||[])"
requested <- function(id) any(grepl(id, fromJSON(value(requests_js)), fixed = TRUE))

invisible(browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port), timeout_ = 120))
invisible(browser$Page$loadEventFired(timeout_ = 120))
chk("widget mounted", wait_for("!!document.querySelector('.aui-root') && !!window.Shiny && !!window.Shiny.setInputValue", 30))
value("(()=>{window.__lazyRequests=[];const o=Shiny.setInputValue.bind(Shiny);Shiny.setInputValue=(n,v,opt)=>{if(/_tool_result_chunk$/.test(n))window.__lazyRequests.push(String(v&&v.toolCallId));return o(n,v,opt)};return true})()")
chk("history session listed", wait_for("Array.from(document.querySelectorAll('[data-slot=aui_thread-list-item]')).some(x=>(x.innerText||'').includes('Lazy args history'))", 30))

# 1. History page ------------------------------------------------------------------------
frames_before <- length(frames)
chk("opened lazy history", click_point("(()=>{const e=Array.from(document.querySelectorAll('[data-slot=aui_thread-list-item]')).find(x=>(x.innerText||'').includes('Lazy args history'));if(!e)return null;const r=e.getBoundingClientRect();return JSON.stringify({x:r.left+20,y:r.top+r.height/2})})()"))
chk("history rendered", wait_for("(document.body.innerText||'').includes('LAZY_HISTORY_DONE')", 60))
pump(1.5)
history_max <- max_frame(frames_before, "load-thread")
chk("history page frame < 256 KiB (was 5.5 MB: 1.6 MB Write + 0.8 MB Edit + 0.57 MB html)",
    history_max > 0 && history_max < 256 * 1024, sprintf("load-thread frame %d bytes", as.integer(history_max)))
chk("non-chunk frames stay < 256 KiB while cards load",
    max_frame(frames_before, setdiff(unique(vapply(frames, function(f) f$type, "")), "tool-result-chunk")) < 256 * 1024)
chk("visible Write card fetched its full arguments", wait_for("(window.__lazyRequests||[]).includes('write-big::args')", 20))
chk("Write card renders full arguments progressively (20,000 lines)",
    wait_for("document.querySelector('[data-arg-view=code] [data-progressive-total]')?.dataset.progressiveTotal==='20000'", 30))
chk("off-screen Edit args were not fetched", !requested("edit-big::args"))
chk("off-screen html result was not fetched", !requested("html-big::full"))
chk("off-screen Edit shows a loading note, not a truncated diff",
    isTRUE(value("!!document.querySelector('[data-lazy-args=loading]') && !document.querySelector('[data-arg-view=diff]')")))

# Scroll to the earlier turn: Edit + html load.
value("(async()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');v.style.scrollBehavior='auto';v.scrollTop=0;await new Promise(r=>setTimeout(r,200));return true})()")
chk("Edit args fetched after scrolling into view", wait_for("(window.__lazyRequests||[]).includes('edit-big::args')", 20))
chk("Edit diff renders with real start line 101",
    wait_for("(document.querySelector('[data-arg-view=diff] [data-slot=diff-viewer-line-number]')?.textContent||'').trim()==='101'", 30))
value("(()=>{const b=document.querySelector('[data-arg-view=diff] [data-progressive-placeholder] button');if(b)b.click();return true})()")
chk("Edit diff complete after Show all (5,100 lines, last number 5100)",
    wait_for("(()=>{const n=Array.from(document.querySelectorAll('[data-arg-view=diff] [data-slot=diff-viewer-line-number]')).map(e=>(e.textContent||'').trim());return n.length===5100&&n.includes('5100')})()", 30))
chk("html result fetched after scrolling into view", wait_for("(window.__lazyRequests||[]).includes('html-big::full')", 20))
chk("html result renders complete in the sandbox iframe",
    wait_for("(()=>{const f=document.querySelector('iframe.aui-html-sandbox');return !!f && (f.getAttribute('srcdoc')||'').includes('BIG_HTML_END') && f.getAttribute('sandbox')===''})()", 30))

# 2. Live path -------------------------------------------------------------------------------
chk("new thread", click_point("(()=>{const b=Array.from(document.querySelectorAll('button')).find(x=>/new (thread|chat)/i.test(x.getAttribute('aria-label')||x.innerText||''));if(!b)return null;const r=b.getBoundingClientRect();return JSON.stringify({x:r.left+r.width/2,y:r.top+r.height/2})})()"))
Sys.sleep(0.8)
click_point("(()=>{const e=document.querySelector('.aui-lexical-input[contenteditable=true]');const r=e.getBoundingClientRect();return JSON.stringify({x:r.left+20,y:r.top+r.height/2})})()")
Sys.sleep(0.3)
browser$Input$insertText(text = "go live")
Sys.sleep(0.2)
frames_before <- length(frames)
browser$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
browser$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
chk("live turn completes", wait_for("(document.body.innerText||'').includes('LAZY_LIVE_DONE')", 60))
pump(1.5)
live_frames <- frames[seq_along(frames) > frames_before]
delta_frames <- sum(vapply(live_frames, function(f) isTRUE(f$delta), logical(1)))
live_types <- c("tool-call", "tool-call-delta", "tool-call-start", "tool-result", "chunk", "done")
chk("live tool-call/tool-result/delta frames < 256 KiB (args 1.6 MB, html 0.57 MB)",
    max_frame(frames_before, live_types) > 0 && max_frame(frames_before, live_types) < 256 * 1024,
    sprintf("max frame %d bytes", as.integer(max_frame(frames_before, live_types))))
chk("live input_json_delta forwarding is capped (<= 12 of ~200 deltas)", delta_frames >= 1 && delta_frames <= 12,
    sprintf("%d delta frames", delta_frames))
chk("live Write fetched and renders all 20,000 lines progressively",
    wait_for("(window.__lazyRequests||[]).includes('live-write::args') && document.querySelector('[data-arg-view=code] [data-progressive-total]')?.dataset.progressiveTotal==='20000'", 30))
chk("live html result renders complete",
    wait_for("Array.from(document.querySelectorAll('iframe.aui-html-sandbox')).some(f=>(f.getAttribute('srcdoc')||'').includes('BIG_HTML_END'))", 30))

chk("no console errors", length(console_errors) == 0, paste(head(console_errors, 3), collapse = " | "))
chk("no window errors", length(window_errors()) == 0)
if (length(failures)) stop("verification failed: ", paste(failures, collapse = ", "))
cat("LAZY_TOOL_ARGS_VERIFY_DONE\n")

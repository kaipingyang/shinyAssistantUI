#!/usr/bin/env Rscript
# Gate for OPT-006 (Plan 180): sandboxed HTML results mount iframes only near the
# viewport, keep equal-height placeholders, and stay sandboxed. No AI backend.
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
port <- 9749L
out_path <- "/tmp/aui-html-lazy.out"; err_path <- "/tmp/aui-html-lazy.err"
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
  shiny::runApp("tests/verify/progressive_tool_render_app.R", host = "127.0.0.1", port = port,
                launch.browser = FALSE)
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
stats_js <- "(()=>{const h=innerHeight;const f=Array.from(document.querySelectorAll('iframe.aui-html-sandbox'));
  const off=f.filter(x=>{const r=x.getBoundingClientRect();return r.bottom< -650 || r.top>h+650}).length;
  const slots=Array.from(document.querySelectorAll('[data-html-frame-slot]'));
  const vr=document.querySelector('[data-slot=aui_thread-viewport]').getBoundingClientRect();
  const visible=f.filter(x=>{const r=x.getBoundingClientRect();return r.bottom>vr.top&&r.top<vr.bottom}).length;
  return JSON.stringify({iframes:f.length,offscreen:off,slots:slots.length,visible,
    slotHeights:[...new Set(slots.map(s=>Math.round(s.getBoundingClientRect().height)))],
    lazy:f.every(x=>x.getAttribute('loading')==='lazy'),sandboxed:f.every(x=>x.getAttribute('sandbox')===''),
    first:slots[0]?.dataset.htmlFrameMounted,last:slots[slots.length-1]?.dataset.htmlFrameMounted,
    scrollHeight:document.querySelector('[data-slot=aui_thread-viewport]').scrollHeight})})()"
stats <- function() fromJSON(value(stats_js))
settle <- function() value("new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(()=>setTimeout(()=>r(true),150))))")

invisible(browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port), timeout_ = 120))
invisible(browser$Page$loadEventFired(timeout_ = 120))
chk("widget mounted", wait_for("!!document.querySelector('.aui-root')", 30))
chk("history listed", wait_for("Array.from(document.querySelectorAll('[data-slot=aui_thread-list-item]')).some(x=>(x.innerText||'').includes('Many HTML results history'))", 30))
pt <- fromJSON(value("(()=>{const e=Array.from(document.querySelectorAll('[data-slot=aui_thread-list-item]')).find(x=>(x.innerText||'').includes('Many HTML results history'));const r=e.getBoundingClientRect();return JSON.stringify({x:r.left+20,y:r.top+r.height/2})})()"))
browser$Input$dispatchMouseEvent(type = "mousePressed", x = pt$x, y = pt$y, button = "left", clickCount = 1L)
browser$Input$dispatchMouseEvent(type = "mouseReleased", x = pt$x, y = pt$y, button = "left", clickCount = 1L)
chk("50 HTML results restored", wait_for("(document.body.innerText||'').includes('MANY_HTML_DONE') && document.querySelectorAll('[data-html-frame-slot]').length===50", 30))
settle(); Sys.sleep(0.5)
s0 <- stats()
chk("off-screen iframes: 0 (50 default-expanded HTML results)", s0$offscreen == 0, sprintf("offscreen=%d", s0$offscreen))
chk("only near-viewport iframes mounted (1..49 of 50)", s0$iframes >= 1 && s0$iframes < 50, sprintf("iframes=%d", s0$iframes))
chk("every slot keeps the 160px result height", identical(as.integer(s0$slotHeights), 160L), paste(s0$slotHeights, collapse = ","))
chk("mounted iframes are loading=lazy and sandbox=''", isTRUE(s0$lazy) && isTRUE(s0$sandboxed))
chk("bottom slot mounted, top slot not (thread opens at the latest turn)",
    identical(s0$last, "true") && identical(s0$first, "false"), paste(s0$first, s0$last))

value("(()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');v.style.scrollBehavior='auto';v.scrollTop=0;return true})()")
settle(); Sys.sleep(0.5); settle()
s1 <- stats()
chk("after scrolling to the top: top mounted, bottom unmounted",
    identical(s1$first, "true") && identical(s1$last, "false"), paste(s1$first, s1$last))
chk("600px margin pre-mounts iframes just outside the chat viewport", s1$iframes > s1$visible,
    sprintf("mounted=%d visible=%d", s1$iframes, s1$visible))
chk("after scrolling to the top: off-screen iframes still 0", s1$offscreen == 0, sprintf("offscreen=%d iframes=%d", s1$offscreen, s1$iframes))
chk("thread height unchanged by mount/unmount (no jump)", abs(s1$scrollHeight - s0$scrollHeight) <= 2,
    sprintf("%d -> %d", as.integer(s0$scrollHeight), as.integer(s1$scrollHeight)))
# Walk down through all results; at no step does an off-screen iframe stay mounted.
walk <- value("(async()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');const out=[];
  for(let y=0;y<=v.scrollHeight;y+=450){v.scrollTop=y;await new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(()=>setTimeout(r,60))));
    const h=innerHeight;const f=Array.from(document.querySelectorAll('iframe.aui-html-sandbox'));
    out.push(f.filter(x=>{const r=x.getBoundingClientRect();return r.bottom< -650 || r.top>h+650}).length);}
  return JSON.stringify(out)})()", timeout = 120)
walk <- fromJSON(walk)
chk("scrolling through: off-screen iframes 0 at every step", all(walk == 0), paste(walk, collapse = ","))
chk("iframe content renders when mounted",
    isTRUE(value("Array.from(document.querySelectorAll('iframe.aui-html-sandbox')).some(f=>(f.getAttribute('srcdoc')||'').includes('Report 050'))")))

chk("no console errors", length(console_errors) == 0, paste(head(console_errors, 3), collapse = " | "))
chk("no window errors", length(window_errors()) == 0)
if (length(failures)) stop("verification failed: ", paste(failures, collapse = ", "))
cat("HTML_LAZY_MOUNT_VERIFY_DONE\n")

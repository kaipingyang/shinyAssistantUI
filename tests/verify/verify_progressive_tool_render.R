#!/usr/bin/env Rscript
# Gate for OPT-004 (Plan 178): large Write/Edit cards stay expanded but render
# progressively; true diff line numbers, inner scroll retention, full content
# after scrolling, no console/window errors. No AI backend is contacted.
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
port <- 9743L
out_path <- "/tmp/aui-progressive.out"; err_path <- "/tmp/aui-progressive.err"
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
q <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
open_thread <- function(title, marker) {
  pt <- value(sprintf(
    "(()=>{const e=Array.from(document.querySelectorAll('[data-slot=aui_thread-list-item]')).find(x=>(x.innerText||'').includes(%s));if(!e)return null;const r=e.getBoundingClientRect();return JSON.stringify({x:r.left+20,y:r.top+r.height/2})})()",
    q(title)))
  if (is.null(pt)) return(NA_real_)
  pt <- fromJSON(pt)
  t0 <- Sys.time()
  browser$Input$dispatchMouseEvent(type = "mousePressed", x = pt$x, y = pt$y, button = "left", clickCount = 1L, timeout_ = 120)
  browser$Input$dispatchMouseEvent(type = "mouseReleased", x = pt$x, y = pt$y, button = "left", clickCount = 1L, timeout_ = 120)
  if (!wait_for(sprintf("(document.body.innerText||'').includes(%s)", q(marker)), 90)) return(NA_real_)
  as.numeric(difftime(Sys.time(), t0, units = "secs"))
}
rendered_lines_js <- "Array.from(document.querySelectorAll('[data-arg-view] [data-progressive-chunk]')).reduce((s,c)=>s+Number(c.dataset.progressiveLines||0),0)"
placeholders_js <- "document.querySelectorAll('[data-arg-view] [data-progressive-placeholder]').length"
viewport_js <- "document.querySelector('[data-slot=aui_thread-viewport]')"

invisible(browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port), timeout_ = 120))
invisible(browser$Page$loadEventFired(timeout_ = 120))
chk("widget mounted", wait_for("!!document.querySelector('.aui-root')", 30))
chk("history sessions listed", wait_for("document.querySelectorAll('[data-slot=aui_thread-list-item]').length>=4", 30))

# 0. Live 5,000-line Write through the composer ----------------------------------------
pt <- fromJSON(value("(()=>{const e=document.querySelector('.aui-lexical-input[contenteditable=true]');const r=e.getBoundingClientRect();return JSON.stringify({x:r.left+20,y:r.top+r.height/2})})()"))
browser$Input$dispatchMouseEvent(type = "mousePressed", x = pt$x, y = pt$y, button = "left", clickCount = 1L)
browser$Input$dispatchMouseEvent(type = "mouseReleased", x = pt$x, y = pt$y, button = "left", clickCount = 1L)
Sys.sleep(0.3)
browser$Input$insertText(text = "live-write please")
Sys.sleep(0.2)
t0 <- Sys.time()
browser$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
browser$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
chk("live 5,000-line Write turn completes", wait_for("(document.body.innerText||'').includes('LIVE_WRITE_DONE')", 60),
    sprintf("%.2fs", as.numeric(difftime(Sys.time(), t0, units = "secs"))))
chk("live Write card is expanded with its file body",
    wait_for("(document.querySelector('[data-arg-view=code]')?.textContent||'').includes('value_00001 <-')", 20))
# OPT-005: a 400 KB Write arrives as a preview + lazy args; wait for the full fetch.
chk("live Write card renders progressively or fully, never truncated",
    wait_for(sprintf("(()=>{const n=%s,p=%s;const c=document.querySelector('[data-arg-view=code]');const full=(c.textContent||'').includes('value_05000 <-');return !document.querySelector('[data-lazy-args]') && (full || (n>0 && p>0))})()",
                     rendered_lines_js, placeholders_js), 30))

# 1. 5,000-line Write (.R) in history ------------------------------------------------
secs <- open_thread("Big R write history", "BIG_WRITE_DONE")
chk("5,000-line Write history opens quickly (baseline 44.6 s)", !is.na(secs) && secs < 8, sprintf("%.2fs", secs))
Sys.sleep(1)
initial <- value(rendered_lines_js)
chk("Write card stays default-expanded",
    isTRUE(value("document.querySelector('.aui-shiny-tool [data-slot=tool-fallback-trigger]')?.getAttribute('aria-expanded')==='true' && !!document.querySelector('[data-arg-view=code]')")))
chk("Write renders <= 600 of 5,000 lines initially", initial > 0 && initial <= 600, sprintf("%d lines", initial))
chk("Write placeholders keep the full card height",
    isTRUE(value("(()=>{const c=document.querySelector('[data-arg-view=code]');return c.getBoundingClientRect().height>5000*14})()")),
    value("Math.round(document.querySelector('[data-arg-view=code]').getBoundingClientRect().height)"))
chk("progressive total is 5,000", identical(value("document.querySelector('[data-arg-view=code] [data-progressive-total]')?.dataset.progressiveTotal"), "5000"))
# Scroll the thread through the whole card: every chunk renders as it comes into view.
value(sprintf("(async()=>{const v=%s;v.style.scrollBehavior='auto';const c=document.querySelector('[data-arg-view=code]');
  const top=c.getBoundingClientRect().top-v.getBoundingClientRect().top+v.scrollTop;
  for(let y=top-200;y<top+c.offsetHeight;y+=600){v.scrollTop=y;await new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)));await new Promise(r=>setTimeout(r,30));}
  return true})()", viewport_js), timeout = 240)
chk("all 5,000 Write lines rendered after scrolling through the card",
    wait_for(sprintf("%s===5000 && %s===0", rendered_lines_js, placeholders_js), 30),
    sprintf("%s lines, %s placeholders", value(rendered_lines_js), value(placeholders_js)))
chk("Write text is byte-complete (first, middle and last lines present)",
    isTRUE(value("(()=>{const t=document.querySelector('[data-arg-view=code]').textContent;return t.includes('value_00001 <-')&&t.includes('value_02500 <-')&&t.includes('value_05000 <-')})()")))

# 2. 5,000-line Edit diff with real line numbers --------------------------------------
secs <- open_thread("Big edit history", "BIG_EDIT_DONE")
chk("5,000-line Edit history opens", !is.na(secs) && secs < 8, sprintf("%.2fs", secs))
Sys.sleep(0.5)
diff_lines_js <- "document.querySelectorAll('[data-arg-view=diff] [data-slot=diff-viewer-line]').length"
numbers_js <- "Array.from(document.querySelectorAll('[data-arg-view=diff] [data-slot=diff-viewer-line-number]')).map(e=>(e.textContent||'').trim())"
chk("Edit renders <= 400 diff lines initially", value(diff_lines_js) <= 400 && value(diff_lines_js) > 0,
    sprintf("%d lines", value(diff_lines_js)))
chk("Edit first gutter number is the real start line 101", identical(value(paste0(numbers_js, "[0]")), "101"))
value("(async()=>{const r=document.querySelector('[data-arg-view=diff]');for(let y=0;y<=r.scrollHeight;y+=300){r.scrollTop=y;await new Promise(f=>requestAnimationFrame(()=>requestAnimationFrame(f)));}r.scrollTop=r.scrollHeight;return true})()", timeout = 240)
chk("all 5,100 diff lines rendered after scrolling the inner region",
    wait_for(paste0(diff_lines_js, "===5100"), 30), sprintf("%d lines", value(diff_lines_js)))
chk("diff gutter keeps real numbers through the end (5100)",
    isTRUE(value(sprintf("(()=>{const n=%s;return n.includes('5100')&&n.includes('2600')&&!n.includes('5101')})()", numbers_js))))
# Inner scroll retention: leave and return; the saved position is restored exactly.
value("(()=>{const r=document.querySelector('[data-arg-view=diff]');r.scrollTop=Math.round(r.scrollHeight*0.4);r.dispatchEvent(new Event('scroll',{bubbles:true}));return true})()")
Sys.sleep(0.3)
saved_top <- value("document.querySelector('[data-arg-view=diff]').scrollTop")
open_thread("Big markdown write history", "BIG_MD_DONE")
Sys.sleep(0.5)
secs <- open_thread("Big edit history", "BIG_EDIT_DONE")
Sys.sleep(1)
restored_top <- value("document.querySelector('[data-arg-view=diff]')?.scrollTop ?? -1")
chk("Edit inner scroll position restored after switching threads",
    abs(restored_top - saved_top) <= 2, sprintf("saved=%s restored=%s", saved_top, restored_top))
chk("restored card renders fully (no placeholders under a saved position)",
    value(diff_lines_js) == 5100, sprintf("%d lines", value(diff_lines_js)))

# 3. 5,000-paragraph Markdown Write ----------------------------------------------------
open_thread("Big markdown write history", "BIG_MD_DONE")
Sys.sleep(0.5)
chk("Markdown preview renders the beginning",
    isTRUE(value("(document.querySelector('[data-markdown-preview]')?.textContent||'').includes('Paragraph 00001')")))
chk("Markdown preview defers the end",
    !isTRUE(value("(document.querySelector('[data-markdown-preview]')?.textContent||'').includes('Paragraph 05000')")))
value("(async()=>{const r=document.querySelector('[data-markdown-preview]');for(let y=0;y<=r.scrollHeight;y+=300){r.scrollTop=y;await new Promise(f=>requestAnimationFrame(()=>requestAnimationFrame(f)));}return true})()", timeout = 240)
chk("Markdown preview renders the end after scrolling",
    wait_for("(document.querySelector('[data-markdown-preview]')?.textContent||'').includes('Paragraph 05000')", 30))

# 4. Show all ---------------------------------------------------------------------------
open_thread("Big R write history", "BIG_WRITE_DONE")
Sys.sleep(0.5)
chk("remembered Write expansion survives thread switches", value(rendered_lines_js) == 5000,
    sprintf("%d lines", value(rendered_lines_js)))

chk("no console errors", length(console_errors) == 0, paste(head(console_errors, 3), collapse = " | "))
chk("no window errors", length(window_errors()) == 0)
if (length(failures)) stop("verification failed: ", paste(failures, collapse = ", "))
cat("PROGRESSIVE_TOOL_RENDER_VERIFY_DONE\n")

#!/usr/bin/env Rscript
# Plan 190 — approval buttons stay visible (installed package, headless Chromium).
#   s1: text streams in small pieces right before the approval (follow lags)
#   s2: Write approval with 3000 lines (progressive diff / lazy args grow the card)
#   s3: a sibling sub-agent appends running cards after the approval card
#   s4: the reader scrolls up during streaming -> the approval must NOT pull them down
# For s1-s3 the Approve button must be visible within 1.5 s and stay there for 4 s
# (since 0.5.9.9008 it is in the approval dock above the composer).
#   Rscript tests/verify/verify_approval_visibility.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
source("tests/verify/window_error_capture.R")
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x
root <- normalizePath(".")
port <- httpuv::randomPort()
app <- callr::r_bg(function(root, port) {
  setwd(root); suppressMessages(library(shiny))
  shiny::runApp("tests/verify/approval_visibility_app.R", host = "127.0.0.1", port = port,
                launch.browser = FALSE)
}, args = list(root = root, port = port), supervise = TRUE,
stdout = tempfile("av-out-"), stderr = tempfile("av-err-"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit(cleanup(), add = TRUE)
for (i in 1:200) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-62s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
b <- ChromoteSession$new(width = 1000, height = 700)
errs <- character()
b$Runtime$enable()
b$Runtime$consoleAPICalled(callback_ = function(m) if (identical(m$type, "error")) errs <<- c(errs, "console.error"))
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, "exception"))
window_errors <- capture_browser_window_errors(b, stage = function() "approval-visibility")
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.1) }; FALSE }

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30)

send <- function(text) {
  ev("(()=>{const e=document.querySelector('.aui-lexical-input[contenteditable=true]');e.focus();return true})()")
  Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
approve_btn <- "(()=>{const as=[...document.querySelectorAll('.aui-shiny-approval')];const a=as[as.length-1];if(!a)return null;return [...a.querySelectorAll('button')].find(x=>/^Approve/.test(x.innerText.trim()))||null})()"
# 1 = fully visible, 0 = not, -1 = no approval.
# 0.5.9.9008: the Approve button lives in the approval dock above the composer (inside
# the sticky footer); there it must be inside the window and not covered (hit test).
# Outside the dock (no dock) the old rule applies: above the footer, below the header.
visible_js <- paste0("(()=>{const btn=", approve_btn, ";if(!btn)return -1;",
  "if(btn.closest('[data-slot=aui_approval_dock]')){const r=btn.getBoundingClientRect();",
  "if(r.height<1||r.top<-1||r.bottom>innerHeight+1)return 0;",
  "const hit=document.elementFromPoint(r.left+r.width/2,r.top+r.height/2);",
  "return hit&&(hit===btn||btn.contains(hit))?1:0}",
  "const v=document.querySelector('[data-slot=aui_thread-viewport]');",
  "const f=document.querySelector('[data-slot=aui_thread-viewport-footer]');",
  "const vr=v.getBoundingClientRect();const br=btn.getBoundingClientRect();",
  "const bottom=f?Math.min(vr.bottom,f.getBoundingClientRect().top):vr.bottom;",
  # the sticky current-question header covers the top of the viewport
  "const h=document.querySelector('[data-slot=aui_current_question]');",
  "const top=h?Math.max(vr.top,h.getBoundingClientRect().bottom):vr.top;",
  "return (br.top>=top-1&&br.bottom<=bottom+1)?1:0})()")
scroll_top <- "document.querySelector('[data-slot=aui_thread-viewport]').scrollTop"
# The row the reader is looking at: first message row whose bottom is below the
# visible top (under the sticky header). Returns {id, top} or null.
reading_row <- paste0("(()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');",
  "const h=document.querySelector('[data-slot=aui_current_question]');const vr=v.getBoundingClientRect();",
  "const top=h?Math.max(vr.top,h.getBoundingClientRect().bottom):vr.top;",
  "const r=[...document.querySelectorAll('[data-slot=aui_message-slot]')].find(e=>e.getBoundingClientRect().bottom>top+4);",
  "return r?{id:r.getAttribute('data-message-id'),top:Math.round(r.getBoundingClientRect().top)}:null})()")
row_top <- function(id) ev(sprintf("(()=>{const id=%s;const r=[...document.querySelectorAll('[data-message-id]')].find(e=>e.getAttribute('data-message-id')===id);return r?Math.round(r.getBoundingClientRect().top):null})()", jsonlite::toJSON(id, auto_unbox = TRUE)))

run_scenario <- function(name, reader_scrolls_up = FALSE) {
  send(name)
  if (reader_scrolls_up) {
    Sys.sleep(0.4)
    p <- ev("(()=>{const r=document.querySelector('[data-slot=aui_thread-viewport]').getBoundingClientRect();return {x:r.left+r.width/2,y:r.top+r.height/2}})()")
    for (k in 1:3) {
      b$Input$dispatchMouseEvent(type = "mouseWheel", x = p$x, y = p$y, deltaX = 0, deltaY = -300)
      Sys.sleep(0.1)
    }
  }
  appeared <- waitf(sprintf("(%s)>=0", visible_js), 30)
  t0 <- Sys.time()
  top_at_appear <- ev(scroll_top)
  reading <- ev(reading_row)
  samples <- c(); first_visible <- NA_real_
  while (as.numeric(difftime(Sys.time(), t0, units = "secs")) < 5.5) {
    v <- ev(visible_js)
    el <- as.numeric(difftime(Sys.time(), t0, units = "secs"))
    samples <- rbind(samples, c(el, if (is.null(v)) -1 else v))
    if (is.na(first_visible) && identical(v, 1L)) first_visible <- el
    Sys.sleep(0.15)
  }
  top_end <- ev(scroll_top)
  reading_end <- if (is.list(reading)) row_top(reading$id) else NULL
  # Settle the approval like a user: scroll it into view if needed, move the
  # mouse there and click (the pointer then rests over the thread).
  pos <- ev(sprintf("(()=>{const b=%s;if(!b)return null;b.scrollIntoView({block:'nearest',behavior:'instant'});const r=b.getBoundingClientRect();return {x:r.left+r.width/2,y:r.top+r.height/2}})()", approve_btn))
  if (!is.null(pos)) {
    b$Input$dispatchMouseEvent(type = "mouseMoved", x = pos$x, y = pos$y)
    b$Input$dispatchMouseEvent(type = "mousePressed", x = pos$x, y = pos$y, button = "left", clickCount = 1L)
    b$Input$dispatchMouseEvent(type = "mouseReleased", x = pos$x, y = pos$y, button = "left", clickCount = 1L)
  }
  waitf(sprintf("document.body.innerText.includes('[%s] finished.')", name), 20)
  Sys.sleep(0.8)
  after <- samples[samples[, 1] >= 1.5, 2]
  list(appeared = appeared, first_visible = first_visible,
       stays = length(after) > 0 && all(after == 1),
       hidden_samples = sum(after != 1), samples = length(after),
       top_at_appear = top_at_appear, top_end = top_end,
       reading_top = if (is.list(reading)) reading$top else NULL, reading_end = reading_end)
}

rounds <- as.integer(Sys.getenv("AUI_APPROVAL_ROUNDS", "1"))
if (rounds > 1L) {
  cycle <- rep(c("s1", "s5", "s3", "s1", "s2", "s5"), length.out = rounds)
  for (i in seq_along(cycle)) {
    r <- run_scenario(cycle[[i]])
    ok <- !is.na(r$first_visible) && r$first_visible <= 1.5 && r$stays
    chk(sprintf("round %02d (%s): Approve visible and stays", i, cycle[[i]]), ok,
        sprintf("(first %s s, hidden %d/%d)", format(r$first_visible, digits = 2), r$hidden_samples, r$samples))
  }
  if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
  cat("APPROVAL_VISIBILITY_ROUNDS_DONE\n"); quit(status = 0)
}
for (s in c("s1", "s2", "s3")) {
  r <- run_scenario(s)
  chk(sprintf("%s: approval appears", s), r$appeared)
  chk(sprintf("%s: Approve visible within 1.5 s", s), !is.na(r$first_visible) && r$first_visible <= 1.5,
      sprintf("(first visible at %s s)", format(r$first_visible, digits = 2)))
  chk(sprintf("%s: Approve stays visible for 4 s", s), r$stays,
      sprintf("(hidden in %d of %d samples)", r$hidden_samples, r$samples))
}
for (s in c("s5", "s6")) {
  if (identical(s, "s6")) {   # RStudio Viewer-like short pane
    b$Emulation$setDeviceMetricsOverride(width = 700, height = 460, deviceScaleFactor = 1, mobile = FALSE)
    Sys.sleep(0.5)
  }
  r <- run_scenario(s)
  chk(sprintf("%s: approval appears (card streamed first, approval later)", s), r$appeared)
  chk(sprintf("%s: Approve visible within 1.5 s", s), !is.na(r$first_visible) && r$first_visible <= 1.5,
      sprintf("(first visible at %s s)", format(r$first_visible, digits = 2)))
  chk(sprintf("%s: Approve stays visible for 4 s", s), r$stays,
      sprintf("(hidden in %d of %d samples)", r$hidden_samples, r$samples))
}
b$Emulation$setDeviceMetricsOverride(width = 1000, height = 700, deviceScaleFactor = 1, mobile = FALSE)
Sys.sleep(0.5)
r <- run_scenario("s4", reader_scrolls_up = TRUE)
# What the reader sees must not move: scrollTop alone can change when content is
# inserted above (e.g. the sticky question header appears) and the anchor keeps the
# text in place, so the check follows the row the reader was looking at.
chk("s4: reader who scrolled up is not pulled down",
    is.numeric(r$reading_top) && is.numeric(r$reading_end) && abs(r$reading_end - r$reading_top) <= 4,
    sprintf("(reading row top %s -> %s; scrollTop %s -> %s)", format(r$reading_top), format(r$reading_end),
            format(r$top_at_appear), format(r$top_end)))
all_errs <- c(errs, vapply(window_errors(), function(e) e$message %||% "", ""))
chk("0 console / window errors", length(all_errs) == 0L, paste(head(all_errs, 3), collapse = ","))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("APPROVAL_VISIBILITY_DONE\n")

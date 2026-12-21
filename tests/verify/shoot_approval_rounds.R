#!/usr/bin/env Rscript
# Screenshots of approval visibility over many turns in one conversation
# (headless Chromium, installed package). Not a gate: it saves pictures to look at.
#   AUI_SHOT_DIR=~/pwb_runs/approval-shots AUI_ROUNDS=12 Rscript tests/verify/shoot_approval_rounds.R
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
out <- path.expand(Sys.getenv("AUI_SHOT_DIR", "~/pwb_runs/approval-shots"))
dir.create(out, recursive = TRUE, showWarnings = FALSE)
rounds <- as.integer(Sys.getenv("AUI_ROUNDS", "12"))
width <- as.integer(Sys.getenv("AUI_SHOT_WIDTH", "900")); height <- as.integer(Sys.getenv("AUI_SHOT_HEIGHT", "560"))
root <- normalizePath("."); port <- httpuv::randomPort()
app <- callr::r_bg(function(root, port) {
  setwd(root); suppressMessages(library(shiny))
  shiny::runApp("tests/verify/approval_visibility_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, port = port), supervise = TRUE, stdout = tempfile(), stderr = tempfile())
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit(cleanup(), add = TRUE)
for (i in 1:200) { if (tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }
b <- ChromoteSession$new(width = width, height = height)
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.1) }; FALSE }
shot <- function(name) {
  s <- b$Page$captureScreenshot(format = "png")
  writeBin(jsonlite::base64_dec(s$data), file.path(out, paste0(name, ".png")))
}
mouse_click <- function(x, y) {
  b$Input$dispatchMouseEvent(type = "mouseMoved", x = x, y = y)
  b$Input$dispatchMouseEvent(type = "mousePressed", x = x, y = y, button = "left", clickCount = 1L)
  b$Input$dispatchMouseEvent(type = "mouseReleased", x = x, y = y, button = "left", clickCount = 1L)
}
b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30)
approve_btn <- "(()=>{const as=[...document.querySelectorAll('.aui-shiny-approval')];const a=as[as.length-1];if(!a)return null;return [...a.querySelectorAll('button')].find(x=>/^Approve/.test(x.innerText.trim()))||null})()"
state_js <- paste0("(()=>{const btn=", approve_btn, ";const v=document.querySelector('[data-slot=aui_thread-viewport]');",
  "const f=document.querySelector('[data-slot=aui_thread-viewport-footer]');if(!btn)return 'none';",
  "const vr=v.getBoundingClientRect(),br=btn.getBoundingClientRect(),fb=f?f.getBoundingClientRect().top:vr.bottom;",
  "const dist=v.scrollHeight-v.clientHeight-v.scrollTop;",
  "return `btnTop=${Math.round(br.top)} btnBottom=${Math.round(br.bottom)} footerTop=${Math.round(fb)} vpBottom=${Math.round(vr.bottom)} distToBottom=${Math.round(dist)} scrollTop=${Math.round(v.scrollTop)}`})()")
cycle <- rep(c("s1", "s5", "s3", "s1", "s2", "s5"), length.out = rounds)
for (i in seq_along(cycle)) {
  s <- cycle[[i]]
  # Type in the composer with a real click (the pointer leaves the thread area).
  p <- ev("(()=>{const r=document.querySelector('.aui-lexical-input[contenteditable=true]').getBoundingClientRect();return {x:r.left+30,y:r.top+r.height/2}})()")
  mouse_click(p$x, p$y); Sys.sleep(0.2)
  b$Input$insertText(text = s); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  waitf(sprintf("(%s)!==null", approve_btn), 40)
  Sys.sleep(0.3); tag <- sprintf("round-%02d-%s", i, s)
  shot(paste0(tag, "-a-0.3s")); st1 <- ev(state_js)
  Sys.sleep(1.2); shot(paste0(tag, "-b-1.5s")); st2 <- ev(state_js)
  cat(sprintf("%s  0.3s: %s\n%s  1.5s: %s\n", tag, st1, strrep(" ", nchar(tag)), st2))
  # The user then clicks Approve where it is (scrolling to it if it is not visible).
  pos <- ev(sprintf("(()=>{const b=%s;if(!b)return null;b.scrollIntoView({block:'nearest',behavior:'instant'});const r=b.getBoundingClientRect();return {x:r.left+r.width/2,y:r.top+r.height/2}})()", approve_btn))
  if (!is.null(pos)) mouse_click(pos$x, pos$y)
  waitf(sprintf("document.body.innerText.includes('[%s] finished.')", s), 30)
  Sys.sleep(0.8)
}
cat("SHOTS_DONE", out, "\n")

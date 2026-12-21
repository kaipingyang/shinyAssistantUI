#!/usr/bin/env Rscript
# 0.5.9.9000 — scrolling up through a long history of collapsed tool runs.
# A synthetic transcript with the shape of a long agentic turn (every tool call its own
# assistant message: long "Bash ×N" runs, image Reads, Write/Edit, thinking-only entries
# that convert to nothing, short texts between runs) is opened through the real
# make_claude_session_loader(). The gate scrolls up with wheel input from the newest
# message to the earliest, clicking "Load older" at the top, and records every animation
# frame: scrollTop, scrollHeight, the largest stretch of the viewport not covered by a
# rendered message row, mounted/placeholder rows, spacer heights, ResizeObserver callbacks.
# Pass: no blank stretch > AUI_SCROLL_BLANK_PX (default 200) for more than one frame,
# the content moves down monotonically under upward wheel input (no jitter), the
# earliest message is reached, Load older works.
# Uses a temporary HOME only (never the user's ~/.claude or ~/.shinyassistantui).
#   AUI_VERIFY_LIB=<temp lib> AUI_SOURCE_ROOT=<tree> Rscript tests/verify/verify_history_scroll_up.R
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
source("tests/verify/browser_nav.R")
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x
root <- normalizePath(".")
lib <- Sys.getenv("AUI_VERIFY_LIB", .libPaths()[[1L]])
expected_version <- unname(read.dcf("DESCRIPTION", fields = "Version")[1L, 1L])
port <- httpuv::randomPort()
blank_limit <- as.numeric(Sys.getenv("AUI_SCROLL_BLANK_PX", "200"))
# Two turns (~200 rows) stay inside the browser's 240-message window, so every older
# page is kept and the earliest message can be reached.
turns <- as.integer(Sys.getenv("AUI_SCROLL_TURNS", "2"))
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)

# ── synthetic transcript ─────────────────────────────────────────────────────
home <- tempfile("aui-scroll-home-", tmpdir = Sys.getenv("AUI_SCROLL_TMP", tempdir()))
project <- file.path(home, "work", "MY_PROJECT")
dir.create(project, recursive = TRUE)
session_id <- "61616161-6161-4616-8616-616161616161"
transcripts <- file.path(home, ".claude", "projects", gsub("[^A-Za-z0-9]", "-", normalizePath(project)))
dir.create(transcripts, recursive = TRUE)
transcript <- file.path(transcripts, paste0(session_id, ".jsonl"))
# One turn, top to bottom: B = Bash, R = Read of a PNG, W = Write, E = Edit, T = text.
pattern <- strsplit(paste0(
  "BBBBBBBBBBBTWBBTWBBBEBBBBBTWBBBTBBBBBBTBRBBBBBBBBBTBBBBBBRBRBBRBBBBTBBBBBBTBT",
  "BBBBBBBBBTBRBTBBBBBBT"), "")[[1L]]
set.seed(20261221)
png_file <- tempfile(fileext = ".png")
grDevices::png(png_file, width = 320, height = 200); graphics::plot(1:10); grDevices::dev.off()
png_b64 <- jsonlite::base64_enc(readBin(png_file, "raw", file.size(png_file)))
filler <- function(n) substr(strrep("lorem ipsum dolor sit amet ", ceiling(n / 27) + 1L), 1L, n)
lines <- character()
parent <- NULL
seq_no <- 0L
add <- function(type, content, ...) {
  seq_no <<- seq_no + 1L
  uuid <- sprintf("e%06d", seq_no)
  lines <<- c(lines, as.character(jsonlite::toJSON(c(list(
    type = type, uuid = uuid, parentUuid = parent, sessionId = session_id, cwd = project,
    timestamp = sprintf("2026-12-15T08:%02d:%02d.000Z", (seq_no %/% 60L) %% 60L, seq_no %% 60L),
    message = c(list(role = type, content = content), list(...)$message_extra)
  ), list(...)[setdiff(names(list(...)), "message_extra")]), auto_unbox = TRUE, null = "null")))
  parent <<- uuid
}
api_id <- function() sprintf("msg_%06d", seq_no)
tool_step <- function(name, n) {
  id <- sprintf("toolu_%06d", seq_no + 1L)
  mid <- list(id = api_id())
  if (stats::runif(1) < 0.5) add("assistant", list(list(type = "thinking", thinking = filler(400), signature = "s")), message_extra = mid)
  input <- switch(name,
    Bash = list(command = filler(sample(150:2000, 1)), description = "Run a step"),
    Read = list(file_path = file.path(project, sprintf("shot_%d.png", n))),
    Write = list(file_path = file.path(project, sprintf("tests/test-%d.R", n)), content = filler(sample(4000:7000, 1))),
    Edit = list(file_path = file.path(project, "R/x.R"), old_string = filler(300), new_string = filler(500)))
  add("assistant", list(list(type = "tool_use", id = id, name = name, input = input)), message_extra = mid)
  result <- if (name == "Read") {
    list(list(type = "image", source = list(type = "base64", media_type = "image/png", data = png_b64)))
  } else filler(if (name == "Bash") sample(c(100:2000, 3000:15000), 1) else 150)
  add("user", list(list(type = "tool_result", tool_use_id = id, content = result, is_error = FALSE)),
      toolUseResult = if (name == "Bash") list(stdout = "ok", stderr = "", interrupted = FALSE, isImage = FALSE)
                      else list(type = if (name == "Read") "image" else "text"))
}
for (t in seq_len(turns)) {
  add("user", sprintf("TURN_%02d question", t))
  for (k in seq_along(pattern)) {
    if (pattern[[k]] == "T") {
      last <- k == length(pattern)
      add("assistant", list(list(type = "text", text = paste(sprintf("TURN_%02d_TEXT_%03d", t, k),
        filler(if (last) 3000 else sample(30:190, 1))))), message_extra = list(id = api_id()))
    } else {
      tool_step(c(B = "Bash", R = "Read", W = "Write", E = "Edit")[[pattern[[k]]]], k)
    }
  }
}
writeLines(lines, transcript, useBytes = TRUE)
cat(sprintf("synthetic transcript: %d entries, %.1f MB, %d turns x %d rows\n",
            length(lines), file.size(transcript) / 1024^2, turns, length(pattern)))
storage <- file.path(home, ".shinyassistantui")

app <- callr::r_bg(function(root, port, lib) {
  .libPaths(c(lib, .libPaths()))
  setwd(root); suppressMessages(library(shiny))
  stopifnot(startsWith(normalizePath(find.package("shinyAssistantUI")), normalizePath(lib)))
  shiny::runApp("tests/verify/history_scroll_up_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, port = port, lib = lib), supervise = TRUE,
env = c(callr::rcmd_safe_env(), HOME = home, SHINYASSISTANTUI_HOME = storage,
        AUI_SCROLL_PROJECT = project, AUI_SCROLL_SESSION = session_id,
        R_LIBS_USER = Sys.getenv("R_LIBS_USER")),
stdout = tempfile("hsu-out-"), stderr = tempfile("hsu-err-"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit({ cleanup(); unlink(home, recursive = TRUE, force = TRUE) }, add = TRUE)
for (i in 1:300) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }
fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-62s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
chk("app started", app$is_alive(), if (!app$is_alive()) paste(tail(readLines(app$get_error_file()), 5), collapse = " | ") else "")
b <- ChromoteSession$new(width = 1100, height = 900)
errs <- character()
invisible(b$Runtime$enable())
pages_seen <- character()
if (nzchar(Sys.getenv("AUI_SCROLL_WS_PROBE"))) {
  invisible(b$Network$enable())
  b$Network$webSocketFrameReceived(callback_ = function(m) {
    d <- m$response$payloadData
    if (grepl("hasMore", d, fixed = TRUE)) pages_seen <<- c(pages_seen, paste(
      regmatches(d, gregexpr('"(hasMore|prepend)":(true|false)', d))[[1]], collapse = " "))
  })
}
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, "exception"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 10) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.1) }; FALSE }
shot <- function(name) if (nzchar(shots)) writeBin(
  jsonlite::base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))

# Count ResizeObserver callbacks (diagnostic only; installed before the app scripts run).
invisible(b$Page$addScriptToEvaluateOnNewDocument(source = paste(
  "(()=>{const RO=window.ResizeObserver;if(!RO)return;window.__roCalls=0;",
  "window.ResizeObserver=class extends RO{constructor(cb){super((e,o)=>{window.__roCalls++;cb(e,o)})}}})()")))
invisible(aui_navigate(b, sprintf("http://127.0.0.1:%d/", port)))
invisible(waitf("document.querySelectorAll('[data-slot=aui_thread-list-item]').length>=1", 30))

# Per-frame recorder: largest stretch of the viewport covered by no rendered message
# row (spacers and placeholders are blank; other viewport children count as covered).
recorder <- "(()=>{
  const v=document.querySelector('[data-slot=aui_thread-viewport]');
  const rec=window.__rec=[];window.__recOn=true;
  const frame=()=>{
    if(!window.__recOn)return;
    const list=v.querySelector('[data-slot=aui_virtualized-messages]');
    const vr=v.getBoundingClientRect();
    const iv=[];
    for(const c of v.children){if(c!==list&&!c.contains(list)){const r=c.getBoundingClientRect();if(r.height>0)iv.push([r.top,r.bottom]);}}
    let node=list;while(node&&node.parentElement!==v){for(const s of node.parentElement.children){if(s!==node){const r=s.getBoundingClientRect();if(r.height>0)iv.push([r.top,r.bottom]);}}node=node.parentElement;}
    let mounted=0,ph=0,spacer=0;
    if(list)for(const c of list.children){const r=c.getBoundingClientRect();const slot=c.dataset.slot;
      if(slot==='aui_message-slot'){if(r.height>0){mounted++;iv.push([r.top,r.bottom]);}}
      else if(slot==='aui_message-placeholder'){ph++;}
      else if(slot==='aui_message-spacer'){if(r.bottom>vr.top&&r.top<vr.bottom)spacer+=Math.min(r.bottom,vr.bottom)-Math.max(r.top,vr.top);}
      else if(r.height>0)iv.push([r.top,r.bottom]);}
    iv.sort((a,b)=>a[0]-b[0]);
    let cur=vr.top,blank=0;
    for(const [a,b] of iv){if(b<=cur)continue;if(a>cur)blank=Math.max(blank,Math.min(a,vr.bottom)-cur);cur=Math.max(cur,b);if(cur>=vr.bottom)break;}
    if(cur<vr.bottom)blank=Math.max(blank,vr.bottom-cur);
    rec.push({t:performance.now(),st:v.scrollTop,sh:v.scrollHeight,ch:v.clientHeight,blank,mounted,ph,spacer,ro:window.__roCalls||0,
      n:Number(list?.dataset.messageCount||0),pend:Number(list?.dataset.progressivePending||0),
      older:!!document.querySelector('[data-slot=aui_load_older]')});
    requestAnimationFrame(frame);
  };
  requestAnimationFrame(frame);return true})()"
# Reference row for the monotonic check: the first rendered row whose top is in view.
ref_js <- "(()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');const vr=v.getBoundingClientRect();
  for(const e of v.querySelectorAll('[data-slot=aui_message-slot]')){const r=e.getBoundingClientRect();
    if(r.height>0&&r.top>=vr.top&&r.top<vr.bottom-40)return {id:e.dataset.messageId,top:r.top-vr.top,st:v.scrollTop};}
  for(const e of v.querySelectorAll('[data-slot=aui_message-slot]')){const r=e.getBoundingClientRect();
    if(r.height>0&&r.bottom>vr.top&&r.top<vr.bottom)return {id:e.dataset.messageId,top:r.top-vr.top,st:v.scrollTop};}
  return {id:null,top:0,st:v.scrollTop}})()"
top_of_js <- function(id) sprintf("(()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');const e=v.querySelector('[data-slot=aui_message-slot][data-message-id=%s]');if(!e)return null;const r=e.getBoundingClientRect();return r.height>0?r.top-v.getBoundingClientRect().top:null})()",
  jsonlite::toJSON(id, auto_unbox = TRUE))
# AUI_SCROLL_WHEEL_X: "center" (default) or "edge" (the viewport's left padding, never
# over a tool card's own scroll region).
wheel_x <- Sys.getenv("AUI_SCROLL_WHEEL_X", "center")
wheel <- function(dy) {
  box <- ev(sprintf("(()=>{const r=document.querySelector('[data-slot=aui_thread-viewport]').getBoundingClientRect();return [%s,r.top+r.height/2]})()",
    if (identical(wheel_x, "edge")) "r.left+6" else "r.left+r.width/2"))
  invisible(b$Input$dispatchMouseEvent(type = "mouseWheel", x = box[[1]], y = box[[2]], deltaX = 0, deltaY = dy))
}

# ── open the newest page ─────────────────────────────────────────────────────
invisible(ev("(()=>{const row=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].find(x=>x.innerText.includes('Scroll history'));row?.querySelector('[data-slot=aui_thread-list-item-trigger]')?.click();return !!row})()"))
last_text <- sprintf("TURN_%02d_TEXT_%03d", turns, length(pattern))
chk("newest page shows", waitf(sprintf("document.body.innerText.includes('%s')", last_text), 60))
invisible(waitf("document.querySelector('[data-slot=aui_virtualized-messages]')?.dataset.progressivePending==='0'", 20))
Sys.sleep(1)
shot("10-newest")
invisible(ev(recorder))

# ── scroll up with wheel input to the earliest message ───────────────────────
steps <- list()
older_clicks <- 0L
stuck <- 0L
under <- NULL
for (i in 1:900) {
  before <- ev(ref_js)
  wheel(-100)
  Sys.sleep(0.12)
  after_top <- if (is.null(before$id)) NULL else ev(top_of_js(before$id))
  st <- ev("document.querySelector('[data-slot=aui_thread-viewport]').scrollTop")
  if (isTRUE(abs(st - before$st) < 0.5) && isTRUE(st > 0.5)) {
    stuck <- stuck + 1L
    if (stuck == 1L) under <- ev(sprintf("(()=>{const r=document.querySelector('[data-slot=aui_thread-viewport]').getBoundingClientRect();let e=document.elementFromPoint(%s,r.top+r.height/2);const out=[];while(e&&out.length<12){const cs=getComputedStyle(e);out.push((e.dataset.slot||e.tagName)+':'+cs.overflowY+'/'+cs.overscrollBehaviorY+':'+(e.scrollHeight>e.clientHeight));e=e.parentElement}return out.join(' < ')})()",
      if (identical(wheel_x, "edge")) "r.left+6" else "r.left+r.width/2"))
    if (stuck >= 20L) break
  } else stuck <- 0L
  steps[[length(steps) + 1L]] <- list(id = before$id %||% NA_character_, before = before$top %||% NA_real_, after = after_top %||% NA_real_,
                                      st0 = before$st %||% NA_real_, st1 = st %||% NA_real_)
  if (isTRUE(st <= 0.5)) {
    if (isTRUE(ev("!!document.querySelector('[data-slot=aui_load_older]:not([disabled])')"))) {
      n0 <- ev("Number(document.querySelector('[data-slot=aui_virtualized-messages]').dataset.messageCount)")
      invisible(ev("document.querySelector('[data-slot=aui_load_older]').click(); true"))
      older_clicks <- older_clicks + 1L
      waitf(sprintf("Number(document.querySelector('[data-slot=aui_virtualized-messages]').dataset.messageCount)>%d", n0), 30)
      Sys.sleep(0.3)
    } else if (isTRUE(ev("document.body.innerText.includes('TURN_01 question')"))) break
  }
}
rec <- ev("(()=>{window.__recOn=false;return window.__rec})()")
if (length(pages_seen)) cat("history frames:", pages_seen, sep = "\n  ")
cat("end state:", ev("(()=>{const b=document.querySelector('[data-slot=aui_load_older]');const e=document.querySelector('[data-slot=aui_history_older_error]');return JSON.stringify({button:b?.innerText??null,disabled:b?.disabled??null,error:e?.dataset.error??null,n:document.querySelector('[data-slot=aui_virtualized-messages]')?.dataset.messageCount})})()"), "\n")
shot("20-earliest")
frames <- do.call(rbind, lapply(rec, as.data.frame))
moves <- do.call(rbind, lapply(steps, as.data.frame))
# Content must move down (or stay) under upward wheel input; tolerance 1 px.
moved <- moves[!is.na(moves$after), ]
backward <- moved$after < moved$before - 1
long_blank <- with(rle(frames$blank > blank_limit), max(c(0L, lengths[values])))
sth <- diff(frames$st)
older_loads <- sum(diff(frames$n) > 0)
cat(sprintf("frames %d, wheel steps %d, older pages loaded %d (button clicks %d), RO callbacks %d\n",
            nrow(frames), nrow(moves), older_loads, older_clicks, max(frames$ro) - min(frames$ro)))
cat(sprintf("blank: max %.0f px, frames > %.0f px: %d, longest run %d frames; spacer-in-view max %.0f px\n",
            max(frames$blank), blank_limit, sum(frames$blank > blank_limit), long_blank, max(frames$spacer)))
cat(sprintf("content moved backward on %d of %d steps (worst %.0f px); scrollTop rose on %d frames (max +%.0f px)\n",
            sum(backward), nrow(moved), if (any(backward)) max(moved$before[backward] - moved$after[backward]) else 0,
            sum(sth > 0.5), if (any(sth > 0.5)) max(sth) else 0))
if (nzchar(Sys.getenv("AUI_SCROLL_DUMP"))) {
  utils::write.csv(frames, file.path(Sys.getenv("AUI_SCROLL_DUMP"), "frames.csv"), row.names = FALSE)
  utils::write.csv(moves, file.path(Sys.getenv("AUI_SCROLL_DUMP"), "steps.csv"), row.names = FALSE)
}
if (!is.null(under)) cat("wheel stopped moving over:", under, "\n")
chk("wheel input keeps scrolling up (never stuck for 20 steps)", stuck < 20L,
    if (stuck >= 20L) sprintf("(stuck at scrollTop %.0f)", moves$st1[[nrow(moves)]]) else "")
chk("Load older works while scrolling up", older_loads >= turns - 1L,
    sprintf("(%d pages, %d -> %d messages)", older_loads, frames$n[[1]], frames$n[[nrow(frames)]]))
chk("the earliest message is reached", isTRUE(ev("document.body.innerText.includes('TURN_01 question')")))
chk(sprintf("no blank stretch > %.0f px for more than one frame", blank_limit), long_blank <= 1L,
    sprintf("(max %.0f px, longest run %d frames)", max(frames$blank), long_blank))
chk("content moves monotonically under upward wheel input", !any(backward),
    sprintf("(%d backward steps)", sum(backward)))
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) {
  cat("app stderr (tail):\n"); cat(tail(readLines(app$get_error_file(), warn = FALSE), 15), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("HISTORY_SCROLL_UP_DONE\n")

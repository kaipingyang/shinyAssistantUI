#!/usr/bin/env Rscript
# Plan 191 — background activity bar under the composer + panel above it
# (installed package, headless Chromium, several turns, screenshots).
#   Rscript tests/verify/verify_background_activity.R
#   AUI_SHOTS=/tmp/plan191-shots Rscript tests/verify/verify_background_activity.R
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
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
app <- callr::r_bg(function(root, port) {
  setwd(root); suppressMessages(library(shiny))
  shiny::runApp("tests/verify/background_activity_app.R", host = "127.0.0.1", port = port,
                launch.browser = FALSE)
}, args = list(root = root, port = port), supervise = TRUE,
stdout = tempfile("ba-out-"), stderr = tempfile("ba-err-"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit(cleanup(), add = TRUE)
for (i in 1:200) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-64s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
b <- ChromoteSession$new(width = 1000, height = 760)
errs <- character()
b$Runtime$enable()
b$Runtime$consoleAPICalled(callback_ = function(m) if (identical(m$type, "error")) errs <<- c(errs, "console.error"))
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, "exception"))
window_errors <- capture_browser_window_errors(b, stage = function() "background-activity")
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 10) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.1) }; FALSE }
shot <- function(name) if (nzchar(shots)) {
  png <- b$Page$captureScreenshot(format = "png")$data
  writeBin(jsonlite::base64_dec(png), file.path(shots, paste0(name, ".png")))
}

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30)
send <- function(text) {
  ev("(()=>{const e=document.querySelector('.aui-lexical-input[contenteditable=true]');e.focus();return true})()")
  Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
bar_text <- "(document.querySelector('[data-slot=aui_background_activity]')?.textContent||'')"
panel <- "document.querySelector('[data-slot=aui_background_panel]')"
open_panel <- function() {
  ev("(()=>{const b=document.querySelector('[data-slot=aui_background_activity]');if(b&&b.getAttribute('aria-expanded')==='false')b.click();return true})()")
  waitf(paste0("!!", panel), 3)
}
# 0.5.8.9017: Recently finished is folded into one line until "Show".
show_recent <- function() {
  ev(paste0("(()=>{const t=", panel, "?.querySelector('[data-slot=aui_task_recent_toggle]');if(t&&t.getAttribute('aria-expanded')==='false')t.click();return true})()"))
  waitf(paste0("!!", panel, "?.querySelector('[data-slot=aui_task_recent]')"), 3)
}
close_panel <- function() {
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Escape", code = "Escape", windowsVirtualKeyCode = 27L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Escape", code = "Escape", windowsVirtualKeyCode = 27L)
  waitf(paste0("!", panel), 3)
}
rows <- function() ev(paste0("[...(", panel, "?.querySelectorAll('[data-slot=aui_task_card]')||[])].map(r=>r.getAttribute('data-task-id')+':'+r.getAttribute('data-task-depth'))")) %||% list()
geometry <- "(()=>{const c=document.querySelector('[data-slot=aui_composer-stack]').getBoundingClientRect();const v=document.querySelector('[data-slot=aui_thread-viewport]');return {composerTop:Math.round(c.top),scrollTop:Math.round(v.scrollTop)}})()"

chk("no activity bar before any background task", isTRUE(ev("!document.querySelector('[data-slot=aui_background_activity]')")))

# Turn 1: two agents, two shells owned by agent B, one main shell.
send("launch")
chk("bar summarizes running agents and shells",
    waitf(paste0(bar_text, ".includes('2 agents · 3 shells running')")), ev(bar_text) %||% "")
# LOCAL-002: colour per part of the summary. `seg(kind)` = computed colour/weight of that part.
tone <- function() ev(paste0("(()=>{const b=document.querySelector('[data-slot=aui_background_activity]');if(!b)return null;",
  "const lum=c=>{const m=c.match(/[\\d.]+/g).slice(0,3).map(Number).map(v=>{v/=255;return v<=0.03928?v/12.92:Math.pow((v+0.055)/1.055,2.4)});return 0.2126*m[0]+0.7152*m[1]+0.0722*m[2]};",
  "const seg=k=>{const e=b.querySelector('[data-segment='+k+']');if(!e)return null;const s=getComputedStyle(e);const a=lum(s.color),z=lum(s.backgroundColor);",
  "return {color:s.color,bg:s.backgroundColor,weight:s.fontWeight,radius:s.borderTopLeftRadius,height:Math.round(e.getBoundingClientRect().height),contrast:Math.round((Math.max(a,z)+0.05)/(Math.min(a,z)+0.05)*100)/100}};",
  "return JSON.stringify({tone:b.dataset.tone,running:seg('running'),failed:seg('failed'),finished:seg('finished'),approval:seg('approval')})})()"))
running <- jsonlite::fromJSON(tone() %||% "{}")
# LOCAL-003: each state is a light chip (tinted background, darker text of the same hue).
chk("running work: a light blue chip with dark blue bold text", identical(running$tone, "running") &&
      as.integer(running$running$weight) >= 600 && grepl("29, 78, 216", running$running$color, fixed = TRUE) &&
      grepl("219, 234, 254", running$running$bg, fixed = TRUE) && running$running$contrast >= 4.5, tone())
chk("running work: the dot breathes", isTRUE(ev("getComputedStyle(document.querySelector('[data-slot=aui_background_activity_dot]')).animationName==='aui-activity-breathe'")))
chk("bar sits under the composer input",
    isTRUE(ev("(()=>{const bar=document.querySelector('[data-slot=aui_background_activity]').getBoundingClientRect();const input=document.querySelector('.aui-lexical-input').getBoundingClientRect();return bar.top>=input.bottom-1})()")))
shot("01-bar-collapsed")
before <- ev(geometry)
chk("panel opens on click", open_panel())
after <- ev(geometry)
chk("panel floats above the composer without moving layout",
    identical(before$composerTop, after$composerTop) && identical(before$scrollTop, after$scrollTop) &&
      isTRUE(ev(paste0("(()=>{const p=", panel, ".getBoundingClientRect();const c=document.querySelector('[data-slot=aui_composer-stack]').getBoundingClientRect();return p.bottom<=c.top+1&&p.height>40})()"))),
    sprintf("(composer top %s -> %s, scrollTop %s -> %s)", before$composerTop, after$composerTop, before$scrollTop, after$scrollTop))
chk("panel lists agents, their shells nested, then main shells",
    identical(unlist(rows()), c("agent-a:0", "agent-b:0", "sh-b1:1", "sh-b2:1", "sh-main:0")),
    paste(unlist(rows()), collapse = ","))
chk("long shell command is truncated with the full text in title",
    isTRUE(ev(paste0("(()=>{const t=", panel, ".querySelector('[data-task-id=sh-b2] [title]');return !!t&&t.getAttribute('title').includes('pgrep -f TAG=current_r1')})()"))))
chk("every running task has its own Stop",
    identical(sort(unlist(ev(paste0("[...", panel, ".querySelectorAll('[data-slot=aui_task_stop]')].map(e=>e.getAttribute('data-stop-task'))")))),
              sort(c("agent-a", "agent-b", "sh-b1", "sh-b2", "sh-main"))))
shot("02-panel-open")
chk("Escape closes the panel", close_panel())

# Turn 2: agent B reports completed while its shells still run.
send("progress")
waitf("document.body.innerText.includes('agent B waits for its shells')")
open_panel()
chk("agent waiting on its own shells stays listed with its shells",
    isTRUE(ev(paste0("(()=>{const r=", panel, ".querySelector('[data-slot=aui_task_group][data-task-id=agent-b] [data-slot=aui_task_card]');return !!r&&r.textContent.includes('waiting on 2 shells')&&!r.querySelector('[data-slot=aui_task_stop]')})()"))))
chk("agent row keeps its name and shows its latest tool and step",
    isTRUE(ev(paste0("(()=>{const t=", panel, ".querySelector('[data-task-id=agent-a]').textContent;return t.includes('Prototype A: lazy data in teal')&&t.includes('latest: Bash')&&t.includes('Benchmarking DuckDB')})()"))))
shot("03-agent-waiting")
# A click outside the panel closes it.
ev("document.querySelector('[data-slot=aui_thread-viewport]').dispatchEvent(new PointerEvent('pointerdown',{bubbles:true}))")
chk("an outside click closes the panel", waitf(paste0("!", panel), 3))

# Turn 3: the CLI snapshot drops the main shell (no notification came).
send("snapshot")
waitf("document.body.innerText.includes('Snapshot updated.')")
open_panel(); show_recent()
chk("a task missing from the next snapshot ends",
    !("sh-main:0" %in% unlist(rows())) &&
      isTRUE(ev(paste0("!!", panel, ".querySelector('[data-slot=aui_task_recent][data-task-id=sh-main][data-task-status=ended]')"))),
    paste(unlist(rows()), collapse = ","))
close_panel()

# Turn 4: agent A stopped by a restart, then continued with SendMessage.
send("restart")
waitf("document.body.innerText.includes('Continued agent A')")
open_panel()
chk("a stopped agent continued with SendMessage is running again",
    "agent-a:0" %in% unlist(rows()) &&
      isTRUE(ev(paste0("!", panel, ".querySelector('[data-task-id=agent-a] [data-slot=aui_task_card]')?.textContent.includes('stopped')"))),
    paste(unlist(rows()), collapse = ","))
shot("04-agent-revived")
close_panel()

# Turn 5: everything finishes.
send("finish")
waitf("document.body.innerText.includes('All background work finished.')")
chk("bar reports finished work when nothing runs",
    waitf(paste0(bar_text, ".includes('just finished')&&!", bar_text, ".includes('running')"), 5), ev(bar_text) %||% "")
open_panel()
chk("recently finished is folded into one line",
    grepl("^\\d+ finished · Show$", trimws(ev(paste0(panel, ".querySelector('[data-slot=aui_task_recent_toggle]')?.innerText")) %||% "")))
show_recent()
chk("recently finished keeps summaries in the row tooltip",
    isTRUE(ev(paste0("[...", panel, ".querySelectorAll('[data-slot=aui_task_recent] [data-slot=aui_task_title]')].some(t=>(t.getAttribute('title')||'').includes('Prototype A: 4x faster filter panel'))"))))
shot("05-finished")
close_panel()
# ── Plan 202: tones and the popover header ─────────────────────────────────────
idle <- jsonlite::fromJSON(tone() %||% "{}")
chk("only finished work: one quiet grey chip", identical(idle$tone, "idle") && is.null(idle$running) &&
      !is.null(idle$finished) && as.integer(idle$finished$weight) < 600 &&
      grepl("241, 245, 249", idle$finished$bg, fixed = TRUE) && idle$finished$contrast >= 4.5 &&
      isTRUE(ev("!document.querySelector('[data-slot=aui_background_activity_dot]')")), tone())
send("fail"); waitf("document.body.innerText.includes('A shell failed.')")
failed <- jsonlite::fromJSON(tone() %||% "{}")
chk("a recent failure: a light red chip with the count",
    identical(failed$tone, "failed") && as.integer(failed$failed$weight) >= 600 &&
      grepl("254, 226, 226", failed$failed$bg, fixed = TRUE) && failed$failed$contrast >= 4.5 &&
      !grepl("37, 99, 235", failed$failed$color, fixed = TRUE) && grepl("1 failed", ev(bar_text) %||% "", fixed = TRUE),
    paste(tone(), ev(bar_text)))
send("many"); waitf("document.body.innerText.includes('Started 25 shells.')")
mixed <- jsonlite::fromJSON(tone() %||% "{}")
chk("only the failed chip is red while other work runs (LOCAL-002/003)",
    !is.null(mixed$failed) && !is.null(mixed$running) && grepl("29, 78, 216", mixed$running$color, fixed = TRUE) &&
      identical(mixed$failed$color, failed$failed$color) && !identical(mixed$running$bg, mixed$failed$bg), tone())
chk("chips share one shape (radius and height)",
    identical(mixed$running$radius, mixed$failed$radius) && identical(mixed$running$height, mixed$failed$height) &&
      (is.null(mixed$finished) || identical(mixed$finished$height, mixed$running$height)), tone())
shot("06b-chips-mixed")
open_panel()
chk("many tasks: the list scrolls inside the popover", isTRUE(ev(paste0(
  "(()=>{const l=document.querySelector('[data-slot=aui_background_panel_list]');return !!l&&l.scrollHeight>l.clientHeight+10})()"))))
chk("many tasks: Open in panel is in view and clickable at the top", isTRUE(ev(paste0(
  "(()=>{const b=document.querySelector('[data-slot=aui_background_open_panel]');if(!b)return false;const r=b.getBoundingClientRect();",
  "const p=document.querySelector('[data-slot=aui_background_panel]').getBoundingClientRect();",
  "const hit=document.elementFromPoint(r.left+r.width/2,r.top+r.height/2);",
  "return r.top>=0&&r.bottom<=innerHeight&&r.top-p.top<40&&(hit===b||b.contains(hit))})()"))))
# LOCAL-013 (0.5.7.9055): a blue pill, also on a page that loads Bootstrap.
chk("Open in panel is a blue pill (LOCAL-013)", isTRUE(ev(paste0(
  "(()=>{const s=getComputedStyle(document.querySelector('[data-slot=aui_background_open_panel]'));",
  "return s.backgroundColor==='rgb(230, 239, 252)'&&s.color==='rgb(29, 78, 216)'&&parseFloat(s.borderTopLeftRadius)>=8})()"))))
shot("07-many-tasks")
close_panel()

chk("420 px: the chips wrap inside the bar without horizontal overflow", {
  b$Emulation$setDeviceMetricsOverride(width = 420, height = 760, deviceScaleFactor = 1, mobile = FALSE)
  Sys.sleep(0.6)
  ok <- isTRUE(ev(paste0("(()=>{const bar=document.querySelector('[data-slot=aui_background_activity]');if(!bar)return false;",
    "const r=bar.getBoundingClientRect();const root=document.querySelector('.aui-root').getBoundingClientRect();",
    "const chips=[...bar.querySelectorAll('[data-slot=aui_activity_chip]')];",
    "return chips.length>0&&chips.every(c=>{const q=c.getBoundingClientRect();return q.right<=r.right+1&&q.left>=r.left-1})&&r.right<=root.right+1&&document.documentElement.scrollWidth<=innerWidth+1})()")))
  shot("08-chips-narrow")
  b$Emulation$setDeviceMetricsOverride(width = 1000, height = 760, deviceScaleFactor = 1, mobile = FALSE)
  Sys.sleep(0.4)
  ok
})

chk("viewer-height pane keeps the panel inside the window", {
  b$Emulation$setDeviceMetricsOverride(width = 700, height = 460, deviceScaleFactor = 1, mobile = FALSE)
  # The addin fills the Viewer (page_fillable); this fixture is a fixed 620 px
  # widget, so size it to the short window like the real pane.
  ev("(()=>{const c=document.getElementById('chat');c.style.height=(innerHeight-16)+'px';window.dispatchEvent(new Event('resize'));return 1})()")
  Sys.sleep(0.8); open_panel()
  ok <- isTRUE(ev(paste0("(()=>{const p=", panel, ".getBoundingClientRect();return p.top>=0&&p.bottom<=innerHeight})()")))
  shot("06-short-pane"); close_panel(); ok
})

all_errs <- c(errs, vapply(window_errors(), function(e) e$message %||% "", ""))
chk("0 console / window errors", length(all_errs) == 0L, paste(head(all_errs, 3), collapse = ","))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("BACKGROUND_ACTIVITY_DONE\n")

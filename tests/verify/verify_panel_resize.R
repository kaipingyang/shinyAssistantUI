#!/usr/bin/env Rscript
# 0.5.8.9009 — resizable side panels: drag the sidebar's right edge and the inspector
# drawer's left edge (real CDP mouse events), widths clamp, the chat column never gets
# narrower than 360 px, double click resets, arrow keys step 16 px, the sidebar width
# survives a reload, and no handle exists in overlay/full drawer modes or when the
# sidebar is collapsed. 0.5.8.9051: a drawer drag lasts for that tab and opening only
# (never stored); verify_drawer_tab_widths.R covers the per-tab defaults.
#   Rscript tests/verify/verify_panel_resize.R
#   AUI_SHOTS=/tmp/panel-resize-shots Rscript tests/verify/verify_panel_resize.R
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
home <- tempfile("panel-resize-home-"); dir.create(home)
port <- httpuv::randomPort()
app <- callr::r_bg(function(root, port, home) {
  Sys.setenv(HOME = home, SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"))
  setwd(root); suppressMessages(library(shiny))
  shiny::runApp("tests/verify/panel_resize_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, port = port, home = home), supervise = TRUE)
for (i in 1:300) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit(cleanup(), add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-66s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
b <- ChromoteSession$new(width = 1300, height = 820)
errs <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, "exception"))
window_errors <- capture_browser_window_errors(b)
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 10) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.15) }; FALSE }
shot <- function(name) if (nzchar(shots)) writeBin(
  jsonlite::base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
size <- function(w, h) { b$Emulation$setDeviceMetricsOverride(width = w, height = h, deviceScaleFactor = 1, mobile = FALSE); Sys.sleep(0.6) }
send <- function(text, done) {
  ev("(()=>{const e=document.querySelector('.aui-lexical-input[contenteditable=true]');e.focus();return 1})()"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  waitf(sprintf("document.body.innerText.includes(%s)", toJSON(done, auto_unbox = TRUE)), 15)
}
SIDEBAR <- "[data-slot=aui_thread_sidebar]"
DRAWER <- "[data-slot=aui_inspector]"
SB_HANDLE <- "[data-slot=aui_sidebar_resizer]"
DR_HANDLE <- "[data-slot=aui_inspector_resizer]"
q <- function(sel) sprintf("document.querySelector(%s)", toJSON(sel, auto_unbox = TRUE))
# Widths of the root row, sidebar, chat column and drawer, in px.
layout <- function() {
  js <- paste0("(()=>{const r=document.querySelector('.aui-root');const w=e=>e?Math.round(e.getBoundingClientRect().width*10)/10:0;",
               "const s=r.querySelector(':scope>", SIDEBAR, "');const d=r.querySelector(':scope>", DRAWER, "');",
               "const c=[...r.children].find(e=>e.classList.contains('flex-1'));",
               "return JSON.stringify({root:w(r),sidebar:w(s),chat:w(c),drawer:w(d),mode:d?.getAttribute('data-mode')||null})})()")
  jsonlite::fromJSON(ev(js) %||% "{}")
}
stored <- function(key) ev(sprintf("localStorage.getItem('aui-panel-width:v1:%s')", key))
center <- function(sel) {
  r <- ev(paste0("(()=>{const e=", q(sel), ";if(!e)return null;const b=e.getBoundingClientRect();return [b.left+b.width/2,b.top+b.height/2]})()"))
  if (is.null(r)) NULL else unlist(r)
}
mouse <- function(type, x, y, buttons = 0L, clickCount = 1L)
  b$Input$dispatchMouseEvent(type = type, x = x, y = y, button = if (type == "mouseMoved") (if (buttons) "left" else "none") else "left",
                             buttons = buttons, clickCount = clickCount)
drag <- function(sel, dx, steps = 10L) {
  p <- center(sel); if (is.null(p)) return(FALSE)
  mouse("mouseMoved", p[1], p[2])
  mouse("mousePressed", p[1], p[2], buttons = 1L)
  for (i in seq_len(steps)) { mouse("mouseMoved", p[1] + dx * i / steps, p[2], buttons = 1L); Sys.sleep(0.03) }
  mouse("mouseReleased", p[1] + dx, p[2])
  Sys.sleep(0.4); TRUE
}
dblclick <- function(sel) {
  p <- center(sel); if (is.null(p)) return(FALSE)
  mouse("mousePressed", p[1], p[2], buttons = 1L, clickCount = 1L); mouse("mouseReleased", p[1], p[2], clickCount = 1L)
  mouse("mousePressed", p[1], p[2], buttons = 1L, clickCount = 2L); mouse("mouseReleased", p[1], p[2], clickCount = 2L)
  Sys.sleep(0.4); TRUE
}
near <- function(a, b, tol = 1.5) isTRUE(abs(a - b) <= tol)
fmt <- function(l) as.character(jsonlite::toJSON(l, auto_unbox = TRUE, null = "null"))

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
invisible(waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30))
invisible(ev("localStorage.clear()"))

# ── sidebar ────────────────────────────────────────────────────────────────
l0 <- layout()
chk("sidebar starts at its default width (224 px)", near(l0$sidebar, 224), fmt(l0))
chk("the sidebar has a resize handle", isTRUE(ev(paste0("!!", q(SB_HANDLE)))))
chk("the handle is a focusable vertical separator",
    isTRUE(ev(paste0(q(SB_HANDLE), ".getAttribute('role')==='separator'&&", q(SB_HANDLE), ".tabIndex===0"))))
drag(SB_HANDLE, 100)
l1 <- layout()
chk("dragging right by 100 px widens the sidebar to 324 px", near(l1$sidebar, 324), fmt(l1))
chk("the chat column gives up the same width", near(l0$chat - l1$chat, 100, 2), sprintf("%.1f -> %.1f", l0$chat, l1$chat))
chk("the width is remembered (sidebar = 324)", identical(stored("sidebar"), "324"), stored("sidebar") %||% "null")
shot("01-sidebar-dragged")
drag(SB_HANDLE, 500)
chk("dragging far right stops at 420 px", near(layout()$sidebar, 420), fmt(layout()))
drag(SB_HANDLE, -600)
chk("dragging far left stops at 200 px", near(layout()$sidebar, 200), fmt(layout()))
ev(paste0(q(SB_HANDLE), ".focus()"))
b$Input$dispatchKeyEvent(type = "keyDown", key = "ArrowRight", code = "ArrowRight", windowsVirtualKeyCode = 39L)
b$Input$dispatchKeyEvent(type = "keyUp", key = "ArrowRight", code = "ArrowRight", windowsVirtualKeyCode = 39L)
Sys.sleep(0.3)
chk("ArrowRight widens the sidebar by 16 px", near(layout()$sidebar, 216), fmt(layout()))
dblclick(SB_HANDLE)
chk("double click resets the sidebar to 224 px", near(layout()$sidebar, 224), fmt(layout()))
chk("the reset forgets the stored width", is.null(stored("sidebar")), stored("sidebar") %||% "null")
drag(SB_HANDLE, 76)
chk("sidebar dragged to 300 px for the reload check", near(layout()$sidebar, 300), fmt(layout()))

# ── drawer (push mode) ─────────────────────────────────────────────────────
chk("an artifact arrives", send("doc", "Drafted a plan"))
chk("the drawer opens on the Artifacts tab in push mode",
    waitf(paste0(q(DRAWER), "?.getAttribute('data-tab')==='artifacts'&&", q(DRAWER), ".getAttribute('data-mode')==='push'"), 6))
Sys.sleep(0.4)
d0 <- layout()
chk("the wide drawer starts at about 45% of the row", near(d0$drawer, min(720, max(360, 0.45 * d0$root)), 3), fmt(d0))
chk("the drawer has a resize handle in push mode", isTRUE(ev(paste0("!!", q(DR_HANDLE)))))
drag(DR_HANDLE, -30)
d1 <- layout()
chk("dragging the drawer edge left by 30 px widens it by 30 px", near(d1$drawer - d0$drawer, 30, 2), sprintf("%.1f -> %.1f", d0$drawer, d1$drawer))
chk("the sidebar keeps its width while the drawer moves", near(d1$sidebar, 300), fmt(d1))
chk("the drawer drag is not stored", is.null(stored("inspector-wide")), stored("inspector-wide") %||% "null")
shot("02-drawer-dragged")
drag(DR_HANDLE, -900)
d2 <- layout()
max_drawer <- min(0.6 * d2$root, d2$root - d2$sidebar - 360)
chk("dragging far left stops at min(60% of row, row - sidebar - 360)", near(d2$drawer, max_drawer, 2), sprintf("%s max=%.1f", fmt(d2), max_drawer))
chk("the chat column keeps at least 360 px", d2$chat >= 359.5, fmt(d2))
drag(SB_HANDLE, 400)
d3 <- layout()
chk("widening the sidebar next to a wide drawer keeps the chat >= 360 px", d3$chat >= 359.5, fmt(d3))
chk("... and the sidebar still grew past 300 px when there was room", d3$sidebar >= 300, fmt(d3))
shot("03-both-wide")
drag(SB_HANDLE, -400)
drag(DR_HANDLE, 900)
chk("dragging the drawer far right stops at 320 px", near(layout()$drawer, 320), fmt(layout()))
ev(paste0(q(DR_HANDLE), ".focus()"))
b$Input$dispatchKeyEvent(type = "keyDown", key = "ArrowLeft", code = "ArrowLeft", windowsVirtualKeyCode = 37L)
b$Input$dispatchKeyEvent(type = "keyUp", key = "ArrowLeft", code = "ArrowLeft", windowsVirtualKeyCode = 37L)
Sys.sleep(0.3)
chk("ArrowLeft widens the drawer by 16 px", near(layout()$drawer, 336), fmt(layout()))
drag(DR_HANDLE, -164)
chk("drawer dragged to 500 px", near(layout()$drawer, 500), fmt(layout()))
# Each tab opens at its own default; a drag lasts for that tab only.
ev(paste0(q(DRAWER), ".querySelector('[data-slot=aui_inspector_tab][data-tab=activity]').click()"))
chk("the Activity tab opens at its 360 px default", waitf(paste0("Math.round(", q(DRAWER), ".getBoundingClientRect().width)===360"), 4), fmt(layout()))
drag(DR_HANDLE, -40)
chk("the Activity drag (400 px) is not stored", near(layout()$drawer, 400) && is.null(stored("inspector")),
    sprintf("%s stored=%s", fmt(layout()), stored("inspector") %||% "null"))
ev(paste0(q(DRAWER), ".querySelector('[data-slot=aui_inspector_tab][data-tab=artifacts]').click()"))
Sys.sleep(0.4)
chk("back on Artifacts, its default (about 45%) applies again", near(layout()$drawer, d0$drawer, 3), fmt(layout()))
ev(paste0(q(DRAWER), ".querySelector('[data-slot=aui_inspector_tab][data-tab=activity]').click()"))
Sys.sleep(0.4)  # the tab switch eases over 180 ms; grab the edge where it ends up
drag(DR_HANDLE, -40)
chk("Activity dragged to 400 px again for the reload check", near(layout()$drawer, 400), fmt(layout()))
dblclick(SB_HANDLE); drag(SB_HANDLE, 76)
chk("sidebar back at 300 px for the reload check", near(layout()$sidebar, 300), fmt(layout()))

# ── reload ─────────────────────────────────────────────────────────────────
b$Page$reload(); b$Page$loadEventFired()
invisible(waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30))
Sys.sleep(0.6)
chk("after reload the sidebar keeps 300 px", near(layout()$sidebar, 300), fmt(layout()))
ev("document.querySelector('[data-slot=aui_inspector_toggle]')?.click()")
chk("the drawer reopens after reload", waitf(paste0("!!", q(DRAWER)), 4))
chk("after reload the Activity tab is back at 360 px", waitf(paste0("Math.round(", q(DRAWER), ".getBoundingClientRect().width)===360"), 4), fmt(layout()))
drag(DR_HANDLE, -40)
dblclick(DR_HANDLE)
Sys.sleep(0.3)
chk("double click resets the drawer to 360 px", near(layout()$drawer, 360) && is.null(stored("inspector")),
    sprintf("%s stored=%s", fmt(layout()), stored("inspector") %||% "null"))
shot("04-after-reload")

# ── narrow widgets: no drawer handle ───────────────────────────────────────
size(760, 760)
chk("narrow (overlay): the drawer floats", waitf(paste0(q(DRAWER), "?.getAttribute('data-mode')==='overlay'"), 4), fmt(layout()))
chk("overlay mode has no drawer handle", isTRUE(ev(paste0("!", q(DR_HANDLE)))))
shot("05-overlay")
size(460, 760)
chk("very narrow (full): the drawer covers the widget", waitf(paste0(q(DRAWER), "?.getAttribute('data-mode')==='full'"), 4), fmt(layout()))
chk("full mode has no drawer handle", isTRUE(ev(paste0("!", q(DR_HANDLE)))))
size(1300, 820)
ev("document.querySelector('[data-slot=aui_inspector_close]')?.click()")
# Collapsed sidebar: no handle.
ev(paste0(q(SIDEBAR), "?.querySelector('[data-slot=aui_sidebar_toggle]')?.click()"))
chk("collapsing the sidebar removes it and its handle", waitf(paste0("!", q(SIDEBAR), "&&!", q(SB_HANDLE)), 4))
ev("document.querySelector('[data-slot=aui_sidebar_toggle]')?.click()")
chk("expanding brings back the remembered 300 px", waitf(paste0("Math.round(", q(SIDEBAR), "?.getBoundingClientRect().width??0)===300"), 4), fmt(layout()))

werr <- window_errors()
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
chk("0 window errors (ResizeObserver loop etc.)", length(werr) == 0L,
    paste(vapply(head(werr, 3), function(e) e$message %||% "", ""), collapse = " | "))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("PANEL_RESIZE_DONE\n")

#!/usr/bin/env Rscript
# 0.5.8.9051 — every inspector tab opens at its own default width in the real Claude
# addin page (Background Job entry, temporary HOME, no CLI start): at a 1270 px window
# with the sidebar expanded at 240 px, Activity / Context / MCP / Performance are 360 px,
# Project about 320 px, Files the 9035 computed width, and the chat column keeps
# >= 480 px. A drag lasts for that tab and opening only: switching tabs, closing and
# reopening, and a double click go back to the default; nothing is stored and the old
# stored drawer widths are ignored and removed. Tab switches ease over 180 ms, except
# under prefers-reduced-motion. A 30-character file name in the Project tree is checked
# for truncation at levels 1-3.
#   AUI_SOURCE_ROOT=<tree> Rscript tests/verify/verify_drawer_tab_widths.R
#   AUI_SHOTS=/tmp/drawer-widths-shots ...
#   AUI_MEASURE_ONLY=1 ...   print the widths an installed build gives, no checks
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
source("tests/verify/window_error_capture.R")
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x) || !length(x)) y else x
measure_only <- identical(Sys.getenv("AUI_MEASURE_ONLY"), "1")
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
work <- tempfile("drawer-widths-"); dir.create(file.path(work, "home"), recursive = TRUE)
project <- file.path(work, "proj")
# 30-character names at levels 1, 2 and 3 of the tree.
long_name <- "summary_statistics_by_arm.csv"  # 29 + 1 below
long_name <- paste0("a", long_name)
stopifnot(nchar(long_name) == 30L)
dir.create(file.path(project, "output", "tables"), recursive = TRUE)
writeLines("x,y", file.path(project, long_name))
writeLines("x,y", file.path(project, "output", long_name))
writeLines("x,y", file.path(project, "output", "tables", long_name))
writeLines(c("USUBJID,AGE", sprintf("SUBJ-%03d,%d", 1:50, 50:1)), file.path(project, "output", "adsl.csv"))
spec <- file.path(work, "spec.rds")
saveRDS(list(project = normalizePath(project), prewarm = FALSE, permission_mode = "default",
             .claude_bg_nonce = "drawer-widths", .claude_bg_mode = "chat"), spec)
port <- httpuv::randomPort()
app <- callr::r_bg(function(spec, port, work) {
  Sys.setenv(HOME = file.path(work, "home"), SHINYASSISTANTUI_HOME = file.path(work, "home", ".shinyassistantui"))
  message("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=", utils::packageVersion("shinyAssistantUI"))
  getFromNamespace(".claude_run_in_job", "shinyAssistantUI")(spec, port, nonce = "drawer-widths", mode = "chat")
}, args = list(spec = spec, port = port, work = work), supervise = TRUE, stderr = file.path(work, "app.err"))
for (i in 1:600) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }
cat(grep("INSTALL=", readLines(file.path(work, "app.err"), warn = FALSE), value = TRUE), sep = "\n")
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit({ cleanup(); try(app$kill_tree(), silent = TRUE); unlink(work, recursive = TRUE) }, add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  if (measure_only) { cat(sprintf("[MEASURE] %-64s %s\n", name, detail)); return(invisible(ok)) }
  cat(sprintf("[%s] %-66s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
b <- ChromoteSession$new(width = 1270, height = 820)
errs <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, "exception"))
window_errors <- capture_browser_window_errors(b)
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 10) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.15) }; FALSE }
shot <- function(name) if (nzchar(shots)) writeBin(
  jsonlite::base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
size <- function(w, h) { b$Emulation$setDeviceMetricsOverride(width = w, height = h, deviceScaleFactor = 1, mobile = FALSE); Sys.sleep(0.6) }
q <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
DRAWER <- "document.querySelector('.aui-root > [data-slot=aui_inspector]')"
DR_HANDLE <- "[data-slot=aui_inspector_resizer]"
layout <- function(settle = 0.45) {
  Sys.sleep(settle)
  fromJSON(ev(paste0("(()=>{const r=document.querySelector('.aui-root');const kids=[...r.children];",
    "const w=e=>e?Math.round(e.getBoundingClientRect().width):0;",
    "const side=kids.find(e=>e.dataset.slot==='aui_thread_sidebar');const d=kids.find(e=>e.dataset.slot==='aui_inspector');",
    "const others=kids.filter(e=>e!==side&&e!==d&&getComputedStyle(e).position!=='absolute'&&w(e)>0);",
    "return JSON.stringify({root:w(r),sidebar:side&&getComputedStyle(side).position!=='absolute'?w(side):0,drawer:w(d),",
    "chat:others.length?Math.max(...others.map(w)):0,tab:d?.dataset.tab||null,mode:d?.dataset.mode||null,",
    "transition:d?getComputedStyle(d).transitionProperty+' '+getComputedStyle(d).transitionDuration:''})})()")) %||% "{}")
}
fmt <- function(l) as.character(toJSON(l, auto_unbox = TRUE, null = "null"))
near <- function(a, b, tol = 1.5) isTRUE(abs(a - b) <= tol)
tab <- function(name) {
  ev(paste0(DRAWER, "?.querySelector('[data-slot=aui_inspector_tab][data-tab=", name, "]')?.click()"))
  ok <- waitf(paste0(DRAWER, "?.dataset.tab===", q(name)), 5)
  Sys.sleep(0.3)  # let the 180 ms width transition settle before reading or grabbing the edge
  ok
}
open_drawer <- function() {
  if (!isTRUE(ev(paste0("!!", DRAWER)))) ev("document.querySelector('[data-slot=aui_inspector_toggle]')?.click()")
  waitf(paste0("!!", DRAWER), 5)
}
close_drawer <- function() { ev("document.querySelector('[data-slot=aui_inspector_close]')?.click()"); waitf(paste0("!", DRAWER), 5) }
mouse <- function(type, x, y, buttons = 0L, clickCount = 1L)
  b$Input$dispatchMouseEvent(type = type, x = x, y = y, button = if (type == "mouseMoved") (if (buttons) "left" else "none") else "left",
                             buttons = buttons, clickCount = clickCount)
handle_at <- function() unlist(ev(paste0("(()=>{const e=document.querySelector(", q(DR_HANDLE), ");if(!e)return null;const b=e.getBoundingClientRect();return [b.left+b.width/2,b.top+b.height/2]})()")))
drag <- function(dx) {  # dx < 0 widens the drawer
  p <- handle_at(); if (is.null(p)) return(FALSE)
  mouse("mouseMoved", p[1], p[2]); mouse("mousePressed", p[1], p[2], buttons = 1L)
  for (i in 1:8) { mouse("mouseMoved", p[1] + dx * i / 8, p[2], buttons = 1L); Sys.sleep(0.03) }
  mouse("mouseReleased", p[1] + dx, p[2]); Sys.sleep(0.3); TRUE
}
dblclick <- function() {
  p <- handle_at(); if (is.null(p)) return(FALSE)
  mouse("mousePressed", p[1], p[2], buttons = 1L, clickCount = 1L); mouse("mouseReleased", p[1], p[2], clickCount = 1L)
  mouse("mousePressed", p[1], p[2], buttons = 1L, clickCount = 2L); mouse("mouseReleased", p[1], p[2], clickCount = 2L)
  TRUE
}
drawer_keys <- function() unlist(ev("Object.keys(localStorage).filter(k=>k.startsWith('aui-panel-width:v1:inspector'))")) %||% character()
reload <- function() {
  b$Page$reload(); b$Page$loadEventFired(timeout_ = 60)
  waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 40)
  Sys.sleep(0.6)
}

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port), timeout_ = 60); b$Page$loadEventFired(timeout_ = 60)
chk("addin page opens", waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 60))
size(1270, 820)
# Sidebar expanded at 240 px (the user's screenshot); no stored drawer widths yet.
ev("localStorage.clear();localStorage.setItem('aui-panel-width:v1:sidebar','240');true")
reload()
if (!isTRUE(ev("!!document.querySelector('.aui-root > [data-slot=aui_thread_sidebar]')"))) {
  ev("document.querySelector('[data-slot=aui_sidebar_toggle]')?.click()"); Sys.sleep(0.5)
}
l0 <- layout()
chk("1270 px window, sidebar expanded at 240 px", near(l0$sidebar, 240) && l0$root >= 1260, fmt(l0))

# ── default widths ───────────────────────────────────────────────────────────
chk("the drawer opens", open_drawer())
tabs <- unlist(ev(paste0("[...", DRAWER, ".querySelectorAll('[data-slot=aui_inspector_tab]')].map(t=>t.dataset.tab)")))
chk("the addin offers Activity, Context, MCP, Performance and Project",
    all(c("activity", "context", "mcp", "performance", "project") %in% tabs), paste(tabs, collapse = ","))
measured <- list()
for (name in c("activity", "context", "mcp", "performance", "project")) {
  tab(name)
  l <- layout()
  measured[[name]] <- l
  want <- if (name == "project") 320 else 360
  chk(sprintf("%s opens at %d px, chat >= 480", name, want), near(l$drawer, want) && l$chat >= 479 && l$mode == "push", fmt(l))
}
shot("01-project-default")

# ── the Project tree at 320 px: 30-character names ──────────────────────────
row_sel <- function(path) sprintf("[data-slot=aui_project_row][data-path=%s]", q(path))
expand <- function(path) {
  waitf(sprintf("!!document.querySelector(%s)", q(row_sel(path))), 10)
  if (!isTRUE(ev(sprintf("document.querySelector(%s)?.getAttribute('aria-expanded')==='true'", q(row_sel(path))))))
    ev(sprintf("document.querySelector(%s)?.click()", q(row_sel(path))))
}
tab("project")
expand("output"); expand("output/tables")
clip <- lapply(c(long_name, file.path("output", long_name), file.path("output", "tables", long_name)), function(path) {
  waitf(sprintf("!!document.querySelector(%s)", q(row_sel(path))), 10)
  ev(sprintf("(()=>{const r=document.querySelector(%s);const s=r&&[...r.querySelectorAll('span')].find(e=>e.textContent===%s);
    return s?{shown:s.clientWidth,needed:s.scrollWidth,row:Math.round(r.getBoundingClientRect().width)}:null})()", q(row_sel(path)), q(long_name)))
})
for (i in seq_along(clip)) {
  c1 <- clip[[i]]
  chk(sprintf("level %d: the 30-character name fits (needs %s px, has %s px)", i, c1$needed %||% NA, c1$shown %||% NA),
      !is.null(c1) && (i == 3L || c1$needed <= c1$shown + 1), fmt(c1))
}
cat(sprintf("PROJECT_NAME_FIT level=%d needed=%s shown=%s\n", seq_along(clip),
            vapply(clip, function(x) as.character(x$needed %||% NA), ""), vapply(clip, function(x) as.character(x$shown %||% NA), "")), sep = "")
shot("02-project-tree")

# ── a drag is temporary ──────────────────────────────────────────────────────
tab("project")
drag(-100)
l1 <- layout(0.1)
chk("dragging the Project edge 100 px widens it to about 420 px", near(l1$drawer, 420, 3), fmt(l1))
tab("activity")
chk("switching to Activity: its 360 px default", near(layout()$drawer, 360), fmt(layout(0)))
tab("project")
chk("back on Project: its 320 px default (the drag is gone)", near(layout()$drawer, 320), fmt(layout(0)))
# At 320 px the tab labels are wider than the drawer; the close button must stay in it.
close_in_view <- function() isTRUE(ev("(()=>{const d=document.querySelector('[data-slot=aui_inspector]').getBoundingClientRect();const c=document.querySelector('[data-slot=aui_inspector_close]').getBoundingClientRect();const h=document.elementFromPoint(c.left+c.width/2,c.top+c.height/2);return c.left>=d.left&&c.right<=d.right+0.5&&!!h&&!!h.closest('[data-slot=aui_inspector_close]')})()"))
chk("Project at 320 px: the close button is inside the drawer and clickable", close_in_view())
tab("performance")
drag(-80)
chk("Performance dragged to about 440 px", near(layout(0.1)$drawer, 440, 3), fmt(layout(0)))
close_drawer(); open_drawer()
l2 <- layout()
chk("closing and reopening: Performance at 360 px", l2$tab == "performance" && near(l2$drawer, 360), fmt(l2))
drag(-60); dblclick()
chk("double click on the edge: back to 360 px", near(layout()$drawer, 360), fmt(layout(0)))
chk("no drawer width is stored", !length(drawer_keys()), paste(drawer_keys(), collapse = ","))

# ── old stored widths are ignored and removed ───────────────────────────────
close_drawer()
ev("localStorage.setItem('aui-panel-width:v1:inspector','500');localStorage.setItem('aui-panel-width:v1:inspector-wide','530');true")
reload()
open_drawer(); tab("project")
l3 <- layout()
chk("with old stored widths, Project still opens at 320 px", near(l3$drawer, 320), fmt(l3))
tab("context")
chk("... and Context at 360 px", near(layout()$drawer, 360), fmt(layout(0)))
chk("the old keys are removed", !length(drawer_keys()), paste(drawer_keys(), collapse = ","))
chk("the sidebar width is still remembered", identical(ev("localStorage.getItem('aui-panel-width:v1:sidebar')"), "240"))

# ── transition ───────────────────────────────────────────────────────────────
tab("activity")
t1 <- layout()$transition
chk("tab switches ease over 180 ms", grepl("width", t1) && grepl("0.18s", t1, fixed = TRUE), t1)
b$Emulation$setEmulatedMedia(features = list(list(name = "prefers-reduced-motion", value = "reduce")))
Sys.sleep(0.3)
t2 <- layout()$transition
chk("no easing with prefers-reduced-motion", !grepl("0.18s", t2, fixed = TRUE), t2)
b$Emulation$setEmulatedMedia(features = list(list(name = "prefers-reduced-motion", value = "no-preference")))

# ── Files keeps the 9035 width ───────────────────────────────────────────────
tab("project"); expand("output")
waitf(sprintf("!!document.querySelector(%s)", q(row_sel("output/adsl.csv"))), 10)
ev(sprintf("(()=>{const e=document.querySelector(%s);e?.scrollIntoView({block:'center'});e?.click();return !!e})()", q(row_sel("output/adsl.csv"))))
waitf(paste0(DRAWER, "?.dataset.tab==='files'"), 10)
l4 <- layout()
files_want <- floor(min(max(l4$root * 0.5, 520), min(l4$root * 0.6, 960, l4$root - l4$sidebar - 480)))
chk(sprintf("Files opens at the computed %d px, chat >= 480", files_want), near(l4$drawer, files_want) && l4$chat >= 479, fmt(l4))
shot("03-files")
tab("project")
chk("Project after Files: 320 px", near(layout()$drawer, 320), fmt(layout(0)))
chk("with the Files tab too: the close button is inside the drawer", close_in_view())

# ── overlay ──────────────────────────────────────────────────────────────────
size(760, 760)
l5 <- layout()
chk("overlay (760 px): Project 320 px over the chat", l5$mode == "overlay" && near(l5$drawer, 320), fmt(l5))
tab("activity")
chk("overlay: Activity 360 px", near(layout()$drawer, 360), fmt(layout(0)))
size(1270, 820)

cat("WIDTHS (1270 px window, sidebar 240):\n")
for (name in names(measured)) cat(sprintf("  %-12s drawer %4d  chat %4d\n", name, measured[[name]]$drawer, measured[[name]]$chat))
werr <- window_errors()
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
chk("0 window errors", length(werr) == 0L, paste(vapply(head(werr, 3), function(e) e$message %||% "", ""), collapse = " | "))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("DRAWER_TAB_WIDTHS_DONE\n")

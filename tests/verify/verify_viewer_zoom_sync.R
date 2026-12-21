#!/usr/bin/env Rscript
# 0.5.8.9037 — the Viewer "Fullscreen / Exit fullscreen" button follows the IDE's layout.
#
# The IDE is played by a same-origin parent page (served by the Job app, as in
# verify_viewer_restore.R) with RStudio's structure: the work area
# `.gwt-SplitLayoutPanel-Workbench` holds a pane `.windowframe` that holds the
# "Viewer Pane" iframe with the addin page. The gate changes the pane's size to the
# sizes measured in a real RStudio 2026.10.1 (case_viewer_zoom_sync.R) and checks
# that the button's aria-label follows: RStudio's own controls, our button (the
# label waits for the layout, not for R's reply), a hidden pane, and the fallback
# to the page's own state when the page has no readable parent.
# The app runs the way the Background Job runs it (`.claude_run_in_job`) with a
# temporary HOME; the viewer-zoom addon is switched on and the RStudio command is
# recorded instead of run. No AI requests.
#   R_LIBS=<lib with this build> Rscript tests/verify/verify_viewer_zoom_sync.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x

work <- tempfile("viewer-zoom-sync-")
dir.create(file.path(work, "home"), recursive = TRUE)
dir.create(file.path(work, "gate"))
# Real RStudio: window 1500 x 950, work area at (8, 67) 1484 x 876.
writeLines(c(
  "<!DOCTYPE html><html><head><title>IDE</title></head><body style='margin:0'>",
  "<div id='wb' class='gwt-SplitLayoutPanel gwt-SplitLayoutPanel-Workbench' style='position:absolute;left:8px;top:67px;width:1484px;height:876px'>",
  "<div id='wf' class='windowframe' style='position:absolute;left:809px;top:306px;width:675px;height:570px'>",
  "<iframe id='viewer' title='Viewer Pane' src='/' style='display:block;width:100%;height:100%;border:0'></iframe>",
  "</div></div>",
  "<script>function setPane(l,t,w,h){const s=document.getElementById('wf').style;s.display='block';",
  "s.left=l+'px';s.top=t+'px';s.width=w+'px';s.height=h+'px';return true}</script>",
  "</body></html>"
), file.path(work, "gate", "ide.html"))
actions_log <- file.path(work, "actions.log")

project <- file.path(work, "project"); dir.create(project)
spec <- file.path(work, "spec.rds")
saveRDS(list(project = normalizePath(project), prewarm = FALSE, permission_mode = "default",
             .claude_bg_nonce = "nonce-zoom", .claude_bg_mode = "chat"), spec)
port <- httpuv::randomPort()
proc <- callr::r_bg(function(spec, port, work, actions_log) {
  Sys.setenv(SHINYASSISTANTUI_HOME = file.path(work, "storage"), HOME = file.path(work, "home"))
  # The page is "in the Viewer pane"; record the RStudio command instead of running it.
  assignInNamespace(".addin_viewer_zoom_available", function(viewer_pane) TRUE, "shinyAssistantUI")
  assignInNamespace(".addin_viewer_zoom", function(action, execute = NULL) {
    cat(action, "\n", file = actions_log, append = TRUE)
    command <- c(zoom = "layoutZoomViewer", restore = "layoutEndZoom")[[action]]
    list(ok = TRUE, action = action, command = command, error = NULL)
  }, "shinyAssistantUI")
  assignInNamespace(".viewer_restore_request", function(path, ...) invisible(TRUE), "shinyAssistantUI")
  shiny::addResourcePath("gate", file.path(work, "gate"))
  run <- getFromNamespace(".claude_run_in_job", "shinyAssistantUI")
  run(spec, port, log_path = file.path(work, "job.log"), nonce = "nonce-zoom", mode = "chat")
}, args = list(spec = spec, port = port, work = work, actions_log = actions_log),
supervise = TRUE, stdout = file.path(work, "app.out"), stderr = file.path(work, "app.err"))
for (i in 1:300) {
  if (!proc$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE },
                                   error = function(e) FALSE)) break
  Sys.sleep(0.1)
}
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() proc)
on.exit(cleanup(), add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-66s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
actions <- function() if (file.exists(actions_log)) trimws(readLines(actions_log, warn = FALSE)) else character()

b <- ChromoteSession$new(width = 1500, height = 950)
errors <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(e) errors <<- c(errors, e$exceptionDetails$text %||% "exception"))
b$Runtime$consoleAPICalled(callback_ = function(e) if (identical(e$type, "error"))
  errors <<- c(errors, paste(vapply(e$args, function(a) as.character(a$value %||% a$description %||% ""), ""), collapse = " ")))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 15) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
BTN_FRAME <- "document.getElementById('viewer').contentDocument.querySelector('[data-slot=aui_viewer_zoom]')"
label <- function() ev(sprintf("(()=>{try{const b=%s;return b?b.getAttribute('aria-label'):null}catch(e){return null}})()", BTN_FRAME))
src <- function() ev(sprintf("(()=>{try{const b=%s;return b?b.dataset.zoomSource:null}catch(e){return null}})()", BTN_FRAME))
wait_label <- function(want, secs = 8) waitf(sprintf("(()=>{try{const b=%s;return !!b&&b.getAttribute('aria-label')===%s}catch(e){return false}})()",
                                                  BTN_FRAME, toJSON(want, auto_unbox = TRUE)), secs)
set_pane <- function(l, t, w, h) ev(sprintf("setPane(%d,%d,%d,%d)", l, t, w, h))
click <- function() ev(sprintf("(()=>{const b=%s;if(!b||b.disabled)return false;b.click();return true})()", BTN_FRAME))
step <- function(name, geom, want) {
  do.call(set_pane, as.list(geom))
  ok <- wait_label(want)
  chk(sprintf("%s -> %s", name, want), ok, paste0("label=", label() %||% "<none>"))
}

invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d/gate/ide.html", port)))
chk("addin page mounts in the Viewer frame",
    waitf("(()=>{try{return !!document.getElementById('viewer').contentDocument.querySelector('.aui-lexical-input[contenteditable=true]')}catch(e){return false}})()", 60))
chk("fullscreen button present", waitf(sprintf("(()=>{try{return !!%s}catch(e){return false}})()", BTN_FRAME), 20))
chk("state is read from the IDE layout", identical(src(), "layout"), paste0("source=", src() %||% "<none>"))
chk("normal pane 675x570 says Fullscreen", wait_label("Fullscreen"), paste0("label=", label() %||% "<none>"))

# RStudio's own controls (sizes from a real RStudio 2026.10.1).
step("pane zoomed by Ctrl+Shift+9 / View > Panes (1481x876)", c(11, 0, 1481, 876), "Exit fullscreen")
step("Ctrl+Shift+0 / Show All Panes (675x570)", c(809, 306, 675, 570), "Fullscreen")
step("pane's own vertical Maximize (675x842)", c(809, 34, 675, 842), "Fullscreen")
step("column splitter dragged far left (1458x570)", c(26, 306, 1458, 570), "Fullscreen")
step("Viewer in the Sidebar (400x876)", c(0, 0, 400, 876), "Fullscreen")
step("Sidebar's Maximize / layoutZoomSidebar (1469x876)", c(0, 0, 1469, 876), "Exit fullscreen")
step("Sidebar's Restore (400x876)", c(0, 0, 400, 876), "Fullscreen")

# Our button: R's reply alone does not flip the label; the layout does.
chk("click Fullscreen", isTRUE(click()))
t0 <- Sys.time(); while (!length(actions()) && Sys.time() - t0 < 10) Sys.sleep(0.2)
chk("R received action zoom", identical(actions(), "zoom"), paste(actions(), collapse = ","))
Sys.sleep(1.5)
chk("label waits for the layout after the reply", identical(label(), "Fullscreen"), paste0("label=", label() %||% "<none>"))
step("RStudio zooms the Sidebar (1469x876)", c(0, 0, 1469, 876), "Exit fullscreen")
chk("click Exit fullscreen", waitf(sprintf("(()=>{const b=%s;return !!b&&!b.disabled})()", BTN_FRAME), 10) && isTRUE(click()))
t0 <- Sys.time(); while (length(actions()) < 2L && Sys.time() - t0 < 10) Sys.sleep(0.2)
chk("R received action restore", identical(actions(), c("zoom", "restore")), paste(actions(), collapse = ","))
step("RStudio restores the Sidebar (400x876)", c(0, 0, 400, 876), "Fullscreen")

# Hidden pane (sidebar hidden): no verdict, the label stays; shown zoomed again: follows.
step("zoomed again (1469x876)", c(0, 0, 1469, 876), "Exit fullscreen")
invisible(ev("document.getElementById('wf').style.display='none'; true")); Sys.sleep(1)
chk("hidden pane keeps the label", identical(label(), "Exit fullscreen"), paste0("label=", label() %||% "<none>"))
step("shown again at normal size (400x876)", c(0, 0, 400, 876), "Fullscreen")

# No readable parent (top-level page): the page keeps its own state as before.
invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)))
TOP <- "document.querySelector('[data-slot=aui_viewer_zoom]')"
chk("top-level page: button present", waitf(sprintf("!!%s", TOP), 60))
chk("top-level page: local state", identical(ev(sprintf("%s.dataset.zoomSource", TOP)), "local"))
invisible(ev(sprintf("%s.click(); true", TOP)))
chk("top-level page: reply flips to Exit fullscreen",
    waitf(sprintf("%s.getAttribute('aria-label')==='Exit fullscreen'", TOP), 10),
    paste0("label=", ev(sprintf("%s.getAttribute('aria-label')", TOP)) %||% "<none>"))
chk("top-level page: R received a third action (zoom)", identical(actions(), c("zoom", "restore", "zoom")),
    paste(actions(), collapse = ","))

chk("0 console errors / exceptions", length(errors) == 0L, paste(utils::head(errors, 3), collapse = " | "))
if (length(fail)) {
  cat("APP OUTPUT:\n", utils::tail(c(readLines(file.path(work, "app.out"), warn = FALSE),
                                    readLines(file.path(work, "app.err"), warn = FALSE)), 30), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("VIEWER_ZOOM_SYNC_DONE\n")

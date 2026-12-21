#!/usr/bin/env Rscript
# Plan 188 real-RStudio gate (OPT-024): the Viewer "Fullscreen / Exit fullscreen" button.
#
# Starts a private standalone RStudio (user-level skill ~/.claude/skills/rstudio-ide-verify,
# RSTUDIO_IDE_HELPER overrides the helper path), launches the Claude Code addin from the Console
# the way users do (claude_addin(viewer = "pane", prewarm = FALSE) -> Background Job), opens the
# Job's app page in a second tab (standalone sessions have no rserver proxy, so the Viewer itself
# cannot render the app; the pane still exists and is what the commands act on), clicks the button
# and asserts in the IDE DOM that the Viewer pane is zoomed, then restored to its previous size.
# Also: tooltips name the RStudio shortcuts shown in View > Panes; 0 app console errors.
# The IDE tab is brought to the front before each click: a background headless tab throttles the
# IDE client, which then answers the Job's rstudioapi IPC and applies the layout tens of seconds
# late (a harness artefact; in RStudio the Viewer lives inside the visible IDE page).
#
# No AI prompts. Temp HOME / SHINYASSISTANTUI_HOME / CLAUDE_CONFIG_DIR: no user data is read or
# written. Library: AUI_LIB (default: the first library path, the Home install).
# Run: timeout 400s Rscript tests/verify/verify_viewer_fullscreen.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({ library(jsonlite) })
source(Sys.getenv("RSTUDIO_IDE_HELPER", path.expand("~/.claude/skills/rstudio-ide-verify/scripts/rstudio_ide.R")))

lib <- Sys.getenv("AUI_LIB", .libPaths()[[1]])
pkg <- find.package("shinyAssistantUI", lib.loc = lib)
cat("INSTALL=", pkg, " VERSION=", as.character(packageVersion("shinyAssistantUI", lib.loc = lib)), "\n", sep = "")

root <- tempfile("aui-viewer-zoom-"); dir.create(root)
home <- file.path(root, "home"); dir.create(home)
out <- Sys.getenv("IDE_OUT", file.path(root, "evidence")); dir.create(out, showWarnings = FALSE, recursive = TRUE)
keep_out <- nzchar(Sys.getenv("IDE_OUT"))

checks <- 0L; failures <- character()
chk <- function(label, ok, detail = NULL) {
  checks <<- checks + 1L
  cat(sprintf("[%s] %s\n", if (isTRUE(ok)) "PASS" else "FAIL", label))
  if (!isTRUE(ok)) {
    failures <<- c(failures, label)
    if (!is.null(detail)) cat("  detail: ", substr(toJSON(detail, auto_unbox = TRUE), 1, 800), "\n", sep = "")
  }
  invisible(isTRUE(ok))
}

ide <- rstudio_ide_start(env = c(
  R_LIBS_USER = paste(unique(c(lib, .libPaths())), collapse = ":"),
  HOME = home,
  SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"),
  CLAUDE_CONFIG_DIR = file.path(home, ".claude"),
  CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1"
))
tab <- NULL
# Top-level on.exit() does not run in an Rscript; a global finalizer runs at exit, also after stop().
cleanup_done <- FALSE
cleanup <- function(...) {
  if (cleanup_done) return(invisible(NULL))
  cleanup_done <<- TRUE
  if (!is.null(tab)) try(tab$close(), silent = TRUE)
  stopped <- rstudio_ide_stop(ide)
  cat("IDE_STOPPED_CLEAN=", stopped, "\n", sep = "")
  if (!keep_out) unlink(root, recursive = TRUE)
}
reg.finalizer(globalenv(), cleanup, onexit = TRUE)

ev <- function(js) tryCatch(ide$browser$Runtime$evaluate(js, returnByValue = TRUE, timeout_ = 20)$result$value,
                            error = function(e) NULL)
VIEWER <- paste0("(()=>{const f=[...document.querySelectorAll('iframe')].find(f=>f.title==='Viewer Pane');",
                 "if(!f)return null;const r=f.getBoundingClientRect();",
                 "return {w:Math.round(r.width),h:Math.round(r.height),win:innerWidth}})()")
viewer_geom <- function() ev(VIEWER)
wait_geom <- function(pred, secs = 20) {
  deadline <- Sys.time() + secs
  repeat {
    g <- viewer_geom()
    if (!is.null(g) && isTRUE(pred(g))) return(g)
    if (Sys.time() > deadline) return(g)
    Sys.sleep(0.4)
  }
}
tab_val <- function(js) tryCatch(tab$Runtime$evaluate(js, returnByValue = TRUE, timeout_ = 20)$result$value,
                                 error = function(e) NULL)
tab_wait <- function(js, secs = 30) {
  deadline <- Sys.time() + secs
  while (Sys.time() < deadline) {
    if (isTRUE(tab_val(js))) return(TRUE)
    Sys.sleep(0.3)
  }
  FALSE
}
tab_click <- function(sel) {
  p <- tab_val(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return null;const r=e.getBoundingClientRect();return {x:r.left+r.width/2,y:r.top+r.height/2}})()",
                       toJSON(sel, auto_unbox = TRUE)))
  if (is.null(p)) return(FALSE)
  tab$Input$dispatchMouseEvent(type = "mouseMoved", x = p$x, y = p$y)
  tab$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
  tab$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
  TRUE
}

version <- rstudio_ide_run(ide, 'cat("CASE_LIB", as.character(packageVersion("shinyAssistantUI")), "\\n")', until = "CASE_LIB")
cat(version, "\n")
rstudio_ide_run(ide, 'shinyAssistantUI::claude_addin(viewer = "pane", prewarm = FALSE); cat("CASE_CALLED\\n")',
                until = "CASE_CALLED", secs = 120)
port <- rstudio_ide_wait_job_port(ide, secs = 150)
cat("JOB_PORT=", port, "\n", sep = "")
normal <- wait_geom(function(g) g$w > 100)
chk("Viewer pane is shown by the Background Job", !is.null(normal) && normal$w > 100 && normal$w < 0.8 * normal$win, normal)

tab <- rstudio_ide_open_app(ide, port)
app_errors <- new.env(parent = emptyenv()); app_errors$items <- character()
tab$Runtime$enable()
tab$Runtime$consoleAPICalled(callback_ = function(m) if (identical(m$type, "error"))
  app_errors$items <- c(app_errors$items, substr(paste(vapply(m$args, function(a) as.character(a$value %||% a$description %||% ""), ""), collapse = " "), 1, 300)))
tab$Runtime$exceptionThrown(callback_ = function(m)
  app_errors$items <- c(app_errors$items, substr(m$exceptionDetails$exception$description %||% m$exceptionDetails$text %||% "", 1, 300)))
tab$Page$reload()
chk("addin page mounts (composer)", tab_wait("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 90))
chk("fullscreen button present", tab_wait("!!document.querySelector('[data-slot=aui_viewer_zoom]')", 20))
btn <- tab_val(paste0("(()=>{const b=document.querySelector('[data-slot=aui_viewer_zoom]');if(!b)return null;",
                      "const r=b.getBoundingClientRect(),s=document.querySelector('[data-slot=aui_thread_sidebar]');",
                      "const send=document.querySelector('.aui-composer-send,.aui-composer-cancel'),c=send&&send.getBoundingClientRect();",
                      "return {label:b.getAttribute('aria-label'),title:b.title,zoomed:b.dataset.zoomed,inSidebar:!!(s&&s.contains(b)),",
                      "nearComposer:!!c&&Math.abs(c.top-r.top)<120}})()"))
chk("button says Fullscreen with the zoom shortcut", identical(btn$label, "Fullscreen") &&
      grepl("Ctrl+Shift+9", btn$title, fixed = TRUE) && identical(btn$zoomed, "false"), btn)
chk("button sits in the sidebar header, away from the composer", isTRUE(btn$inSidebar) && !isTRUE(btn$nearComposer), btn)
rstudio_ide_shot(ide, file.path(out, "01-ide-normal.png"))

ide$browser$Page$bringToFront()
tab_click("[data-slot=aui_viewer_zoom]")
chk("button flips to Exit fullscreen", tab_wait("document.querySelector('[data-slot=aui_viewer_zoom]')?.dataset.zoomed==='true'", 45))
zoomed <- wait_geom(function(g) g$w > 0.9 * g$win)
rstudio_ide_shot(ide, file.path(out, "02-ide-zoomed.png"))
chk("IDE: Viewer pane is zoomed to the full width", !is.null(zoomed) && zoomed$w > 0.9 * zoomed$win &&
      zoomed$h >= normal$h, list(normal = normal, zoomed = zoomed))
exit <- tab_val("(()=>{const b=document.querySelector('[data-slot=aui_viewer_zoom]');return {label:b.getAttribute('aria-label'),title:b.title}})()")
chk("Exit button names the restore shortcut", identical(exit$label, "Exit fullscreen") &&
      grepl("Ctrl+Shift+0", exit$title, fixed = TRUE), exit)

ide$browser$Page$bringToFront()
tab_click("[data-slot=aui_viewer_zoom]")
chk("button flips back to Fullscreen", tab_wait("document.querySelector('[data-slot=aui_viewer_zoom]')?.dataset.zoomed==='false'", 45))
restored <- wait_geom(function(g) abs(g$w - normal$w) <= 2 && abs(g$h - normal$h) <= 2)
rstudio_ide_shot(ide, file.path(out, "03-ide-restored.png"))
chk("IDE: Viewer pane restored to its previous size", !is.null(restored) &&
      abs(restored$w - normal$w) <= 2 && abs(restored$h - normal$h) <= 2, list(normal = normal, restored = restored))

# Shortcuts in the tooltips match the IDE's own View > Panes menu.
menu_click <- function(text) {
  p <- ev(sprintf(paste0("(()=>{const e=[...document.querySelectorAll('td,div,span')].filter(e=>e.childElementCount===0&&",
                         "e.innerText&&e.innerText.trim()===%s).find(e=>e.getBoundingClientRect().width>0);if(!e)return null;",
                         "const r=e.getBoundingClientRect();return {x:r.left+r.width/2,y:r.top+r.height/2}})()"),
                  toJSON(text, auto_unbox = TRUE)))
  if (!is.list(p)) return(FALSE)
  b <- ide$browser$Input
  b$dispatchMouseEvent(type = "mouseMoved", x = p$x, y = p$y)
  b$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
  b$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
  TRUE
}
menu_click("View"); Sys.sleep(1.2); menu_click("Panes"); Sys.sleep(0.8)
ide$browser$Input$dispatchKeyEvent(type = "keyDown", key = "ArrowRight", code = "ArrowRight", windowsVirtualKeyCode = 39L)
ide$browser$Input$dispatchKeyEvent(type = "keyUp", key = "ArrowRight", code = "ArrowRight", windowsVirtualKeyCode = 39L)
Sys.sleep(1.2)
menu <- ev("document.body.innerText.split('\\n').filter(t=>/^\\s*(Zoom Viewer|Show All Panes)\\b/.test(t)).map(t=>t.replace(/\\s+/g,' ').trim())")
ide$browser$Input$dispatchKeyEvent(type = "keyDown", key = "Escape", code = "Escape", windowsVirtualKeyCode = 27L)
menu <- unlist(menu)
chk("IDE menu: Zoom Viewer is Ctrl+Shift+9 and Show All Panes is Ctrl+Shift+0",
    any(menu == "Zoom Viewer Ctrl+Shift+9") && any(menu == "Show All Panes Ctrl+Shift+0"), menu)

chk("0 app console errors / exceptions", length(app_errors$items) == 0L, app_errors$items)
cat("EVIDENCE=", if (keep_out) out else "<removed>", "\n", sep = "")
cleanup()
if (length(failures)) stop("Viewer fullscreen verification failed: ", paste(failures, collapse = "; "), call. = FALSE)
cat("VIEWER_FULLSCREEN_VERIFY_DONE checks=", checks, "\n", sep = "")

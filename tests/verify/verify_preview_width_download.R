# 0.5.8.9035 gate: the Files tab opens at a computed width, and its header downloads
# the previewed file. Installed package + headless Chromium; no CLI, no provider (the
# handler never runs). Files are opened from the Project tab of a synthetic project in
# a temporary HOME.
#   AUI_SOURCE_ROOT=<tree> Rscript tests/verify/verify_preview_width_download.R
#   AUI_SHOTS=/tmp/aui-9035-shots ...
# Width: for window widths 840 / 1000 / 1280 (sidebar 200 px) / 1920 / 2560 the drawer
# is clamp(root x 50%, 520, min(root x 60%, 960, root - sidebar - 480)), or the usual
# width when that is below 520; the chat column keeps >= 480 px; collapsing the sidebar
# re-measures; a drag lasts until the next Preview or until the drawer closes; double
# click goes back; the Project tab keeps its own width; nothing is stored.
# Download: the header link (aria-label "Download file") makes Chromium download the
# file (Browser.setDownloadBehavior + downloadProgress "completed", same bytes) and the
# page stays; no link for a sensitive file; a changed token, another session's token
# and an ended session's link are refused; the reply carries no file content.
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x) || !length(x) || is.na(x[1])) y else x
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
root <- normalizePath(tempfile("preview-width-download-"), mustWork = FALSE); dir.create(root, mode = "0700")
root <- normalizePath(root)
project <- file.path(root, "demo_app")
dir.create(file.path(project, "output"), recursive = TRUE)
csv_file <- file.path(project, "output", "adsl_diff.csv")
writeLines(c("USUBJID,AGE", sprintf("SUBJ-%05d,%d", 1:20000, 20000:1)), csv_file)
bin_file <- file.path(project, "output", "model.rds")
saveRDS(list(a = 1:1000, b = letters), bin_file)
pem_file <- file.path(project, "server.pem")  # sensitive by extension
writeLines("-----BEGIN PRIVATE KEY-----", pem_file)
downloads <- file.path(root, "downloads"); dir.create(downloads)
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(root, project, port) {
  `%||%` <- function(x, y) if (is.null(x) || !length(x) || (length(x) == 1L && is.na(x))) y else x
  fixture_project <- project
  Sys.setenv(HOME = root, SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
  message("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=", packageVersion("shinyAssistantUI"))
  testthat::local_mocked_bindings(
    navigateToFile = function(file, line = -1L, ...) invisible(NULL),
    getSourceEditorContext = function(...) list(path = ""),
    .package = "rstudioapi"
  )
  ui <- bslib::page_fillable(padding = 0, tags$head(tags$link(rel = "icon", href = "data:,")),
                             assistantUIOutput("chat", height = "100vh"))
  server <- function(input, output, session) {
    assistantUIServer(
      "chat", handler = function(...) NULL, working_dir = project, show_thread_list = TRUE,
      on_open_file = function(path, line = NULL, ...) shinyAssistantUI:::.addin_open_file(path, line, project),
      file_preview_reader = function(path, thread_id = NULL, project = NULL, cursor = NULL) {
        shinyAssistantUI:::.file_preview_read(path, project %||% fixture_project, cursor = cursor)
      },
      project_tree_reader = function(op, path = "", cursor = NULL, show_hidden = FALSE, query = NULL,
                                     thread_id = NULL, project = NULL) {
        shinyAssistantUI:::.project_tree_list(project %||% fixture_project, path, cursor = cursor, show_hidden = show_hidden)
      }
    )
  }
  runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, project = project, port = port), supervise = TRUE, stderr = stderr,
stdout = file.path(root, "app.out"))
b <- NULL; b2 <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit({ try(b2$close(), silent = TRUE); cleanup(); unlink(root, recursive = TRUE) }, add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok); cat(sprintf("[%s] %-72s %s\n", if (ok) "PASS" else "FAIL", name, paste(detail, collapse = " ")))
  if (!ok) fail <<- c(fail, name)
}
for (i in 1:300) {
  if (!app$is_alive() || (file.exists(stderr) && any(grepl("Listening on", readLines(stderr, warn = FALSE), fixed = TRUE)))) break
  Sys.sleep(0.1)
}
cat(grep("INSTALL=", readLines(stderr, warn = FALSE), value = TRUE), sep = "\n")
if (!app$is_alive()) { cat(readLines(stderr, warn = FALSE), sep = "\n"); stop("app did not start") }
chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
b <- ChromoteSession$new(width = 1920, height = 900)
errs <- character()
invisible(b$Runtime$enable())
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, m$exceptionDetails$text %||% "exception"))
q <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
ev_in <- function(s, js) tryCatch(s$Runtime$evaluate(js, returnByValue = TRUE, awaitPromise = TRUE)$result$value, error = function(e) NULL)
ev <- function(js) ev_in(b, js)
waitf <- function(js, secs = 20, s = b) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev_in(s, js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
shot <- function(name) if (nzchar(shots)) writeBin(base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
click_in <- function(s, sel) isTRUE(ev_in(s, sprintf("(()=>{const e=document.querySelector(%s);if(!e)return false;e.scrollIntoView({block:'center'});e.click();return true})()", q(sel))))
click_sel <- function(sel) click_in(b, sel)
rel <- function(path) substring(path, nchar(project) + 2L)
row <- function(path) sprintf("[data-slot=aui_project_row][data-path=%s]", q(path))
tab_on <- function(tab) sprintf("document.querySelector('[data-slot=aui_inspector]')?.dataset.tab===%s", q(tab))
FT <- "[data-slot=aui_files_tab]"
open_project_tab <- function(s = b) {
  if (!isTRUE(ev_in(s, "!!document.querySelector('[data-slot=aui_inspector]')"))) click_in(s, "[data-slot=aui_inspector_toggle]")
  waitf("!!document.querySelector('[data-slot=aui_inspector_tab][data-tab=project]')", 10, s) &&
    click_in(s, "[data-slot=aui_inspector_tab][data-tab=project]") && waitf(tab_on("project"), 5, s)
}
preview <- function(path, s = b) {
  if (!open_project_tab(s)) return(FALSE)
  parts <- strsplit(rel(path), "/", fixed = TRUE)[[1]]
  if (length(parts) > 1L) for (i in seq_len(length(parts) - 1L)) {
    dir <- paste(parts[seq_len(i)], collapse = "/")
    if (!waitf(sprintf("!!document.querySelector(%s)", q(row(dir))), 10, s)) return(FALSE)
    if (!isTRUE(ev_in(s, sprintf("document.querySelector(%s)?.getAttribute('aria-expanded')==='true'", q(row(dir)))))) click_in(s, row(dir))
  }
  waitf(sprintf("!!document.querySelector(%s)", q(row(rel(path)))), 10, s) && click_in(s, row(rel(path))) &&
    waitf(tab_on("files"), 10, s) &&
    waitf(sprintf("document.querySelector('%s [data-slot=aui_files_path]')?.title===%s&&!document.querySelector('%s')?.innerText.includes('Reading')", FT, q(path), FT), 15, s)
}
# Root, sidebar, drawer and chat column widths (after the width transition settles).
layout <- function() {
  Sys.sleep(0.45)
  ev("(()=>{const r=document.querySelector('.aui-root');if(!r)return null;const kids=[...r.children];
    const w=e=>e?Math.round(e.getBoundingClientRect().width):0;
    const side=kids.find(e=>e.dataset.slot==='aui_thread_sidebar');const d=kids.find(e=>e.dataset.slot==='aui_inspector');
    const others=kids.filter(e=>e!==side&&e!==d&&getComputedStyle(e).position!=='absolute'&&w(e)>0);
    const chat=others.length?Math.max(...others.map(w)):0;
    return {root:w(r),sidebar:side&&getComputedStyle(side).position!=='absolute'?w(side):0,drawer:w(d),chat,
      mode:d?.dataset.mode||null,filesWidth:d?.dataset.filesWidth||null,tab:d?.dataset.tab||null,
      transition:d?getComputedStyle(d).transitionProperty+' '+getComputedStyle(d).transitionDuration:''}})()")
}
expected <- function(rootw, side) {
  max <- min(rootw * 0.6, 960, rootw - side - 480)
  w <- floor(min(max(rootw * 0.5, 520), max))
  if (w >= 520) w else NA_real_
}
set_window <- function(width) {
  b$Emulation$setDeviceMetricsOverride(width = width, height = 900, deviceScaleFactor = 1, mobile = FALSE)
  Sys.sleep(0.6)
}
close_drawer <- function() click_sel("[data-slot=aui_inspector_close]") && waitf("!document.querySelector('[data-slot=aui_inspector]')", 5)

invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d/", port), timeout_ = 60)); invisible(b$Page$loadEventFired(timeout_ = 60))
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
chk("sidebar shows", waitf("!!document.querySelector('.aui-root > [data-slot=aui_thread_sidebar]')", 10))

# ── width ────────────────────────────────────────────────────────────────────
widths <- list()
for (case in list(list(w = 840, side = NULL), list(w = 1000, side = NULL), list(w = 1280, side = 200),
                  list(w = 1920, side = NULL), list(w = 2560, side = NULL))) {
  # Sidebar: 200 px for the 1280 case, collapsed otherwise (the formula's "sidebar" is 0).
  ev("localStorage.removeItem('aui-panel-width:v1:sidebar');true")
  if (!is.null(case$side)) ev(sprintf("localStorage.setItem('aui-panel-width:v1:sidebar','%d');true", case$side))
  invisible(b$Page$reload()); invisible(b$Page$loadEventFired(timeout_ = 60))
  waitf("!!document.querySelector('[contenteditable=true]')", 40)
  set_window(case$w)
  has_side <- isTRUE(ev("!!document.querySelector('.aui-root > [data-slot=aui_thread_sidebar]')"))
  if (is.null(case$side) && has_side) { click_sel("[data-slot=aui_thread_sidebar] [data-slot=aui_sidebar_toggle]"); Sys.sleep(0.4) }
  if (!is.null(case$side) && !has_side) { click_sel("[data-slot=aui_sidebar_toggle]"); Sys.sleep(0.4) }
  ok <- preview(csv_file)
  l <- layout()
  want <- expected(l$root, l$sidebar)
  widths[[length(widths) + 1L]] <- c(window = case$w, l[c("root", "sidebar", "drawer", "chat")])
  label <- sprintf("window %d: root %s sidebar %s -> drawer %s, chat %s (%s)", case$w, l$root, l$sidebar, l$drawer, l$chat, l$mode)
  if (is.na(want)) {
    chk(sprintf("%d: 520 px does not fit, usual width kept", case$w),
        ok && is.null(l$filesWidth) && l$drawer < 520, label)
  } else {
    chk(sprintf("%d: drawer = computed width %d, chat >= 480", case$w, want),
        ok && identical(l$filesWidth, "computed") && abs(l$drawer - want) <= 1 && l$chat >= 479, label)
  }
  shot(sprintf("01-width-%d", case$w))
  close_drawer()
}

# Sidebar collapse re-measures (1280, sidebar 200): 600 -> 640.
ev("localStorage.setItem('aui-panel-width:v1:sidebar','200');true")
invisible(b$Page$reload()); invisible(b$Page$loadEventFired(timeout_ = 60))
waitf("!!document.querySelector('[contenteditable=true]')", 40)
set_window(1280)
if (!isTRUE(ev("!!document.querySelector('.aui-root > [data-slot=aui_thread_sidebar]')"))) click_sel("[data-slot=aui_sidebar_toggle]")
preview(csv_file)
before <- layout()
click_sel("[data-slot=aui_thread_sidebar] [data-slot=aui_sidebar_toggle]")
after <- layout()
chk("collapsing the sidebar re-measures the Files width", after$sidebar == 0 && abs(after$drawer - expected(after$root, 0)) <= 1,
    sprintf("%s -> %s px", before$drawer, after$drawer))
chk("the Files width eases (transition on width)", grepl("width", after$transition), after$transition)

# Drag, then Preview again / close and reopen / double click: back to the computed width.
set_window(1920)
preview(csv_file)
base <- layout()
drag_by <- function(dx) {
  r <- ev("(()=>{const e=document.querySelector('[data-slot=aui_inspector_resizer]').getBoundingClientRect();return {x:e.left+e.width/2,y:e.top+e.height/2}})()")
  b$Input$dispatchMouseEvent(type = "mouseMoved", x = r$x, y = r$y)
  b$Input$dispatchMouseEvent(type = "mousePressed", x = r$x, y = r$y, button = "left", clickCount = 1)
  for (k in 1:5) b$Input$dispatchMouseEvent(type = "mouseMoved", x = r$x - dx * k / 5, y = r$y, button = "left", buttons = 1)
  b$Input$dispatchMouseEvent(type = "mouseReleased", x = r$x - dx, y = r$y, button = "left", clickCount = 1)
  Sys.sleep(0.3)
}
drag_by(-200)  # narrower by 200 px
dragged <- layout()
chk("a drag changes the Files width", identical(dragged$filesWidth, "dragged") && abs(dragged$drawer - (base$drawer - 200)) <= 4,
    sprintf("%s -> %s", base$drawer, dragged$drawer))
chk("a Files drag is not stored", isTRUE(ev("!Object.keys(localStorage).some(k=>k.startsWith('aui-panel-width:v1:inspector'))")))
preview(file.path(project, "output", "model.rds"))
again <- layout()
chk("Preview again: back to the computed width", identical(again$filesWidth, "computed") && abs(again$drawer - base$drawer) <= 1,
    sprintf("%s px", again$drawer))
drag_by(-200)
close_drawer()
click_sel("[data-slot=aui_inspector_toggle]"); waitf(tab_on("files"), 5)
reopened <- layout()
chk("closing the drawer drops the drag", identical(reopened$filesWidth, "computed") && abs(reopened$drawer - base$drawer) <= 1,
    sprintf("%s px", reopened$drawer))
drag_by(-200)
r <- ev("(()=>{const e=document.querySelector('[data-slot=aui_inspector_resizer]').getBoundingClientRect();return {x:e.left+e.width/2,y:e.top+e.height/2}})()")
b$Input$dispatchMouseEvent(type = "mousePressed", x = r$x, y = r$y, button = "left", clickCount = 1)
b$Input$dispatchMouseEvent(type = "mouseReleased", x = r$x, y = r$y, button = "left", clickCount = 1)
b$Input$dispatchMouseEvent(type = "mousePressed", x = r$x, y = r$y, button = "left", clickCount = 2)
b$Input$dispatchMouseEvent(type = "mouseReleased", x = r$x, y = r$y, button = "left", clickCount = 2)
reset <- layout()
chk("double click on the edge: computed width", identical(reset$filesWidth, "computed") && abs(reset$drawer - base$drawer) <= 1,
    sprintf("%s px", reset$drawer))
click_sel("[data-slot=aui_inspector_tab][data-tab=project]"); waitf(tab_on("project"), 5)
project_tab <- layout()
chk("the Project tab keeps its own width", is.null(project_tab$filesWidth) && project_tab$drawer != base$drawer,
    sprintf("%s px", project_tab$drawer))
click_sel("[data-slot=aui_inspector_tab][data-tab=activity]"); waitf(tab_on("activity"), 5)
chk("the Activity tab keeps 360 px", abs(layout()$drawer - 360) <= 1)

# ── download ─────────────────────────────────────────────────────────────────
done <- list(); begun <- list()
browser <- b$parent
browser$Browser$setDownloadBehavior(behavior = "allowAndName", downloadPath = downloads, eventsEnabled = TRUE)
browser$Browser$downloadWillBegin(callback_ = function(m) begun[[length(begun) + 1L]] <<- m)
browser$Browser$downloadProgress(callback_ = function(m) if (identical(m$state, "completed")) done[[length(done) + 1L]] <<- m)
chk("preview the CSV", preview(csv_file))
DL <- sprintf("%s [data-slot=aui_files_download]", FT)
chk("Download file link sits in the header with Open in RStudio",
    isTRUE(ev(sprintf("(()=>{const a=document.querySelector(%s);return !!a&&a.getAttribute('aria-label')==='Download file'&&a.tagName==='A'&&a.hasAttribute('download')&&!!a.parentElement.querySelector('[data-slot=aui_file_open_rstudio]')})()", q(DL)))))
chk("no download control on chat file cards", isTRUE(ev("!document.querySelector('[data-slot=aui_turn_files] [data-slot=aui_files_download]')")))
url <- ev(sprintf("document.querySelector(%s)?.getAttribute('href')", q(DL))) %||% ""
chk("the link is a session data object with a token", grepl("^session/[^/]+/dataobj/[^?]+\\?.*&token=[0-9a-f]{32}$", url), url)
ev("window.__auiStay='yes';true")
pos <- ev(sprintf("(()=>{const e=document.querySelector(%s).getBoundingClientRect();return {x:e.left+e.width/2,y:e.top+e.height/2}})()", q(DL)))
b$Input$dispatchMouseEvent(type = "mousePressed", x = pos$x, y = pos$y, button = "left", clickCount = 1)
b$Input$dispatchMouseEvent(type = "mouseReleased", x = pos$x, y = pos$y, button = "left", clickCount = 1)
# Browser-level events are handled only while chromote waits on the browser connection.
for (i in 1:100) { if (length(done)) break; try(browser$Browser$getVersion(timeout_ = 2), silent = TRUE); Sys.sleep(0.2) }
got <- if (length(done)) file.path(downloads, done[[1]]$guid) else ""
chk("Chromium downloads the file (downloadProgress completed)", length(done) == 1L,
    if (length(begun)) begun[[1]]$suggestedFilename else "no download")
chk("suggested name is the file name", length(begun) && identical(begun[[1]]$suggestedFilename, basename(csv_file)))
chk("same bytes as the file", nzchar(got) && file.exists(got) && identical(unname(tools::md5sum(got)), unname(tools::md5sum(csv_file))),
    if (nzchar(got) && file.exists(got)) paste(file.size(got), "bytes") else "")
chk("the page stays (no navigation)", identical(ev("window.__auiStay"), "yes"))
fetch_status <- function(s, u) ev_in(s, sprintf("fetch(%s,{cache:'no-store'}).then(r=>r.status).catch(()=>-1)", q(u)))
chk("fetching the link again works in this session", identical(fetch_status(b, url), 200L))
bad <- sub("token=[0-9a-f]{32}$", paste0("token=", strrep("0", 32)), url)
chk("a changed token is refused (404)", identical(fetch_status(b, bad), 404L))
chk("a binary file gets a link too", preview(bin_file) && waitf(sprintf("!!document.querySelector(%s)", q(DL)), 5))
# A sensitive file is never previewed, so it never gets a link (the R tests check the reply).
open_project_tab()
pem_row <- row(rel(pem_file))
chk("a sensitive file is not previewable, so no link", waitf(sprintf("document.querySelector(%s)?.dataset.sensitive==='true'", q(pem_row)), 10) &&
      click_sel(pem_row) && { Sys.sleep(1); isTRUE(ev(tab_on("project"))) })
# Another session cannot use this session's token, and an ended session serves nothing.
b2 <- b$new_session(width = 1400, height = 900)
invisible(b2$Page$navigate(sprintf("http://127.0.0.1:%d/", port), timeout_ = 60)); invisible(b2$Page$loadEventFired(timeout_ = 60))
waitf("!!document.querySelector('[contenteditable=true]')", 40, b2)
preview(csv_file, b2)
url2 <- ev_in(b2, sprintf("document.querySelector(%s)?.getAttribute('href')", q(DL))) %||% ""
token1 <- sub(".*token=", "", url); token2 <- sub(".*token=", "", url2)
cross <- sub("token=[0-9a-f]{32}$", paste0("token=", token1), url2)
chk("second session gets its own link", nzchar(url2) && !identical(token1, token2))
chk("another session's token is refused (404)", identical(fetch_status(b2, cross), 404L))
try(b$close(), silent = TRUE); b <- NULL
Sys.sleep(2)
chk("an ended session's link is refused", !identical(fetch_status(b2, url), 200L), fetch_status(b2, url))
chk("no page errors", !length(errs), paste(errs, collapse = " | "))
cat("WIDTHS:\n")
for (w in widths) cat(sprintf("  window %4d  root %4d  sidebar %3d  drawer %4d  chat %4d\n", w$window, w$root, w$sidebar, w$drawer, w$chat))
cat(sprintf("\n%d failure(s)\n", length(fail)))
if (length(fail)) quit(status = 1L, save = "no")

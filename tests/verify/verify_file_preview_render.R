# 0.5.8.9030 gate: the Files tab renders files by type. Installed package + headless
# Chromium; no CLI, no provider (the handler never runs). Files are opened from the
# Project tab of a synthetic project in a temporary HOME; rstudioapi::navigateToFile is
# replaced by a recorder.
#   Rscript tests/verify/verify_file_preview_render.R
#   AUI_SHOTS=/tmp/aui-9030-shots Rscript tests/verify/verify_file_preview_render.R
# Checks: HTML opens Rendered in an iframe with sandbox="" and "Scripts off" (its script
# does not run, its CSS applies); "Allow scripts" adds allow-scripts for that file only,
# never same-origin; another file and back turns scripts off again; Source keeps the
# iframe, another file releases it; expand covers the addin root with the same panel
# (same iframe element, same scroll position), Esc closes it, focus returns to the
# expand button and the drawer stays open; Markdown renders without running HTML; PNG
# and SVG through img only; CSV grid with a sticky header and "Showing first 2,000 of
# 2,500 rows"; files over 2 MB show a source head with Open in RStudio; middle-truncated
# path that fits, with the full path on hover and a copy button; no expand button when
# the drawer fills a narrow addin; no reads while idle (no polling).
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x) || !length(x) || is.na(x[1])) y else x
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
root <- normalizePath(tempfile("file-preview-render-"), mustWork = FALSE); dir.create(root, mode = "0700")
root <- normalizePath(root)
project <- file.path(root, "projects", "shared-projects", "team", "MY_PROJECT", "demo_app")
for (d in file.path(project, c("docs/report", "output/figures", "output/diff", "output/listings"))) dir.create(d, recursive = TRUE)
report <- file.path(project, "docs", "report", "20261213_beta_vs_prod_final.html")
writeLines(c("<!doctype html><html><head><style>h1{color:rgb(200, 0, 0)} .tall{height:3000px}</style></head><body>",
             "<h1 id=\"title\">BETA vs PROD summary report</h1>",
             "<script>parent.postMessage('AUI_HTML_SCRIPT_RAN', '*')</script>",
             "<img src=\"missing-relative.png\" alt=\"relative image\">",
             "<div class=\"tall\">synthetic</div></body></html>"), report)
other_html <- file.path(project, "docs", "report", "other.html")
writeLines("<p>other</p><script>parent.postMessage('AUI_OTHER_SCRIPT_RAN', '*')</script>", other_html)
readme <- file.path(project, "README.md")
writeLines(c("# compare_beta_prod", "", "Compares BETA and PROD datasets.", "",
             "<script>parent.AUI_MD_RAN = 1</script>", "",
             "<img src=x onerror=\"parent.AUI_MD_RAN = 1\">", "",
             "| Option | Default |", "|---|---|", "| `keys` | `USUBJID` |"), readme)
png_file <- file.path(project, "output", "figures", "km_overall.png")
grDevices::png(png_file, width = 160, height = 100); graphics::par(mar = c(0, 0, 0, 0)); graphics::plot.new(); graphics::rect(0, 0, 0.5, 1, col = "steelblue"); invisible(grDevices::dev.off())
svg_file <- file.path(project, "output", "figures", "logo.svg")
writeLines('<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"><rect width="40" height="20" fill="#36c"/><script>parent.postMessage("AUI_SVG_SCRIPT_RAN","*")</script></svg>', svg_file)
csv_file <- file.path(project, "output", "diff", "adlb_value_diff.csv")
writeLines(c("USUBJID,PARAMCD,BETA,PROD", sprintf("SUBJ-%04d,ALT,%d.0,%d.0", 1:2500, 1:2500, 1:2500)), csv_file)
big_txt <- file.path(project, "output", "listings", "adlb_listing.txt")
writeLines(sprintf("SUBJ-%06d  ALT  BASELINE  %s", 1:60000, strrep("x", 30)), big_txt)
big_html <- file.path(project, "output", "listings", "big.html")
writeLines(c("<html><body>", sprintf("<p>row %d %s</p>", 1:60000, strrep("y", 30)), "</body></html>"), big_html)
stopifnot(file.size(big_txt) > 2 * 1024^2, file.size(big_html) > 2 * 1024^2)
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(root, project, port) {
  `%||%` <- function(x, y) if (is.null(x) || !length(x) || (length(x) == 1L && is.na(x))) y else x
  fixture_project <- project
  Sys.setenv(HOME = root, SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
  message("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=", packageVersion("shinyAssistantUI"))
  opened <- list(); reads <- list()
  testthat::local_mocked_bindings(
    navigateToFile = function(file, line = -1L, ...) { opened[[length(opened) + 1L]] <<- list(path = file); invisible(NULL) },
    getSourceEditorContext = function(...) list(path = ""),
    .package = "rstudioapi"
  )
  ui <- bslib::page_fluid(tags$head(tags$link(rel = "icon", href = "data:,")),
                          assistantUIOutput("chat", height = "94vh"),
                          div(style = "display:none", textOutput("probe")))
  server <- function(input, output, session) {
    tick <- reactiveVal(0L)
    output$probe <- renderText({ tick(); as.character(jsonlite::toJSON(list(opened = opened, reads = reads), auto_unbox = TRUE, null = "null")) })
    outputOptions(output, "probe", suspendWhenHidden = FALSE)
    assistantUIServer(
      "chat", handler = function(...) NULL, working_dir = project, show_thread_list = TRUE,
      on_open_file = function(path, line = NULL, ...) {
        result <- shinyAssistantUI:::.addin_open_file(path, line, project)
        tick(isolate(tick()) + 1L)
        result
      },
      file_preview_reader = function(path, thread_id = NULL, project = NULL) {
        result <- shinyAssistantUI:::.file_preview_read(path, project %||% fixture_project)
        reads[[length(reads) + 1L]] <<- list(path = path, ok = result$ok, kind = result$kind %||% NA,
                                            render = result$render %||% NA, large = isTRUE(result$large))
        tick(isolate(tick()) + 1L)
        result
      },
      project_tree_reader = function(op, path = "", cursor = NULL, show_hidden = FALSE, query = NULL,
                                     thread_id = NULL, project = NULL) {
        shinyAssistantUI:::.project_tree_list(project %||% fixture_project,
                                              path, cursor = cursor, show_hidden = show_hidden)
      }
    )
  }
  runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, project = project, port = port), supervise = TRUE, stderr = stderr,
stdout = file.path(root, "app.out"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit({ cleanup(); unlink(root, recursive = TRUE) }, add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok); cat(sprintf("[%s] %-72s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
for (i in 1:300) {
  if (!app$is_alive() || (file.exists(stderr) && any(grepl("Listening on", readLines(stderr, warn = FALSE), fixed = TRUE)))) break
  Sys.sleep(0.1)
}
cat(grep("INSTALL=", readLines(stderr, warn = FALSE), value = TRUE), sep = "\n")
chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
b <- ChromoteSession$new(width = 1400, height = 900)
errs <- character()
invisible(b$Runtime$enable())
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, m$exceptionDetails$text %||% "exception"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
q <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
shot <- function(name) if (nzchar(shots)) writeBin(base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
probe <- function() tryCatch(fromJSON(ev("document.getElementById('probe').textContent"), simplifyVector = FALSE), error = function(e) list())
click_sel <- function(sel) isTRUE(ev(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return false;e.scrollIntoView({block:'center'});e.click();return true})()", q(sel))))
key <- function(k, code = k, vk = 27L) {
  b$Input$dispatchKeyEvent(type = "keyDown", key = k, code = code, windowsVirtualKeyCode = vk)
  b$Input$dispatchKeyEvent(type = "keyUp", key = k, code = code, windowsVirtualKeyCode = vk)
}
rel <- function(path) substring(path, nchar(project) + 2L)
row <- function(path) sprintf("[data-slot=aui_project_row][data-path=%s]", q(path))
tab_on <- function(tab) sprintf("document.querySelector('[data-slot=aui_inspector]')?.dataset.tab===%s", q(tab))
FT <- "[data-slot=aui_files_tab]"
open_project_tab <- function() {
  if (!isTRUE(ev("!!document.querySelector('[data-slot=aui_inspector]')"))) click_sel("[data-slot=aui_inspector_toggle]")
  waitf("!!document.querySelector('[data-slot=aui_inspector_tab][data-tab=project]')", 10) &&
    click_sel("[data-slot=aui_inspector_tab][data-tab=project]") && waitf(tab_on("project"), 5)
}
# Open a project file in the Files tab through the tree (expanding its folders).
preview <- function(path) {
  if (!open_project_tab()) return(FALSE)
  parts <- strsplit(rel(path), "/", fixed = TRUE)[[1]]
  if (length(parts) > 1L) for (i in seq_len(length(parts) - 1L)) {
    dir <- paste(parts[seq_len(i)], collapse = "/")
    if (!waitf(sprintf("!!document.querySelector(%s)", q(row(dir))), 10)) return(FALSE)
    if (!isTRUE(ev(sprintf("document.querySelector(%s)?.getAttribute('aria-expanded')==='true'", q(row(dir)))))) click_sel(row(dir))
  }
  waitf(sprintf("!!document.querySelector(%s)", q(row(rel(path)))), 10) && click_sel(row(rel(path))) &&
    waitf(tab_on("files"), 10) &&
    waitf(sprintf("document.querySelector('%s [data-slot=aui_files_path]')?.title===%s&&!document.querySelector('%s')?.innerText.includes('Reading')", FT, q(path), FT), 15)
}
pressed <- function() ev(sprintf("document.querySelector('%s [data-slot=aui_files_view][aria-pressed=true]')?.dataset.view||null", FT))
views <- function() unlist(ev(sprintf("[...document.querySelectorAll('%s [data-slot=aui_files_view]')].map(b=>b.dataset.view)", FT)))
frame_js <- sprintf("document.querySelector('%s iframe')", FT)

if (!app$is_alive()) { cat(readLines(stderr, warn = FALSE), sep = "\n"); stop("app did not start") }
invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d/", port), timeout_ = 60)); invisible(b$Page$loadEventFired(timeout_ = 60))
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
ev("window.__msgs=[];window.addEventListener('message',e=>window.__msgs.push(String(e.data)));true")

# HTML report: Rendered first, sandbox="", scripts off, own CSS applies.
chk("open the HTML report from the Project tab", preview(report))
chk("HTML opens on Rendered (no Changes for an unchanged file)", identical(pressed(), "rendered") && identical(views(), c("rendered", "source")),
    paste(views(), collapse = ","))
chk("iframe has sandbox=\"\" and srcdoc", isTRUE(ev(sprintf("(()=>{const f=%s;return !!f&&f.getAttribute('sandbox')===''&&f.hasAttribute('srcdoc')&&!f.hasAttribute('src')})()", frame_js))))
chk("toolbar says Scripts off", isTRUE(ev(sprintf("document.querySelector('%s [data-slot=aui_files_scripts]')?.innerText.trim()==='Scripts off'", FT))))
chk("report HTML is not in the main document", isTRUE(ev("!document.getElementById('title')")))
Sys.sleep(1.5)
chk("the report's script did not run", !("AUI_HTML_SCRIPT_RAN" %in% unlist(ev("window.__msgs"))))
shot("01-html-rendered")
# Allow scripts: allow-scripts only, still cross-origin to the addin.
chk("Allow scripts", click_sel(sprintf("%s [data-slot=aui_files_scripts_toggle]", FT)) &&
      waitf(sprintf("%s?.getAttribute('sandbox')==='allow-scripts'", frame_js), 5))
chk("with scripts on, the report's script runs", waitf("window.__msgs.includes('AUI_HTML_SCRIPT_RAN')", 10))
chk("never same-origin: the addin cannot read the frame and vice versa",
    isTRUE(ev(sprintf("(()=>{const f=%s;let doc=null;try{doc=f.contentDocument}catch(e){};return doc===null&&!f.getAttribute('sandbox').includes('allow-same-origin')})()", frame_js))))
chk("toolbar says Scripts on for this file", isTRUE(ev(sprintf("document.querySelector('%s [data-slot=aui_files_scripts]')?.innerText.trim()==='Scripts on for this file'", FT))))
chk("another HTML file opens with scripts off", preview(other_html) && waitf(sprintf("%s?.getAttribute('sandbox')===''", frame_js), 5))
Sys.sleep(1)
chk("the other file's script did not run", !("AUI_OTHER_SCRIPT_RAN" %in% unlist(ev("window.__msgs"))))
chk("back to the report: scripts are off again", preview(report) && waitf(sprintf("%s?.getAttribute('sandbox')===''", frame_js), 5))
# Source keeps the iframe (hidden); another file releases it.
ev(sprintf("%s.__auiMark='report';true", frame_js))
chk("Source shows numbered lines", click_sel(sprintf("%s [data-slot=aui_files_view][data-view=source]", FT)) &&
      waitf(sprintf("document.querySelectorAll('%s [data-slot=aui_file_line]').length===5", FT), 5))
chk("the iframe is kept (hidden) while Source shows", isTRUE(ev(sprintf("(()=>{const f=%s;return !!f&&f.__auiMark==='report'&&!!f.closest('[hidden]')})()", frame_js))))
chk("back to Rendered: same iframe", click_sel(sprintf("%s [data-slot=aui_files_view][data-view=rendered]", FT)) &&
      waitf(sprintf("(()=>{const f=%s;return !!f&&f.__auiMark==='report'&&!f.closest('[hidden]')})()", frame_js), 5))

# Expand: same panel over the addin root; iframe element kept; Esc; focus back.
chk("expand button shows in the wide drawer", isTRUE(ev(sprintf("!!document.querySelector('%s [data-slot=aui_files_expand]')", FT))))
ev(sprintf("document.querySelector('%s').__auiMark='panel';true", FT))
chk("expand", click_sel(sprintf("%s [data-slot=aui_files_expand]", FT)) && waitf(sprintf("document.querySelector('%s')?.dataset.expanded==='true'", FT), 5))
cover <- ev(sprintf("(()=>{const p=document.querySelector('%s').getBoundingClientRect(),r=document.querySelector('.aui-root').getBoundingClientRect();return {dx:Math.abs(p.left-r.left)+Math.abs(p.top-r.top)+Math.abs(p.right-r.right)+Math.abs(p.bottom-r.bottom),pw:p.width,rw:r.width}})()", FT))
chk("the expanded panel covers the addin root", isTRUE(cover$dx <= 2), sprintf("delta %s px, %s/%s", cover$dx, cover$pw, cover$rw))
chk("same panel and same iframe element (not remounted)", isTRUE(ev(sprintf("document.querySelector('%s').__auiMark==='panel'&&%s.__auiMark==='report'", FT, frame_js))))
chk("focus moves to the close button", isTRUE(ev("document.activeElement?.dataset.slot==='aui_files_close'")))
chk("Esc hint shows", isTRUE(ev(sprintf("document.querySelector('%s').innerText.includes('to close')", FT))))
shot("02-html-expanded")
key("Escape", "Escape", 27L)
chk("Esc closes the expanded view", waitf(sprintf("!document.querySelector('%s')?.dataset.expanded", FT), 5))
chk("the drawer stays open on the Files tab", isTRUE(ev(tab_on("files"))))
chk("focus returns to the expand button", isTRUE(ev("document.activeElement?.dataset.slot==='aui_files_expand'")))
chk("still the same iframe after closing", isTRUE(ev(sprintf("%s.__auiMark==='report'", frame_js))))

# CSV grid; scroll position survives expand and the close button.
chk("open the CSV", preview(csv_file) && identical(pressed(), "rendered"))
chk("CSV header is sticky", isTRUE(ev(sprintf("getComputedStyle(document.querySelector('%s [data-slot=aui_files_csv] thead')).position==='sticky'", FT))))
chk("CSV shows 2,000 rows", isTRUE(ev(sprintf("document.querySelectorAll('%s [data-slot=aui_files_csv] tbody tr').length===2000", FT))))
chk("CSV says Showing first 2,000 of 2,500 rows", isTRUE(ev(sprintf("document.querySelector('%s [data-slot=aui_files_csv]').innerText.includes('Showing first 2,000 of 2,500 rows')", FT))))
cols <- unlist(ev(sprintf("[...document.querySelectorAll('%s [data-slot=aui_files_csv] thead th')].map(t=>t.innerText)", FT)))
chk("CSV columns", identical(cols, c("#", "USUBJID", "PARAMCD", "BETA", "PROD")), paste(cols, collapse = ","))
ev(sprintf("document.querySelector('%s [data-slot=aui_files_scroll]').scrollTop=900;true", FT)); Sys.sleep(0.3)
top0 <- ev(sprintf("document.querySelector('%s [data-slot=aui_files_scroll]').scrollTop", FT))
click_sel(sprintf("%s [data-slot=aui_files_expand]", FT)); Sys.sleep(0.5)
top1 <- ev(sprintf("document.querySelector('%s [data-slot=aui_files_scroll]').scrollTop", FT))
chk("expanded: scroll position kept", isTRUE(top0 > 500) && isTRUE(abs(top1 - top0) < 2), sprintf("%s -> %s", top0, top1))
sticky <- ev(sprintf("(()=>{const s=document.querySelector('%s [data-slot=aui_files_scroll]').getBoundingClientRect(),h=document.querySelector('%s thead').getBoundingClientRect();return h.top-s.top})()", FT, FT))
chk("expanded: header still sticks at the top", isTRUE(abs(sticky) < 2), sprintf("offset %s px", sticky))
shot("03-csv-expanded")
chk("close button closes", click_sel(sprintf("%s [data-slot=aui_files_close]", FT)) && waitf(sprintf("!document.querySelector('%s')?.dataset.expanded", FT), 5))
top2 <- ev(sprintf("document.querySelector('%s [data-slot=aui_files_scroll]').scrollTop", FT))
chk("after close: scroll position kept", isTRUE(abs(top2 - top0) < 2), sprintf("%s -> %s", top0, top2))

# Markdown, rendered safely.
chk("open README.md", preview(readme) && identical(pressed(), "rendered"))
chk("Markdown heading and table render", waitf(sprintf("document.querySelector('%s [data-slot=aui_files_markdown] h1')?.innerText==='compare_beta_prod'&&!!document.querySelector('%s [data-slot=aui_files_markdown] table')", FT, FT), 10))
chk("Markdown HTML is not inserted", isTRUE(ev(sprintf("(()=>{const m=document.querySelector('%s [data-slot=aui_files_markdown]');return !m.querySelector('script')&&!m.querySelector('img')})()", FT))))
Sys.sleep(0.5)
chk("Markdown HTML did not run", isTRUE(ev("window.AUI_MD_RAN===undefined")))
shot("04-markdown")

# Images.
chk("open the PNG", preview(png_file) && identical(views(), "rendered"))
chk("PNG shows as img with a data URI", waitf(sprintf("(()=>{const i=document.querySelector('%s [data-slot=aui_files_image] img');return !!i&&i.src.startsWith('data:image/png;base64,')&&i.naturalWidth===160})()", FT), 10))
chk("PNG size line", waitf(sprintf("document.querySelector('%s [data-slot=aui_files_image]').innerText.includes('160 × 100 px')", FT), 5))
chk("open the SVG", preview(svg_file))
chk("SVG shows only through img", waitf(sprintf("(()=>{const i=document.querySelector('%s [data-slot=aui_files_image] img');return !!i&&i.src.startsWith('data:image/svg+xml;base64,')&&i.naturalWidth===40&&!document.querySelector('%s [data-slot=aui_files_body] svg:not([aria-hidden])')})()", FT, FT), 10))
Sys.sleep(0.5)
chk("the SVG's script did not run", !("AUI_SVG_SCRIPT_RAN" %in% unlist(ev("window.__msgs"))))
chk("no iframe left after leaving the HTML files", isTRUE(ev(sprintf("!%s", frame_js))))

# Files over 2 MB: source head + Open in RStudio, never rendered.
chk("open the 2+ MB text file", preview(big_txt))
large <- ev(sprintf("document.querySelector('%s [data-slot=aui_files_large]')?.innerText||''", FT))
chk("large text: size and source preview note", grepl("File is [0-9.]+ MB; showing source preview", large) && grepl("of 60,000 lines", large, fixed = TRUE), large)
chk("large text: Open in RStudio next to the note", isTRUE(ev(sprintf("!!document.querySelector('%s [data-slot=aui_files_large] [data-slot=aui_file_open_rstudio]')", FT))))
before <- length(probe()$opened)
chk("Open in RStudio goes through on_open_file", click_sel(sprintf("%s [data-slot=aui_files_large] [data-slot=aui_file_open_rstudio]", FT)) &&
      waitf(sprintf("JSON.parse(document.getElementById('probe').textContent).opened.length>%d", before), 10))
chk("open the 2+ MB HTML file", preview(big_html))
chk("large HTML: no Rendered view and no iframe", identical(views(), "source") && isTRUE(ev(sprintf("!%s&&!!document.querySelector('%s [data-slot=aui_files_large]')", frame_js, FT))),
    paste(views(), collapse = ","))
chk("R marked both large files", all(vapply(Filter(function(r) r$path %in% c(big_txt, big_html), probe()$reads), function(r) isTRUE(r$large), logical(1))))
shot("05-large")

# Path header: middle ellipsis that fits, full path on hover, copy.
chk("back to the report", preview(report))
path <- ev(sprintf("(()=>{const e=document.querySelector('%s [data-slot=aui_files_path]');return {text:e.textContent,title:e.title,fits:e.scrollWidth<=e.clientWidth+1}})()", FT))
chk("path title is the full path", identical(path$title, report))
chk("path is shortened in the middle and keeps the file name",
    grepl("…", path$text, fixed = TRUE) && endsWith(path$text, basename(report)) && isTRUE(path$fits), path$text)
b$Browser$grantPermissions(permissions = list("clipboardReadWrite", "clipboardSanitizedWrite"),
                           origin = sprintf("http://127.0.0.1:%d", port))
chk("copy the path", click_sel(sprintf("%s [data-slot=aui_files_copy]", FT)) &&
      waitf(sprintf("document.querySelector('%s').innerText.includes('Path copied')||document.querySelector('%s').innerText.includes('Path selected')", FT, FT), 5))
copied <- tryCatch(b$Runtime$evaluate("navigator.clipboard.readText().catch(()=>window.getSelection().toString())", awaitPromise = TRUE, returnByValue = TRUE)$result$value, error = function(e) NULL)
chk("the copied (or selected) text is the full path", identical(copied, report), copied %||% "")

# No polling: nothing is read while idle.
n0 <- length(probe()$reads); Sys.sleep(4); n1 <- length(probe()$reads)
chk("no reads while idle", n1 == n0, sprintf("%d -> %d", n0, n1))

# Overlay (520-840 px): the absolute drawer stretches, so the expanded panel still covers the root.
b$Emulation$setDeviceMetricsOverride(width = 720L, height = 900L, deviceScaleFactor = 1, mobile = FALSE)
chk("overlay: drawer is an overlay", waitf("document.querySelector('[data-slot=aui_inspector]')?.dataset.mode==='overlay'", 10))
chk("overlay: expand", click_sel(sprintf("%s [data-slot=aui_files_expand]", FT)) && waitf(sprintf("document.querySelector('%s')?.dataset.expanded==='true'", FT), 5))
cover2 <- ev(sprintf("(()=>{const p=document.querySelector('%s').getBoundingClientRect(),r=document.querySelector('.aui-root').getBoundingClientRect();return Math.abs(p.left-r.left)+Math.abs(p.top-r.top)+Math.abs(p.right-r.right)+Math.abs(p.bottom-r.bottom)})()", FT))
chk("overlay: the expanded panel covers the addin root", isTRUE(cover2 <= 2), sprintf("delta %s px", cover2))
shot("06-overlay-expanded")
key("Escape", "Escape", 27L)
chk("overlay: Esc restores the drawer width", waitf(sprintf("!document.querySelector('%s')?.dataset.expanded&&document.querySelector('[data-slot=aui_inspector]').getBoundingClientRect().width<document.querySelector('.aui-root').getBoundingClientRect().width-50", FT), 5))

# Narrow: the drawer fills the addin, so there is no expand button.
b$Emulation$setDeviceMetricsOverride(width = 480L, height = 900L, deviceScaleFactor = 1, mobile = FALSE)
chk("narrow: drawer fills the addin", waitf("document.querySelector('[data-slot=aui_inspector]')?.dataset.mode==='full'", 10))
chk("narrow: no expand button", waitf(sprintf("!!document.querySelector('%s')&&!document.querySelector('%s [data-slot=aui_files_expand]')", FT, FT), 5))
narrow <- ev(sprintf("(()=>{const e=document.querySelector('%s [data-slot=aui_files_path]');return {text:e.textContent,fits:e.scrollWidth<=e.clientWidth+1,overflow:document.documentElement.scrollWidth>innerWidth+1}})()", FT))
chk("narrow: path re-measured and fits, no page overflow", isTRUE(narrow$fits) && !isTRUE(narrow$overflow) && endsWith(narrow$text, basename(report)), narrow$text)
shot("07-narrow")
b$Emulation$clearDeviceMetricsOverride()

chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) {
  cat("probe:", ev("document.getElementById('probe').textContent"), "\n")
  cat(tail(readLines(stderr, warn = FALSE), 40), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("FILE_PREVIEW_RENDER_DONE\n")

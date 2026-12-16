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
# and SVG through img only; CSV grid (0.5.8.9032): a 2+ MB file shows its first 100
# rows with a sticky header, only rows in view are in the DOM, the next 100 rows are
# read only near the bottom (no duplicate cursor, none while idle), a quoted field
# with a newline survives the page boundary, the filter matches loaded rows only, and
# paging stops at 5,000 rows with "Open in RStudio for the full file"; files over 2 MB show a source head with Open in RStudio; middle-truncated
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
project <- file.path(root, "projects", "shared", "team", "MY_PROJECT", "demo_app")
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
# 0.5.8.9054: fit / 100% sizing (a wide, a tall and a small PNG; an SVG without a size).
fit_png <- function(name, w, h) {
  f <- file.path(project, "output", "figures", name)
  grDevices::png(f, width = w, height = h); graphics::par(mar = c(0, 0, 0, 0)); graphics::plot.new()
  graphics::rect(0, 0, 1, 1, col = "tomato"); invisible(grDevices::dev.off()); f
}
fit_images <- list(wide = list(path = fit_png("wide_1600x300.png", 1600, 300), w = 1600, h = 300),
                   tall = list(path = fit_png("tall_300x1600.png", 300, 1600), w = 300, h = 1600),
                   small = list(path = fit_png("small_40x40.png", 40, 40), w = 40, h = 40))
nosize_svg <- file.path(project, "output", "figures", "nosize.svg")
writeLines('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50"><rect width="100" height="50" fill="#36c"/></svg>', nosize_svg)
csv_file <- file.path(project, "output", "diff", "adlb_value_diff.csv")
csv_rows <- sprintf("SUBJ-%05d,ALT,%d.0,%d.0,note %d", 1:80000, 1:80000, 1:80000, 1:80000)
csv_rows[[150]] <- 'SUBJ-00150,ALT,150.0,150.0,"line A\nline B"'
writeLines(c("USUBJID,PARAMCD,BETA,PROD,NOTE", csv_rows), csv_file)
stopifnot(file.size(csv_file) > 2 * 1024^2)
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
      "chat", working_dir = project, show_thread_list = TRUE,
      # 0.5.8.9040: a reply that names a PNG and a Markdown file as inline code.
      handler = function(message, on_chunk, on_done, ...) {
        on_chunk("Screenshot: `output/figures/km_overall.png`. Notes: `README.md`. INLINE_IMAGE_READY")
        on_done()
      },
      file_reference_resolver = function(path, thread_id = NULL, project = NULL) {
        shinyAssistantUI:::.addin_resolve_file_path(path, project %||% fixture_project)
      },
      on_open_file = function(path, line = NULL, ...) {
        result <- shinyAssistantUI:::.addin_open_file(path, line, project)
        tick(isolate(tick()) + 1L)
        result
      },
      file_preview_reader = function(path, thread_id = NULL, project = NULL, cursor = NULL) {
        started <- Sys.time()
        result <- shinyAssistantUI:::.file_preview_read(path, project %||% fixture_project, cursor = cursor)
        reads[[length(reads) + 1L]] <<- list(path = path, ok = result$ok, kind = result$kind %||% NA,
                                            render = result$render %||% NA, large = isTRUE(result$large),
                                            cursor = cursor %||% NA,
                                            ms = round(as.numeric(difftime(Sys.time(), started, units = "secs")) * 1000, 1))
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

# CSV grid (0.5.8.9032): first 100 rows, windowed, pages near the bottom, filter, 5,000 cap.
CS <- sprintf("%s [data-slot=aui_files_csv_scroll]", FT)
csv_label <- function() ev(sprintf("document.querySelector('%s [data-slot=aui_files_csv_rows]')?.innerText||''", FT))
csv_dom_rows <- function() ev(sprintf("document.querySelectorAll('%s [data-slot=aui_files_csv] tbody tr[data-row]').length", FT))
page_reads <- function() Filter(function(r) identical(r$path, csv_file) && !is.na(r$cursor %||% NA), probe()$reads)
scroll_csv <- function(top) ev(sprintf("(()=>{const s=document.querySelector('%s');s.scrollTop=%s;s.dispatchEvent(new Event('scroll'));return s.scrollTop})()", CS, top))
chk("open the CSV", preview(csv_file) && identical(pressed(), "rendered"))
chk("CSV header is sticky", isTRUE(ev(sprintf("getComputedStyle(document.querySelector('%s [data-slot=aui_files_csv] thead')).position==='sticky'", FT))))
chk("CSV says Showing first 100 of N rows (cheap line count)", grepl("^Showing first 100 of 80,00[0-9] rows$", csv_label()), csv_label())
cols <- unlist(ev(sprintf("[...document.querySelectorAll('%s [data-slot=aui_files_csv] thead th')].map(t=>t.innerText)", FT)))
chk("CSV columns", identical(cols, c("#", "USUBJID", "PARAMCD", "BETA", "PROD", "NOTE")), paste(cols, collapse = ","))
chk("only rows in view are in the DOM", isTRUE(csv_dom_rows() < 100), sprintf("%s rows", csv_dom_rows()))
chk("first read had no cursor", length(page_reads()) == 0L)
scroll_csv(300); Sys.sleep(1)
chk("scrolling away from the bottom reads nothing", length(page_reads()) == 0L)
t0 <- Sys.time()
for (i in 1:5) scroll_csv("s.scrollHeight")
chk("near the bottom: the next 100 rows", waitf(sprintf("document.querySelector('%s [data-slot=aui_files_csv_rows]')?.innerText.startsWith('Showing first 200 ')", FT), 10), csv_label())
first_page_ms <- round(as.numeric(difftime(Sys.time(), t0, units = "secs")) * 1000)
Sys.sleep(0.5)
chk("five scroll events sent one page request", length(page_reads()) == 1L, sprintf("%d requests", length(page_reads())))
csv_idle <- function() waitf(sprintf("!(document.querySelector('%s [data-slot=aui_files_csv_footer]')?.innerText||'').includes('Loading rows')", FT), 10)
# The probe output can trail the last read by one flush: wait until it stops changing.
settled_reads <- function() { n <- -1L; for (i in 1:20) { m <- length(probe()$reads); if (m == n) return(m); n <- m; Sys.sleep(0.5) }; n }
scroll_csv(148 * 22); Sys.sleep(0.4); csv_idle()
cell <- ev(sprintf("document.querySelector('%s tr[data-row=\"150\"] td:last-child')?.textContent||''", FT))
chk("a quoted field with a newline is one cell across the page boundary", grepl("line A", cell) && grepl("line B", cell), cell)
chk("row 151 follows it", isTRUE(ev(sprintf("document.querySelector('%s tr[data-row=\"151\"] td:nth-child(2)')?.textContent==='SUBJ-00151'", FT))))
set_filter <- function(value) ev(sprintf("(()=>{const i=document.querySelector('%s [data-slot=aui_files_csv_filter]');Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(i,%s);i.dispatchEvent(new Event('input',{bubbles:true}));return true})()", FT, q(value)))
set_column <- function(value) ev(sprintf("(()=>{const i=document.querySelector('%s [data-slot=aui_files_csv_column]');Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype,'value').set.call(i,%s);i.dispatchEvent(new Event('change',{bubbles:true}));return true})()", FT, q(value)))
filter_note <- function() ev(sprintf("document.querySelector('%s [data-slot=aui_files_csv_filtering]')?.innerText||''", FT))
# Scrolling to row 150 may itself be near the bottom and load one more page.
loaded <- sub("^Showing first ([0-9,]+) .*$", "\\1", csv_label())
invisible(settled_reads()); reads_before_filter <- length(page_reads())
set_filter("subj-0015")
chk("filter matches loaded rows only, case-insensitive", waitf(sprintf("(document.querySelector('%s [data-slot=aui_files_csv_filtering]')?.innerText||'').includes(%s)", FT, q(sprintf("Filtering %s loaded rows: 10 matches.", loaded))), 5), filter_note())
chk("filter says unloaded rows are not searched", grepl("Rows not loaded yet are not searched.", filter_note(), fixed = TRUE))
set_column("1")
chk("filter in one column (PARAMCD)", waitf(sprintf("(document.querySelector('%s [data-slot=aui_files_csv_filtering]')?.innerText||'').includes(': 0 matches.')", FT), 5), filter_note())
set_column(""); set_filter("")
waitf(sprintf("!document.querySelector('%s [data-slot=aui_files_csv_filtering]')", FT), 5)
invisible(settled_reads())
chk("no page read while filtering", length(page_reads()) == reads_before_filter)
# Page to the 5,000-row limit, one request at a time.
page_ms <- numeric()
for (i in 1:60) {
  before <- csv_label()
  if (isTRUE(ev(sprintf("!!document.querySelector('%s [data-slot=aui_files_csv_capped]')", FT)))) break
  t1 <- Sys.time()
  scroll_csv("s.scrollHeight"); scroll_csv("s.scrollHeight")
  if (!waitf(sprintf("(document.querySelector('%s [data-slot=aui_files_csv_rows]')?.innerText||'')!==%s", FT, q(before)), 10)) break
  page_ms <- c(page_ms, as.numeric(difftime(Sys.time(), t1, units = "secs")) * 1000)
}
csv_idle(); invisible(settled_reads())
cursors <- vapply(page_reads(), function(r) as.numeric(r$cursor), numeric(1))
chk("paging stops at 5,000 rows", grepl("^Showing first 5,000 of ", csv_label()), csv_label())
chk("49 page requests, no cursor asked twice", length(cursors) == 49L && !anyDuplicated(cursors), sprintf("%d requests, %d distinct", length(cursors), length(unique(cursors))))
chk("Open in RStudio for the full file", isTRUE(ev(sprintf("(document.querySelector('%s [data-slot=aui_files_csv_capped]')?.innerText||'').includes('Open in RStudio for the full file')", FT))))
scroll_csv("s.scrollHeight"); Sys.sleep(1)
chk("no request after the limit", length(page_reads()) == 49L)
chk("5,000 loaded rows, still few in the DOM", isTRUE(csv_dom_rows() < 100), sprintf("%s rows", csv_dom_rows()))
r_ms <- vapply(page_reads(), function(r) as.numeric(r$ms), numeric(1))
cat(sprintf("[perf] CSV page: first scroll-to-rows %d ms; scroll-to-rows median %.0f ms (max %.0f) over %d pages; R read median %.1f ms (max %.1f)\n",
            first_page_ms, stats::median(page_ms), max(page_ms), length(page_ms), stats::median(r_ms), max(r_ms)))
filter_ms <- tryCatch(b$Runtime$evaluate(sprintf("new Promise(res=>{const i=document.querySelector('%s [data-slot=aui_files_csv_filter]');Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(i,'');i.dispatchEvent(new Event('input',{bubbles:true}));setTimeout(()=>{const t=performance.now();Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(i,'subj-04');i.dispatchEvent(new Event('input',{bubbles:true}));const tick=()=>{const n=document.querySelector('%s [data-slot=aui_files_csv_filtering]');if(n&&n.innerText.includes('Filtering 5,000 loaded rows'))res(performance.now()-t);else requestAnimationFrame(tick)};tick()},400)})", FT, FT), awaitPromise = TRUE, returnByValue = TRUE)$result$value, error = function(e) NA)
chk("filter over 5,000 loaded rows", grepl("Filtering 5,000 loaded rows: 1,000 matches.", filter_note(), fixed = TRUE), filter_note())
cat(sprintf("[perf] CSV filter at 5,000 rows: input to new matches %.0f ms (incl. 150 ms debounce and one frame)\n", filter_ms %||% NA))
set_filter(""); waitf(sprintf("!document.querySelector('%s [data-slot=aui_files_csv_filtering]')", FT), 5)
# Scroll position survives expand and the close button.
scroll_csv(900); Sys.sleep(0.3)
top0 <- ev(sprintf("document.querySelector('%s').scrollTop", CS))
click_sel(sprintf("%s [data-slot=aui_files_expand]", FT)); Sys.sleep(0.5)
top1 <- ev(sprintf("document.querySelector('%s').scrollTop", CS))
chk("expanded: scroll position kept", isTRUE(top0 > 500) && isTRUE(abs(top1 - top0) < 2), sprintf("%s -> %s", top0, top1))
sticky <- ev(sprintf("(()=>{const s=document.querySelector('%s').getBoundingClientRect(),h=document.querySelector('%s thead').getBoundingClientRect();return h.top-s.top})()", CS, FT))
chk("expanded: header still sticks at the top", isTRUE(abs(sticky) < 2), sprintf("offset %s px", sticky))
shot("03-csv-expanded")
chk("close button closes", click_sel(sprintf("%s [data-slot=aui_files_close]", FT)) && waitf(sprintf("!document.querySelector('%s')?.dataset.expanded", FT), 5))
top2 <- ev(sprintf("document.querySelector('%s').scrollTop", CS))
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
# 0.5.8.9054: fit / 100% at two drawer widths (push mode, dragged edge).
DR <- "document.querySelector('[data-slot=aui_inspector]')"
mouse <- function(type, x, y, buttons = 0L)
  b$Input$dispatchMouseEvent(type = type, x = x, y = y, button = if (type == "mouseMoved") (if (buttons) "left" else "none") else "left", buttons = buttons, clickCount = 1L)
drawer_w <- function() ev(sprintf("%s?.getBoundingClientRect().width??0", DR))
set_drawer <- function(target) {
  for (attempt in 1:3) {
    p <- unlist(ev("(()=>{const e=document.querySelector('[data-slot=aui_inspector_resizer]');if(!e)return null;const r=e.getBoundingClientRect();return [r.left+r.width/2,r.top+r.height/2]})()"))
    if (is.null(p)) return(FALSE)
    dx <- drawer_w() - target
    if (abs(dx) <= 1) return(TRUE)
    mouse("mouseMoved", p[1], p[2]); mouse("mousePressed", p[1], p[2], buttons = 1L)
    for (i in 1:8) { mouse("mouseMoved", p[1] + dx * i / 8, p[2], buttons = 1L); Sys.sleep(0.03) }
    mouse("mouseReleased", p[1] + dx, p[2]); Sys.sleep(0.5)
  }
  abs(drawer_w() - target) <= 1
}
IMG <- sprintf("%s [data-slot=aui_files_image]", FT)
measure_img <- function() ev(sprintf("(()=>{const v=document.querySelector('%s');const i=v?.querySelector('img'),f=v?.querySelector('[data-slot=aui_files_image_frame]'),s=document.querySelector('%s [data-slot=aui_files_scroll]'),t=document.querySelector('%s');if(!i||!f||!s)return null;const r=i.getBoundingClientRect(),q=s.getBoundingClientRect(),p=t.getBoundingClientRect(),d=document.documentElement;return {l:r.left,t:r.top,r:r.right,b:r.bottom,w:r.width,h:r.height,nw:i.naturalWidth,nh:i.naturalHeight,sl:q.left,st:q.top,sr:q.right,sb:q.bottom,pl:p.left,pr:p.right,fsw:f.scrollWidth,fcw:f.clientWidth,fsh:f.scrollHeight,fch:f.clientHeight,ssw:s.scrollWidth,scw:s.clientWidth,dsw:d.scrollWidth,dcw:d.clientWidth,zoom:v.dataset.zoom,label:v.querySelector('[data-slot=aui_files_image_size]')?.innerText||'',button:!!v.querySelector('[data-slot=aui_files_image_zoom]'),drawer:%s.getBoundingClientRect().width}})()", IMG, FT, FT, DR))
inside <- function(m) isTRUE(m$l >= m$sl - 0.5 && m$r <= m$sr + 0.5 && m$t >= m$st - 0.5 && m$b <= m$sb + 0.5 && m$l >= m$pl - 0.5 && m$r <= m$pr + 0.5)
same_ratio <- function(m) isTRUE(abs(m$w * m$nh - m$h * m$nw) <= max(m$nw, m$nh) * 1.01)
fmt_img <- function(m) if (is.null(m)) "no image" else sprintf("drawer %.0f, img %.1f x %.1f (own %d x %d) at [%.0f,%.0f]-[%.0f,%.0f], view [%.0f,%.0f]-[%.0f,%.0f], '%s'",
  m$drawer, m$w, m$h, m$nw, m$nh, m$l, m$t, m$r, m$b, m$sl, m$st, m$sr, m$sb, m$label)
fit_log <- character()
page_flat <- function(m) isTRUE(m$dsw == m$dcw && m$ssw == m$scw)
for (width in c(420, 600)) for (name in names(fit_images)) {
  im <- fit_images[[name]]
  tag <- sprintf("%d px, %s %dx%d", width, name, im$w, im$h)
  ok <- preview(im$path) && waitf(sprintf("document.querySelector('%s img')?.naturalWidth===%d", IMG, im$w), 10) && set_drawer(width) &&
    waitf(sprintf("!!document.querySelector('%s')?.dataset.zoom", IMG), 5)
  Sys.sleep(0.4)
  m <- measure_img()
  chk(sprintf("%s: open at drawer width", tag), ok && isTRUE(abs(m$drawer - width) <= 1), fmt_img(m))
  fit_log <- c(fit_log, sprintf("[fit] %s fit: %s", tag, fmt_img(m)))
  chk(sprintf("%s: fit keeps the image inside the panel", tag), inside(m), fmt_img(m))
  chk(sprintf("%s: fit keeps the aspect ratio", tag), same_ratio(m), fmt_img(m))
  chk(sprintf("%s: page and panel do not scroll sideways", tag), page_flat(m), sprintf("doc %s/%s, panel %s/%s", m$dsw, m$dcw, m$ssw, m$scw))
  if (name == "small") {
    chk(sprintf("%s: small image is not enlarged", tag), isTRUE(m$w == 40 && m$h == 40), fmt_img(m))
    chk(sprintf("%s: no 100%% button, size line says 100%%", tag), !isTRUE(m$button) && identical(m$label, "40 × 40 px · 100%"), m$label)
    next
  }
  pct <- sub(".* · ([0-9]+)%$", "\\1", m$label)
  chk(sprintf("%s: size line shows the scale", tag), grepl(sprintf("^%d × %d px · [0-9]+%%$", im$w, im$h), m$label) &&
        abs(as.numeric(pct) - 100 * m$w / im$w) <= 1.5, m$label)
  # Wide image: click the image; tall image: the toolbar button.
  via <- if (name == "wide") sprintf("%s img", IMG) else sprintf("%s [data-slot=aui_files_image_zoom]", IMG)
  chk(sprintf("%s: switch to 100%% (%s)", tag, if (name == "wide") "click the image" else "toolbar button"),
      click_sel(via) && waitf(sprintf("document.querySelector('%s')?.dataset.zoom==='actual'", IMG), 5))
  Sys.sleep(0.3)
  a <- measure_img()
  fit_log <- c(fit_log, sprintf("[fit] %s 100%%: %s", tag, fmt_img(a)))
  chk(sprintf("%s: 100%% is the original size", tag), isTRUE(a$w == im$w && a$h == im$h) && grepl("· 100%$", a$label), fmt_img(a))
  scrolls <- if (name == "wide") isTRUE(a$fsw > a$fcw) else isTRUE(a$fsh > a$fch)
  chk(sprintf("%s: 100%% scrolls inside the frame", tag), scrolls, sprintf("frame %s/%s x %s/%s", a$fsw, a$fcw, a$fsh, a$fch))
  chk(sprintf("%s: 100%% does not widen the page or panel", tag), page_flat(a), sprintf("doc %s/%s, panel %s/%s", a$dsw, a$dcw, a$ssw, a$scw))
  chk(sprintf("%s: back to fit", tag), click_sel(sprintf("%s [data-slot=aui_files_image_zoom]", IMG)) &&
        waitf(sprintf("document.querySelector('%s')?.dataset.zoom==='fit'", IMG), 5) && inside(measure_img()))
}
cat(fit_log, sep = "\n")
# Expanded: the same rules over the addin root.
chk("expanded: open the wide image", preview(fit_images$wide$path) && waitf(sprintf("document.querySelector('%s img')?.naturalWidth===1600", IMG), 10))
chk("expanded: expand", click_sel(sprintf("%s [data-slot=aui_files_expand]", FT)) && waitf(sprintf("document.querySelector('%s')?.dataset.expanded==='true'", FT), 5))
Sys.sleep(0.5)
e <- measure_img()
chk("expanded: fit inside, ratio kept", inside(e) && same_ratio(e) && isTRUE(e$w > 900), fmt_img(e))
chk("expanded: 100% by clicking the image", click_sel(sprintf("%s img", IMG)) && waitf(sprintf("document.querySelector('%s')?.dataset.zoom==='actual'", IMG), 5))
Sys.sleep(0.3)
e2 <- measure_img()
chk("expanded: 100% scrolls in the frame, page flat", isTRUE(e2$w == 1600 && e2$fsw > e2$fcw) && page_flat(e2), fmt_img(e2))
cat(sprintf("[fit] expanded fit: %s\n[fit] expanded 100%%: %s\n", fmt_img(e), fmt_img(e2)))
key("Escape", "Escape", 27L)
chk("expanded: Esc closes", waitf(sprintf("!document.querySelector('%s')?.dataset.expanded", FT), 5))
# SVG without a size: the panel width, no switch.
chk("open the SVG without a size", preview(nosize_svg) && waitf(sprintf("!!document.querySelector('%s')?.dataset.zoom", IMG), 10))
Sys.sleep(0.4)
sv <- ev(sprintf("(()=>{const v=document.querySelector('%s'),i=v.querySelector('img'),f=v.querySelector('[data-slot=aui_files_image_frame]'),cs=getComputedStyle(f);const inner=f.clientWidth-parseFloat(cs.paddingLeft)-parseFloat(cs.paddingRight);return {w:i.getBoundingClientRect().width,h:i.getBoundingClientRect().height,inner:inner,label:v.querySelector('[data-slot=aui_files_image_size]')?.innerText,button:!!v.querySelector('[data-slot=aui_files_image_zoom]')}})()", IMG))
chk("SVG without a size fills the panel width (viewBox ratio)", isTRUE(abs(sv$w - sv$inner) <= 1 && abs(sv$h - sv$w / 2) <= 1),
    sprintf("img %.1f x %.1f, room %.1f", sv$w %||% NA, sv$h %||% NA, sv$inner %||% NA))
chk("SVG without a size: no 100% button, says so", !isTRUE(sv$button) && identical(sv$label, "No fixed size · fits the panel width"), sv$label %||% "")
shot("04b-image-fit")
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
n0 <- settled_reads(); Sys.sleep(4); n1 <- length(probe()$reads)
chk("no reads while idle", n1 == n0, sprintf("%d -> %d", n0, n1))

# 0.5.8.9040: an image named as inline code in a reply is a confirmed reference with an
# eye; clicking the name opens it in the Files tab (never navigateToFile); a text file's
# name still opens in RStudio.
chk("send a message", isTRUE(ev("(()=>{const e=document.querySelector('[contenteditable=true]');if(!e)return false;e.focus();return true})()")) && {
  b$Input$insertText(text = "where is the screenshot?"); Sys.sleep(0.3); key("Enter", "Enter", 13L)
  waitf("document.body.innerText.includes('INLINE_IMAGE_READY')", 20)
})
img_ref <- sprintf("code[data-file-ref=%s]", q("output/figures/km_overall.png"))
chk("PNG reference is confirmed (blue, clickable)", waitf(sprintf("(()=>{const c=document.querySelector(%s);if(!c)return false;const s=getComputedStyle(c);return c.getAttribute('role')==='button'&&c.dataset.resolvedFile===%s&&c.dataset.fileRefAction==='preview'&&c.classList.contains('aui-file-ref')&&(()=>{const m=s.color.match(/oklch\\(([0-9.]+) ([0-9.]+) ([0-9.]+)/);if(m)return +m[3]>230&&+m[3]<290&&+m[2]>0.1;const r=s.color.match(/rgba?\\((\\d+), (\\d+), (\\d+)/);return !!r&&+r[3]>+r[1]+60})()})()", q(img_ref), q(png_file)), 15),
    ev(sprintf("(()=>{const c=document.querySelector(%s);return c?getComputedStyle(c).color+' '+c.outerHTML.slice(0,160):'none'})()", q(img_ref))) %||% "")
chk("PNG reference has the eye button", isTRUE(ev(sprintf("!!document.querySelector(%s)?.closest('[data-slot=aui_file_ref]')?.querySelector('[data-slot=aui_file_ref_eye]')", q(img_ref)))))
chk("open the report first, so the Files tab shows something else", preview(report))
opened_before <- length(probe()$opened)
chk("clicking the PNG name opens it in the Files tab", click_sel(img_ref) && waitf(tab_on("files"), 10) &&
      waitf(sprintf("document.querySelector('%s [data-slot=aui_files_path]')?.title===%s", FT, q(png_file)), 10) &&
      waitf(sprintf("(()=>{const i=document.querySelector('%s [data-slot=aui_files_image] img');return !!i&&i.src.startsWith('data:image/png;base64,')&&i.naturalWidth===160})()", FT), 10))
Sys.sleep(0.5)
chk("clicking the PNG name never calls navigateToFile", length(probe()$opened) == opened_before, sprintf("%d -> %d", opened_before, length(probe()$opened)))
shot("05b-inline-image")
md_ref <- sprintf("code[data-file-ref=%s]", q("README.md"))
chk("Markdown reference still opens in RStudio",
    waitf(sprintf("document.querySelector(%s)?.getAttribute('role')==='button'&&!document.querySelector(%s).dataset.fileRefAction", q(md_ref), q(md_ref)), 10) &&
      click_sel(md_ref) && waitf(sprintf("JSON.parse(document.getElementById('probe').textContent).opened.length>%d", opened_before), 10))

chk("back to the report for the layout checks", preview(report))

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

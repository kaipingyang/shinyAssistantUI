# 0.5.9.9014 gate: RTF / DOCX / PDF in the Files tab. Installed package + headless
# Chromium + local LibreOffice; no CLI, no provider (the handler never runs). Files are
# opened from the Project tab of a synthetic project in a temporary HOME.
#   R_LIBS=<temp library> Rscript tests/verify/verify_document_preview.R
#   AUI_SHOTS=/tmp/aui-docs-shots Rscript tests/verify/verify_document_preview.R
# Checks: nothing is converted and PDF.js is not fetched before a document is opened;
# RTF opens on PDF (PDF.js): pages drawn, text layer selectable, raw UTF-8 shown
# correctly (±, ≥, α), find with count and next / previous across pages, page
# navigation and Fit width / 100 %; Pages view shows a PNG per page; HTML view is a
# sandboxed iframe with the table and no scripts; Source view shows the RTF; an RTF
# whose content overflows gets the page-count banner; DOCX offers PDF / Pages / HTML;
# a PDF offers PDF / Pages and renders without conversion; a reopened document comes
# from the cache; the cache link refuses a wrong token and POST; no page exceptions.
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x) || !length(x) || is.na(x[1])) y else x
soffice <- Sys.which("soffice")
if (!nzchar(soffice)) stop("LibreOffice (soffice) is required for this gate")
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
root <- normalizePath(tempfile("document-preview-"), mustWork = FALSE); dir.create(root, mode = "0700")
root <- normalizePath(root)
project <- file.path(root, "projects", "demo")
dir.create(file.path(project, "output"), recursive = TRUE)
utf8_bytes <- function(text, path) writeBin(charToRaw(enc2utf8(text)), path)
rtf_head <- "{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Arial;}}\\f0\\fs22\n"
table_rows <- function(rows) paste0(vapply(rows, function(r) paste0(
  "\\trowd\\trgaph108\\cellx3000\\cellx6000 ", r[[1]], "\\cell ", r[[2]], "\\cell\\row\n"), character(1)), collapse = "")
# Raw UTF-8 (as some RTF writers emit it), a table, and one \page: two pages expected.
report <- file.path(project, "output", "t_demog.rtf")
utf8_bytes(paste0(rtf_head, "Visit summary: Age \u00b1 SD, \u2265 65 years, \u03b1 = 0.05\\par\n",
                  table_rows(list(c("Param", "Value"), c("Age \u00b1 SD", "54.2 \u00b1 9.1"), c("x\u00b2", "3"))),
                  "\\pard First page end\\par\\page Visit page two\\par}\n"), report)
# No \page, but far more rows than fit on one page.
overflow <- file.path(project, "output", "l_listing.rtf")
utf8_bytes(paste0(rtf_head, "Listing\\par\n", table_rows(lapply(1:160, function(i) c(sprintf("SUBJ-%03d", i), "ALT"))),
                  "\\pard End\\par}\n"), overflow)
work <- file.path(root, "work"); dir.create(work)
lo <- function(input, to) {
  out <- processx::run(soffice, c("--headless", paste0("-env:UserInstallation=file://", file.path(root, "lo-profile")),
                                  "--convert-to", to, "--outdir", work, input), timeout = 120, error_on_status = FALSE)
  file.path(work, sub("\\.[^.]+$", paste0(".", sub(":.*$", "", to)), basename(input)))
}
memo_src <- file.path(work, "memo.rtf")
writeLines(paste0(rtf_head, "Memo for the team\\par\n", table_rows(list(c("Item", "Owner"), c("Draft", "Ana"))), "}"), memo_src)
memo <- file.path(project, "output", "memo.docx")
file.copy(lo(memo_src, "docx"), memo)
pdf_src <- file.path(work, "sample.rtf")
writeLines(paste0(rtf_head, "Adverse events page one\\par\\page Adverse events page two\\par\\page Adverse events page three\\par}"), pdf_src)
sample_pdf <- file.path(project, "output", "sample.pdf")
file.copy(lo(pdf_src, "pdf"), sample_pdf)
stopifnot(file.exists(memo), file.exists(sample_pdf))
aui_home <- file.path(root, ".shinyassistantui")
cache_dir <- file.path(aui_home, "cache", "documents")

port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(root, project, port, aui_home) {
  `%||%` <- function(x, y) if (is.null(x) || !length(x) || (length(x) == 1L && is.na(x))) y else x
  fixture_project <- project
  Sys.setenv(HOME = root, SHINYASSISTANTUI_HOME = aui_home)
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
  message("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=", packageVersion("shinyAssistantUI"))
  testthat::local_mocked_bindings(navigateToFile = function(...) invisible(NULL),
                                  getSourceEditorContext = function(...) list(path = ""), .package = "rstudioapi")
  ui <- bslib::page_fluid(tags$head(tags$link(rel = "icon", href = "data:,")), assistantUIOutput("chat", height = "94vh"))
  server <- function(input, output, session) {
    assistantUIServer(
      "chat", working_dir = project, show_thread_list = TRUE,
      handler = function(message, on_chunk, on_done, ...) { on_chunk("ok"); on_done() },
      on_open_file = function(path, line = NULL, ...) TRUE,
      file_preview_reader = function(path, thread_id = NULL, project = NULL, cursor = NULL) {
        shinyAssistantUI:::.file_preview_read(path, project %||% fixture_project, cursor = cursor, documents = TRUE)
      },
      document_preview = TRUE,
      project_tree_reader = function(op, path = "", cursor = NULL, show_hidden = FALSE, query = NULL,
                                     thread_id = NULL, project = NULL) {
        shinyAssistantUI:::.project_tree_list(project %||% fixture_project, path, cursor = cursor, show_hidden = show_hidden)
      }
    )
  }
  runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, project = project, port = port, aui_home = aui_home), supervise = TRUE, stderr = stderr,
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
b <- ChromoteSession$new(width = 1500, height = 950)
errs <- character()
invisible(b$Runtime$enable())
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, m$exceptionDetails$text %||% "exception"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE, awaitPromise = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
q <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
shot <- function(name) if (nzchar(shots)) writeBin(base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
click_sel <- function(sel) isTRUE(ev(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return false;e.scrollIntoView({block:'center'});e.click();return true})()", q(sel))))
rel <- function(path) substring(path, nchar(project) + 2L)
row <- function(path) sprintf("[data-slot=aui_project_row][data-path=%s]", q(path))
tab_on <- function(tab) sprintf("document.querySelector('[data-slot=aui_inspector]')?.dataset.tab===%s", q(tab))
FT <- "[data-slot=aui_files_tab]"
open_project_tab <- function() {
  if (!isTRUE(ev("!!document.querySelector('[data-slot=aui_inspector]')"))) click_sel("[data-slot=aui_inspector_toggle]")
  waitf("!!document.querySelector('[data-slot=aui_inspector_tab][data-tab=project]')", 10) &&
    click_sel("[data-slot=aui_inspector_tab][data-tab=project]") && waitf(tab_on("project"), 5)
}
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
set_view <- function(v) click_sel(sprintf("%s [data-slot=aui_files_view][data-view=%s]", FT, v))
pdf_ready <- function(pages) sprintf(paste0(
  "(()=>{const v=document.querySelector('%s [data-slot=aui_doc_pdf]');if(!v||v.dataset.pages!=='%d')return false;",
  "const p=v.querySelector('[data-slot=aui_doc_pdf_page_view][data-page=\"1\"]');if(!p)return false;",
  "const c=p.querySelector('canvas');return c.width>0&&p.querySelectorAll('.textLayer span').length>0})()"), FT, pages)
text_layer <- function(page = 1) ev(sprintf("document.querySelector('%s [data-slot=aui_doc_pdf_page_view][data-page=\"%d\"] .textLayer')?.textContent||''", FT, page))
resources <- function(pattern) ev(sprintf("performance.getEntriesByType('resource').filter(e=>e.name.includes(%s)).length", q(pattern)))
set_find <- function(value) ev(sprintf("(()=>{const i=document.querySelector('%s [data-slot=aui_doc_find]');Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(i,%s);i.dispatchEvent(new Event('input',{bubbles:true}));return true})()", FT, q(value)))
find_count <- function() ev(sprintf("document.querySelector('%s [data-slot=aui_doc_find_count]')?.innerText||''", FT))
timed <- function(expr) { t0 <- Sys.time(); ok <- isTRUE(expr); list(ok = ok, ms = round(as.numeric(difftime(Sys.time(), t0, units = "secs")) * 1000)) }

if (!app$is_alive()) { cat(readLines(stderr, warn = FALSE), sep = "\n"); stop("app did not start") }
invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d/", port), timeout_ = 60)); invisible(b$Page$loadEventFired(timeout_ = 60))
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
chk("Project tab lists the documents", open_project_tab() && waitf(sprintf("!!document.querySelector(%s)", q(row("output"))), 10) &&
      click_sel(row("output")) && waitf(sprintf("!!document.querySelector(%s)", q(row(rel(report)))), 10))
chk("nothing converted before a document is opened", !dir.exists(cache_dir) || !length(list.files(cache_dir)))
chk("PDF.js not fetched before a document is opened", identical(resources("pdf.min.mjs"), 0L))

# RTF → PDF view.
t_rtf <- timed(preview(report) && waitf(pdf_ready(2L), 90))
chk("RTF opens on PDF with 2 pages drawn and a text layer", t_rtf$ok, sprintf("%d ms (first conversion, LibreOffice)", t_rtf$ms))
chk("RTF views: PDF, Pages, HTML, Source", identical(views(), c("pdf", "pages", "html", "source")) && identical(pressed(), "pdf"), paste(views(), collapse = ","))
chk("PDF.js module and worker loaded from the addin's own resource path",
    isTRUE(resources("aui-pdfjs-") >= 2L) && identical(resources("cdn"), 0L))
txt <- text_layer(1)
chk("raw UTF-8 shows correctly in the text layer (\u00b1 \u2265 \u03b1)", grepl("\u00b1", txt) && grepl("\u2265", txt) && grepl("\u03b1", txt) && !grepl("\u00c2", txt), substr(txt, 1, 60))
chk("text layer is selectable", isTRUE(ev(sprintf("getComputedStyle(document.querySelector('%s .textLayer span')).userSelect==='text'", FT))))
chk("no overflow banner when the pages match", !isTRUE(ev(sprintf("!!document.querySelector('%s [data-slot=aui_doc_overflow]')", FT))))
shot("01-rtf-pdf")
set_find("visit")
chk("find counts matches across pages", waitf(sprintf("document.querySelector('%s [data-slot=aui_doc_find_count]')?.innerText==='1 of 2'", FT), 15), find_count())
chk("matches are highlighted", waitf(sprintf("document.querySelectorAll('%s mark.aui-pdf-hl').length>=1", FT), 10))
chk("next match goes to page 2", click_sel(sprintf("%s [data-slot=aui_doc_find_next]", FT)) &&
      waitf(sprintf("document.querySelector('%s [data-slot=aui_doc_find_count]')?.innerText==='2 of 2'", FT), 5) &&
      waitf(sprintf("!!document.querySelector('%s [data-slot=aui_doc_pdf_page_view][data-page=\"2\"] mark.aui-pdf-hl-current')", FT), 10), find_count())
chk("previous match wraps back to 1", click_sel(sprintf("%s [data-slot=aui_doc_find_prev]", FT)) &&
      waitf(sprintf("document.querySelector('%s [data-slot=aui_doc_find_count]')?.innerText==='1 of 2'", FT), 5))
set_find("zzzz-not-there")
chk("no matches says so", waitf(sprintf("document.querySelector('%s [data-slot=aui_doc_find_count]')?.innerText==='No matches'", FT), 10))
set_find("")
w_fit <- ev(sprintf("document.querySelector('%s [data-slot=aui_doc_pdf_page_view]').getBoundingClientRect().width", FT))
chk("100% zoom", click_sel(sprintf("%s [data-slot=aui_doc_zoom][data-zoom=actual]", FT)) &&
      waitf(sprintf("Math.abs(document.querySelector('%s [data-slot=aui_doc_pdf_page_view]').getBoundingClientRect().width-816)<2", FT), 5),
    sprintf("fit %s px", round(w_fit %||% NA)))
chk("back to Fit width", click_sel(sprintf("%s [data-slot=aui_doc_zoom][data-zoom=fit]", FT)) &&
      waitf(sprintf("Math.abs(document.querySelector('%s [data-slot=aui_doc_pdf_page_view]').getBoundingClientRect().width-%s)<2", FT, w_fit), 5))
chk("page box shows the current page", isTRUE(ev(sprintf("document.querySelector('%s [data-slot=aui_doc_pdf_page]').value==='1'", FT))))

# Pages (PNG) view.
img_ok <- function(page) sprintf("(()=>{const i=document.querySelector('%s [data-slot=aui_doc_page_image]');return !!i&&i.complete&&i.naturalWidth>100&&i.alt==='Page %d'})()", FT, page)
t_png <- timed(set_view("pages") && waitf(img_ok(1), 60))
chk("Pages view shows page 1 as an image", t_png$ok, sprintf("%d ms", t_png$ms))
chk("Pages: next page", click_sel(sprintf("%s [data-slot=aui_doc_page_next]", FT)) && waitf(img_ok(2), 60) &&
      isTRUE(ev(sprintf("document.querySelector('%s [data-slot=aui_doc_page_label]').innerText==='Page 2 of 2'", FT))))
img_url <- ev(sprintf("document.querySelector('%s [data-slot=aui_doc_page_image]').getAttribute('src')", FT))
shot("02-rtf-pages")
# The cache link: right token 200, wrong token 403, POST 405.
status <- function(url, method = "GET") ev(sprintf("fetch(%s,{method:%s}).then(r=>r.status)", q(url), q(method)))
chk("cache link serves the PNG", identical(status(img_url), 200L))
chk("cache link refuses a wrong token", identical(status(sub("token=[0-9a-f]{32}", paste0("token=", strrep("0", 32)), img_url)), 403L))
chk("cache link refuses POST", identical(status(img_url, "POST"), 405L))
chk("cache link refuses another file name", identical(status(sub("file=page-2.png", "file=meta.json", img_url, fixed = TRUE)), 404L))

# HTML view.
frame <- sprintf("document.querySelector('%s iframe')", FT)
t_html <- timed(set_view("html") && waitf(sprintf("(()=>{const f=%s;return !!f&&f.getAttribute('sandbox')===''&&(f.getAttribute('srcdoc')||'').includes('<table')})()", frame), 60))
chk("HTML view: sandboxed iframe with the table", t_html$ok, sprintf("%d ms", t_html$ms))
chk("HTML has no script tags", !isTRUE(ev(sprintf("/<script/i.test(%s.getAttribute('srcdoc'))", frame))))
shot("03-rtf-html")
chk("Source view shows the RTF", set_view("source") && waitf(sprintf("(document.querySelector('%s [data-slot=aui_files_scroll]')?.innerText||'').includes('\\\\rtf1')", FT), 10))

# Overflowing RTF: the banner.
t_over <- timed(preview(overflow) && waitf(sprintf("!!document.querySelector('%s [data-slot=aui_doc_overflow]')", FT), 90))
banner <- ev(sprintf("document.querySelector('%s [data-slot=aui_doc_overflow]')?.innerText||''", FT))
chk("overflowing RTF shows the page-count banner", t_over$ok && grepl("^Content overflows the page: LibreOffice produced [0-9]+ pages, the RTF expects 1\\.$", banner), banner)
shot("04-overflow")

# DOCX.
t_docx <- timed(preview(memo) && waitf(pdf_ready(1L), 90))
chk("DOCX opens on PDF", t_docx$ok, sprintf("%d ms", t_docx$ms))
chk("DOCX views: PDF, Pages, HTML", identical(views(), c("pdf", "pages", "html")), paste(views(), collapse = ","))

# PDF (no conversion).
t_pdf <- timed(preview(sample_pdf) && waitf(pdf_ready(3L), 60))
chk("PDF opens directly with 3 pages", t_pdf$ok, sprintf("%d ms", t_pdf$ms))
chk("PDF views: PDF, Pages", identical(views(), c("pdf", "pages")), paste(views(), collapse = ","))
set_find("adverse")
chk("find in a PDF: 1 of 3", waitf(sprintf("document.querySelector('%s [data-slot=aui_doc_find_count]')?.innerText==='1 of 3'", FT), 15), find_count())
shot("05-pdf")

# Reopen: from the cache.
t_again <- timed(preview(report) && waitf(pdf_ready(2L), 30))
chk("reopened RTF comes from the cache", t_again$ok && t_again$ms < t_rtf$ms, sprintf("%d ms (first %d ms)", t_again$ms, t_rtf$ms))
chk("cache holds one folder per document", length(list.files(cache_dir)) == 4L, paste(length(list.files(cache_dir)), "folders"))
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
chk("no error boundary", !isTRUE(ev("document.body.innerText.includes('AssistantUI Error')")))
cat(sprintf("TIMINGS rtf_first=%d png=%d html=%d overflow=%d docx=%d pdf=%d rtf_cached=%d\n",
            t_rtf$ms, t_png$ms, t_html$ms, t_over$ms, t_docx$ms, t_pdf$ms, t_again$ms))
if (length(fail)) {
  cat(tail(readLines(stderr, warn = FALSE), 40), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("DOCUMENT_PREVIEW_DONE\n")

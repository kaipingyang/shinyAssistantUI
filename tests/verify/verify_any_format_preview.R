# 0.5.9.9021 gate: inline file references of any format and content-based preview.
# Installed package (temporary library) + headless Chromium; synthetic files in a
# temporary HOME; no CLI, no provider (the handler only echoes a fixed reply).
#   R_LIBS=<temp library> Rscript tests/verify/verify_any_format_preview.R
# Checks: `out/t_ae.lst`, an absolute `.log`, a `~/` extensionless README become
# links once R confirms them; a missing path and `df.head` stay plain; the eye opens
# .lst / .log as text in the Files tab; a GBK .log shows decoded with "Shown as GB18030"; a binary file shows the Binary view with
# Open in RStudio / Show in Files pane; an .xpt opens (name click) as a table with
# names, labels and formats; haven's iris.sas7bdat opens as a table of 150 rows with
# only part of the cells in the DOM; no page exceptions.
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
source("tests/verify/browser_nav.R")
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x) || !length(x) || is.na(x[1])) y else x
if (!requireNamespace("haven", quietly = TRUE) || utils::packageVersion("haven") < "2.6.1") stop("haven >= 2.6.1 is required")

root <- normalizePath(tempfile("any-format-"), mustWork = FALSE); dir.create(root, mode = "0700")
root <- normalizePath(root)
project <- file.path(root, "projects", "demo")
dir.create(file.path(project, "out"), recursive = TRUE)
dir.create(file.path(project, "logs"))
dir.create(file.path(project, "data"))
writeLines(c("Table 14.3.1 Adverse events", "SOC            n    %", "Any AE        12  40.0"), file.path(project, "out", "t_ae.lst"))
writeLines(c("NOTE: The SAS System", "NOTE: DATA statement used 0.01 seconds"), file.path(project, "logs", "run.log"))
writeLines("Read me first", file.path(project, "README"))
# 0.5.9.9022: a GBK-encoded Chinese SAS log (decoded as GB18030, "Shown as GB18030").
gbk_text <- paste(rep("\u4e0d\u826f\u4e8b\u4ef6\u6c47\u603b\u8868 \u53d7\u8bd5\u8005 \u5e74\u9f84 \u6cbb\u7597\u7ec4", 3), collapse = "\n")
writeBin(iconv(paste0(gbk_text, "\n"), "UTF-8", "GBK", toRaw = TRUE)[[1L]], file.path(project, "logs", "gbk.log"))
writeBin(as.raw(c(0x7f, 0x45, 0x4c, 0x46, 0x00, 0x01, 0x02, 0xff)), file.path(project, "data", "blob.bin"))
adsl <- data.frame(USUBJID = sprintf("S-%03d", 1:30), AGE = c(NA, 21:49), TRTSDT = as.Date("2024-01-01") + 0:29)
attr(adsl$USUBJID, "label") <- "Unique Subject Identifier"
attr(adsl$AGE, "label") <- "Age"
attr(adsl$TRTSDT, "label") <- "Date of First Exposure"
attr(adsl$TRTSDT, "format.sas") <- "DATE9."
haven::write_xpt(adsl, file.path(project, "data", "adsl.xpt"))
file.copy(system.file("examples", "iris.sas7bdat", package = "haven"), file.path(project, "data", "iris.sas7bdat"))
log_abs <- file.path(project, "logs", "run.log")
reply <- paste0(
  "Outputs: `out/t_ae.lst`, `", log_abs, "`, `~/projects/demo/README`, `data/blob.bin`, ",
  "`data/adsl.xpt`, `data/iris.sas7bdat`, `logs/gbk.log`. Not files: `out/missing.lst`, `df.head`."
)
reveals <- file.path(root, "reveals.txt")

port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(root, project, port, reply, reveals) {
  `%||%` <- function(x, y) if (is.null(x) || !length(x) || (length(x) == 1L && is.na(x))) y else x
  fixture_project <- project
  Sys.setenv(HOME = root, SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
  message("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=", packageVersion("shinyAssistantUI"))
  testthat::local_mocked_bindings(navigateToFile = function(...) invisible(NULL),
                                  getSourceEditorContext = function(...) list(path = ""), .package = "rstudioapi")
  ui <- bslib::page_fluid(tags$head(tags$link(rel = "icon", href = "data:,")), assistantUIOutput("chat", height = "94vh"))
  server <- function(input, output, session) {
    assistantUIServer(
      "chat", working_dir = project, show_thread_list = TRUE,
      handler = function(message, on_chunk, on_done, ...) { on_chunk(reply); on_done() },
      on_open_file = function(path, line = NULL, ...) TRUE,
      on_reveal_file = function(path, ...) { cat(path, "\n", file = reveals, append = TRUE); TRUE },
      file_preview_reader = function(path, thread_id = NULL, project = NULL, cursor = NULL) {
        shinyAssistantUI:::.file_preview_read(path, project %||% fixture_project, cursor = cursor,
                                               documents = TRUE, datasets = TRUE)
      }
    )
  }
  runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, project = project, port = port, reply = reply, reveals = reveals),
supervise = TRUE, stderr = stderr, stdout = file.path(root, "app.out"))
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
if (!app$is_alive()) { cat(readLines(stderr, warn = FALSE), sep = "\n"); stop("app did not start") }
chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
b <- ChromoteSession$new(width = 1500, height = 950)
errs <- character()
invisible(b$Runtime$enable())
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, m$exceptionDetails$text %||% "exception"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE, awaitPromise = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
q <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
click_sel <- function(sel) isTRUE(ev(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return false;e.scrollIntoView({block:'center'});e.click();return true})()", q(sel))))
ref <- function(path) sprintf("code[data-file-ref=%s][data-resolved-file]", q(path))
eye <- function(path) sprintf("[data-slot=aui_file_ref]:has(%s) [data-slot=aui_file_ref_eye]", ref(path))
FT <- "[data-slot=aui_files_tab]"
shown <- function(path) sprintf("document.querySelector('%s [data-slot=aui_files_path]')?.title===%s&&!document.querySelector('%s')?.innerText.includes('Reading')", FT, q(path), FT)
body_text <- function() ev(sprintf("document.querySelector('%s [data-slot=aui_files_body]')?.innerText||''", FT))

invisible(aui_navigate(b, sprintf("http://127.0.0.1:%d/", port)))
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
invisible(aui_send(b, "list the outputs"))
chk("reply arrives", waitf("document.body.innerText.includes('Not files')", 30))
for (path in c("out/t_ae.lst", log_abs, "~/projects/demo/README", "data/blob.bin", "data/adsl.xpt", "data/iris.sas7bdat", "logs/gbk.log")) {
  chk(sprintf("link confirmed: %s", basename(path)), waitf(sprintf("!!document.querySelector(%s)", q(ref(path))), 15))
}
plain <- function(text) sprintf("[...document.querySelectorAll('code')].some(c=>c.textContent===%s&&!c.hasAttribute('data-file-ref')&&c.getAttribute('role')!=='button')", q(text))
chk("missing path stays plain", isTRUE(ev(plain("out/missing.lst"))))
chk("bare df.head stays plain", isTRUE(ev(plain("df.head"))))

lst_abs <- file.path(project, "out", "t_ae.lst")
chk(".lst previews as text", click_sel(eye("out/t_ae.lst")) && waitf(shown(lst_abs), 15) &&
      waitf(sprintf("(document.querySelector('%s [data-slot=aui_files_body]')?.innerText||'').includes('Any AE        12')", FT), 10),
    substr(body_text() %||% "", 1, 40))
chk(".log previews as text", click_sel(eye(log_abs)) && waitf(shown(log_abs), 15) &&
      grepl("DATA statement used", body_text() %||% "", fixed = TRUE))
gbk_abs <- file.path(project, "logs", "gbk.log")
chk("GBK .log previews as decoded Chinese text", click_sel(eye("logs/gbk.log")) && waitf(shown(gbk_abs), 15) &&
      grepl("\u4e0d\u826f\u4e8b\u4ef6\u6c47\u603b\u8868", body_text() %||% "", fixed = TRUE))
chk("GBK .log says Shown as GB18030", identical(ev(sprintf("document.querySelector('%s [data-slot=aui_files_encoding]')?.innerText", FT)), "Shown as GB18030"))
chk("UTF-8 .log has no encoding line", click_sel(eye(log_abs)) && waitf(shown(log_abs), 15) &&
      !isTRUE(ev(sprintf("!!document.querySelector('%s [data-slot=aui_files_encoding]')", FT))))
readme_abs <- file.path(project, "README")
chk("~/ extensionless README previews as text", click_sel(eye("~/projects/demo/README")) && waitf(shown(readme_abs), 15) &&
      grepl("Read me first", body_text() %||% "", fixed = TRUE))
bin_abs <- file.path(project, "data", "blob.bin")
chk("binary file shows the Binary view", click_sel(eye("data/blob.bin")) && waitf(shown(bin_abs), 15) &&
      waitf(sprintf("!!document.querySelector('%s [data-slot=aui_binary_file_view]')", FT), 10))
chk("Binary view offers Open in RStudio", isTRUE(ev(sprintf("!!document.querySelector('%s [data-slot=aui_binary_file_view] [data-slot=aui_file_open_rstudio]')", FT))))
chk("Binary view: Show in Files pane reaches R", click_sel(sprintf("%s [data-slot=aui_binary_file_reveal]", FT)) &&
      { for (i in 1:50) { if (file.exists(reveals)) break; Sys.sleep(0.1) }; file.exists(reveals) } &&
      grepl("blob.bin", paste(readLines(reveals, warn = FALSE), collapse = " "), fixed = TRUE))

xpt_abs <- file.path(project, "data", "adsl.xpt")
t0 <- Sys.time()
chk("xpt name click opens the table", isTRUE(ev(sprintf("document.querySelector(%s)?.dataset.fileRefAction==='preview'", q(ref("data/adsl.xpt"))))) &&
      click_sel(ref("data/adsl.xpt")) && waitf(shown(xpt_abs), 15) &&
      waitf(sprintf("document.querySelectorAll('%s [data-slot=aui_dataset_header]').length===3", FT), 30),
    sprintf("%d ms", round(as.numeric(difftime(Sys.time(), t0, units = "secs")) * 1000)))
headers <- ev(sprintf("[...document.querySelectorAll('%s [data-slot=aui_dataset_header]')].map(h=>h.innerText.replace(/\\s+/g,' ').trim())", FT))
chk("xpt header shows names and labels", length(headers) == 3L && grepl("USUBJID Unique Subject Identifier", headers[[1]], fixed = TRUE) &&
      grepl("Age", headers[[2]], fixed = TRUE), paste(unlist(headers), collapse = " | "))
chk("xpt header shows format and type", grepl("DATE9. · date", headers[[3]] %||% "", fixed = TRUE), headers[[3]] %||% "")
chk("xpt summary: 30 rows · 3 columns", identical(ev(sprintf("document.querySelector('%s [data-slot=aui_dataset_summary]')?.innerText", FT)), "30 rows \u00b7 3 columns"))
cells <- ev(sprintf("[...document.querySelectorAll('%s [data-slot=aui_dataset_cell]')].slice(0,6).map(c=>c.innerText)", FT))
chk("xpt cells: text, missing as '.', dates formatted", identical(unlist(cells)[1:3], c("S-001", ".", "2024-01-01")), paste(unlist(cells), collapse = ","))

iris_abs <- file.path(project, "data", "iris.sas7bdat")
chk("sas7bdat opens as a table", click_sel(ref("data/iris.sas7bdat")) && waitf(shown(iris_abs), 15) &&
      waitf(sprintf("document.querySelectorAll('%s [data-slot=aui_dataset_header]').length===5", FT), 30))
chk("sas7bdat summary: 150 rows · 5 columns", identical(ev(sprintf("document.querySelector('%s [data-slot=aui_dataset_summary]')?.innerText", FT)), "150 rows \u00b7 5 columns"))
n_cells <- ev(sprintf("document.querySelectorAll('%s [data-slot=aui_dataset_cell]').length", FT))
chk("windowed: fewer cells in the DOM than 150 x 5", is.numeric(n_cells) && n_cells > 0 && n_cells < 750, paste(n_cells, "cells"))
chk("sas7bdat format BEST12. in the header", isTRUE(ev(sprintf("document.querySelector('%s [data-slot=aui_dataset_header]')?.innerText.includes('BEST12.')", FT))))
grid <- sprintf("document.querySelector('%s [data-slot=aui_dataset_grid]')", FT)
invisible(ev(sprintf("(()=>{const g=%s;g.scrollTop=g.scrollHeight;g.dispatchEvent(new Event('scroll'));return true})()", grid)))
chk("scrolling to the end draws row 150", waitf(sprintf("[...document.querySelectorAll('%s [data-slot=aui_dataset_grid] [role=row]')].some(r=>r.getAttribute('aria-rowindex')==='151')", FT), 10))

chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
chk("no error boundary", !isTRUE(ev("document.body.innerText.includes('AssistantUI Error')")))
if (length(fail)) {
  cat(tail(readLines(stderr, warn = FALSE), 40), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("ANY_FORMAT_PREVIEW_DONE\n")

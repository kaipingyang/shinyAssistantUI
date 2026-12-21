#!/usr/bin/env Rscript
# Plan 193 — a history page that arrives after the browser's 15 s initial wait is
# still shown (the thread no longer stays blank until the user switches away and
# back). While late, the thread says so and offers Retry; a history-reading
# status keeps "Loading history…" for the whole wait.
#   Rscript tests/verify/verify_history_stall.R
#   AUI_SHOTS=/tmp/plan193-shots Rscript tests/verify/verify_history_stall.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x
root <- normalizePath(".")
port <- httpuv::randomPort()
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
app <- callr::r_bg(function(root, port) {
  setwd(root); suppressMessages(library(shiny))
  shiny::runApp("tests/verify/history_stall_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, port = port), supervise = TRUE,
stdout = tempfile("hs-out-"), stderr = tempfile("hs-err-"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit(cleanup(), add = TRUE)
for (i in 1:200) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }
fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-62s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
b <- ChromoteSession$new(width = 1100, height = 760)
errs <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, "exception"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 10) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
shot <- function(name) if (nzchar(shots)) writeBin(
  jsonlite::base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
open_session <- function(title) ev(sprintf(
  "(()=>{const row=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].find(x=>x.innerText.includes(%s));const b=row?.querySelector('[data-slot=aui_thread-list-item-trigger]');if(!b)return false;b.click();return true})()",
  jsonlite::toJSON(title, auto_unbox = TRUE)))
b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
waitf("document.querySelectorAll('[data-slot=aui_thread-list-item]').length>=3", 30)

# Silent slow reply (19 s, no status): the reported case.
t0 <- Sys.time()
chk("open the slow session", isTRUE(open_session("Slow silent")))
chk("loading is shown first", waitf("!!document.querySelector('[data-slot=aui_history_reading]')", 5))
chk("after the 15 s wait the thread says it is late and offers Retry",
    waitf("!!document.querySelector('[data-slot=aui_history_stalled] [data-slot=aui_history_retry]')", 18),
    sprintf("(at %.1f s)", as.numeric(difftime(Sys.time(), t0, units = "secs"))))
shot("50-history-stalled")
chk("the late page is shown without switching away",
    waitf("document.body.innerText.includes('HISTORY SILENT ARRIVED')", 12),
    sprintf("(at %.1f s)", as.numeric(difftime(Sys.time(), t0, units = "secs"))))
chk("the late notice is gone", isTRUE(ev("!document.querySelector('[data-slot=aui_history_stalled]')")))
shot("51-history-late-arrived")

# Slow reply that first reports history-reading: loading stays the whole time.
t1 <- Sys.time()
chk("open the reading session", isTRUE(open_session("Slow reading")))
Sys.sleep(16.5)
chk("history-reading keeps Loading history… past 15 s",
    isTRUE(ev("!!document.querySelector('[data-slot=aui_history_reading]')&&!document.querySelector('[data-slot=aui_history_stalled]')")))
chk("the reading page arrives", waitf("document.body.innerText.includes('HISTORY READING ARRIVED')", 10),
    sprintf("(at %.1f s)", as.numeric(difftime(Sys.time(), t1, units = "secs"))))

# A fast session is unaffected.
chk("open the fast session", isTRUE(open_session("Fast")))
chk("fast history shows at once", waitf("document.body.innerText.includes('HISTORY FAST ARRIVED')", 5))
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("HISTORY_STALL_DONE\n")

#!/usr/bin/env Rscript
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")  # keep R children away from the user's RStudio
source("tests/verify/browser_nav.R")
suppressMessages({ library(chromote); library(callr) })
PROJ <- aui_source_root(); PORT <- httpuv::randomPort()
out <- tempfile("ts-out-"); err <- tempfile("ts-err-")
proc <- callr::r_bg(function(proj, port) {
  setwd(proj); suppressMessages(library(shiny))
  shiny::runApp("tests/verify/timestamps_app.R", host="127.0.0.1", port=port, launch.browser=FALSE)
}, args=list(proj=PROJ, port=PORT), stdout=out, stderr=err)
b <- NULL
on.exit({ try(b$close(), silent=TRUE); try(proc$kill(), silent=TRUE); unlink(c(out, err)) }, add=TRUE)
listening <- function() any(grepl("Listening on", readLines(err, warn = FALSE), fixed = TRUE))
deadline <- Sys.time() + 60
while (Sys.time() < deadline && proc$is_alive() && !listening()) Sys.sleep(0.1)
if (!proc$is_alive() || !listening()) { cat(readLines(err, warn = FALSE), sep="\n"); quit(status=1) }
b <- ChromoteSession$new(); aui_navigate(b, sprintf("http://127.0.0.1:%d/", PORT))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error=function(e) NA)
wait_for <- function(js, secs = 30) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.1) }; FALSE }
failed <- character()
chk <- function(n,c,d="") { cat(sprintf("[%s] %-24s %s\n", if(isTRUE(c))"PASS" else "FAIL", n, d)); if (!isTRUE(c)) failed <<- c(failed, n) }
# 发消息
chk("composer_ready", wait_for("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 60))
chk("message_sent", aui_send(b, "hello"))
wait_for("document.querySelectorAll('.aui-message-timestamp').length >= 1", 30)
n_ts <- ev("document.querySelectorAll('.aui-message-timestamp').length")
cat("timestamp count:", n_ts, "\n")
chk("timestamps_rendered", isTRUE(as.integer(n_ts) >= 1), sprintf("(count=%s)", n_ts))
fmt_ok <- ev("Array.from(document.querySelectorAll('.aui-message-timestamp')).every(e=>/^\\d\\d:\\d\\d$/.test(e.getAttribute('data-timestamp')))")
chk("timestamp_format_HHMM", isTRUE(fmt_ok), ev("document.querySelector('.aui-message-timestamp')?document.querySelector('.aui-message-timestamp').getAttribute('data-timestamp'):'none'"))
cat("DONE\n")
if (length(failed)) quit(status = 1L)

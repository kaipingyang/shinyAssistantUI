#!/usr/bin/env Rscript
# Plan 191 — a restored conversation that stopped mid-turn offers to continue;
# nothing is resumed until the user agrees (button, or typing "continue").
#   Rscript tests/verify/verify_interrupted_resume.R
#   AUI_SHOTS=/tmp/plan191-shots Rscript tests/verify/verify_interrupted_resume.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
source("tests/verify/window_error_capture.R")
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x
root <- normalizePath(".")
port <- httpuv::randomPort()
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
app <- callr::r_bg(function(root, port) {
  setwd(root); suppressMessages(library(shiny))
  shiny::runApp("tests/verify/interrupted_resume_app.R", host = "127.0.0.1", port = port,
                launch.browser = FALSE)
}, args = list(root = root, port = port), supervise = TRUE,
stdout = tempfile("ir-out-"), stderr = tempfile("ir-err-"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit(cleanup(), add = TRUE)
for (i in 1:200) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-64s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
b <- ChromoteSession$new(width = 1100, height = 760)
errs <- character()
b$Runtime$enable()
b$Runtime$consoleAPICalled(callback_ = function(m) if (identical(m$type, "error")) errs <<- c(errs, "console.error"))
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, "exception"))
window_errors <- capture_browser_window_errors(b, stage = function() "interrupted-resume")
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 10) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.1) }; FALSE }
shot <- function(name) if (nzchar(shots)) {
  png <- b$Page$captureScreenshot(format = "png")$data
  writeBin(jsonlite::base64_dec(png), file.path(shots, paste0(name, ".png")))
}
send <- function(text) {
  ev("(()=>{const e=document.querySelector('.aui-lexical-input[contenteditable=true]');e.focus();return true})()")
  Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
open_session <- function(title) {
  js <- sprintf("(()=>{const row=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].find(x=>x.innerText.includes(%s));const button=row?.querySelector('[data-slot=aui_thread-list-item-trigger]');if(!button)return false;button.click();return true})()",
                jsonlite::toJSON(title, auto_unbox = TRUE))
  waitf(js, 15) && waitf("document.body.innerText.includes('Benchmark the filter panel')", 10)
}
notice <- "document.querySelector('[data-slot=aui_interrupted_turn]')"
has_notice <- function() isTRUE(ev(paste0("!!", notice)))

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30)
waitf("document.querySelectorAll('[data-slot=aui_thread-list-item]').length>=6", 15)

# A: the button resumes.
chk("A: session opens", open_session("Interrupted A"))
chk("A: notice offers to continue, naming the last step",
    waitf(paste0("!!", notice, "&&", notice, ".textContent.includes('last step: Bash')"), 8),
    ev(paste0(notice, "?.textContent")) %||% "")
chk("A: the CLI 'No response requested.' entry is not shown",
    isTRUE(ev("!document.body.innerText.includes('No response requested.')")))
chk("A: nothing was sent while the notice is shown", isTRUE(ev("!document.body.innerText.includes('ECHO')")))
shot("10-interrupted-notice")
ev(paste0(notice, ".querySelector('[data-slot=aui_interrupted_turn_resume]').click()"))
chk("A: the button sends the resume request",
    waitf("document.body.innerText.includes('ECHO resume=TRUE text=Continue from where it stopped.')", 10))
chk("A: the notice disappears after resuming", waitf(paste0("!", notice), 5))
send("next question")
chk("A: later messages are normal", waitf("document.body.innerText.includes('ECHO resume=FALSE text=next question')", 10))
shot("11-resumed")

# B: typing "继续" counts as agreement.
chk("B: session opens with the notice", open_session("Interrupted B") && waitf(paste0("!!", notice), 8))
send("继续")
chk("B: typing 继续 resumes", waitf("document.body.innerText.includes('ECHO resume=TRUE text=继续')", 10))

# C: a different message does not resume, and the notice goes away.
chk("C: session opens with the notice", open_session("Interrupted C") && waitf(paste0("!!", notice), 8))
send("hello")
chk("C: another message is sent without resuming", waitf("document.body.innerText.includes('ECHO resume=FALSE text=hello')", 10))
chk("C: the notice disappears", waitf(paste0("!", notice), 5))

# D: Dismiss, then 继续 is an ordinary message.
chk("D: session opens with the notice", open_session("Interrupted D") && waitf(paste0("!!", notice), 8))
ev(paste0(notice, ".querySelector('[data-slot=aui_interrupted_turn_dismiss]').click()"))
chk("D: Dismiss hides the notice", waitf(paste0("!", notice), 5))
send("继续")
chk("D: after Dismiss, 继续 does not resume", waitf("document.body.innerText.includes('ECHO resume=FALSE text=继续')", 10))

# Finished turns and user-stopped turns have no notice.
chk("finished: session opens", open_session("Finished"))
Sys.sleep(1)
chk("finished: no notice", !has_notice())
chk("stopped by user: session opens", open_session("Stopped by user"))
Sys.sleep(1)
chk("stopped by user: no notice", !has_notice())

all_errs <- c(errs, vapply(window_errors(), function(e) e$message %||% "", ""))
chk("0 console / window errors", length(all_errs) == 0L, paste(head(all_errs, 3), collapse = ","))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("INTERRUPTED_RESUME_DONE\n")

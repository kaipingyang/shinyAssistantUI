#!/usr/bin/env Rscript
# 0.5.8.9036 — "Load older" on a large conversation that is still being written.
# A synthetic ~18 MB transcript (above the 16 MB background-index threshold) with
# a pre-9027 sidecar (no parser field, SDK-bound revision) is opened through the
# real make_claude_session_loader(); turns are appended between older pages, as
# a reply in progress does. Every older page must arrive, down to the earliest.
# Then: an older page slower than the 15 s wait shows "taking longer" + Retry and
# still takes the late page; an older page that fails shows the reason + Retry.
# Uses a temporary HOME only (never the user's ~/.claude or ~/.shinyassistantui).
#   AUI_VERIFY_LIB=<temp lib> AUI_SOURCE_ROOT=<tree> Rscript tests/verify/verify_history_load_older.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x
root <- normalizePath(".")
lib <- Sys.getenv("AUI_VERIFY_LIB", .libPaths()[[1L]])
expected_version <- unname(read.dcf("DESCRIPTION", fields = "Version")[1L, 1L])
port <- httpuv::randomPort()
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)

# ── temporary HOME with a large transcript and an old sidecar ────────────────
home <- tempfile("aui-older-home-")
project <- file.path(home, "work", "MY_PROJECT")
dir.create(project, recursive = TRUE)
session_id <- "51515151-5151-4515-8515-515151515151"
transcripts <- file.path(home, ".claude", "projects", gsub("[^A-Za-z0-9]", "-", normalizePath(project)))
dir.create(transcripts, recursive = TRUE)
transcript <- file.path(transcripts, paste0(session_id, ".jsonl"))
turns <- as.integer(Sys.getenv("AUI_OLDER_TURNS", "70"))
result_bytes <- as.integer(Sys.getenv("AUI_OLDER_RESULT_BYTES", "270000"))
line <- function(type, uuid, parent, content, ...) as.character(jsonlite::toJSON(c(list(
  type = type, uuid = uuid, parentUuid = parent, sessionId = session_id, cwd = project,
  timestamp = "2026-12-15T00:00:00.000Z", message = list(role = type, content = content)
), list(...)), auto_unbox = TRUE, null = "null"))
turn_lines <- function(n, parent) {
  tag <- sprintf("TURN_%03d", n)
  c(
    line("user", paste0("u", n), parent, paste(tag, "question")),
    line("assistant", paste0("a", n), paste0("u", n), list(list(
      type = "tool_use", id = paste0("toolu_", n), name = "Bash", input = list(command = paste("echo", n))))),
    line("user", paste0("r", n), paste0("a", n), list(list(
      type = "tool_result", tool_use_id = paste0("toolu_", n), content = strrep("y", result_bytes), is_error = FALSE)),
      toolUseResult = list(stdout = paste("out", n), stderr = "", interrupted = FALSE)),
    line("assistant", paste0("b", n), paste0("r", n), list(list(type = "text", text = paste(tag, "answer"))))
  )
}
append_turns <- function(ns) {
  con <- file(transcript, "ab"); on.exit(close(con))
  for (n in ns) writeBin(charToRaw(paste0(paste(turn_lines(n, paste0("b", n - 1L)), collapse = "\n"), "\n")), con)
  Sys.setFileTime(transcript, Sys.time())
}
writeBin(charToRaw(paste0(paste(turn_lines(1L, NULL), collapse = "\n"), "\n")), transcript)
append_turns(2:turns)
storage <- file.path(home, ".shinyassistantui")
prep <- callr::r(function(lib, home, storage, transcript, project, session_id) {
  .libPaths(c(lib, .libPaths()))
  Sys.setenv(HOME = home, SHINYASSISTANTUI_HOME = storage)
  ns <- asNamespace("shinyAssistantUI")
  found <- ClaudeAgentSDK:::.find_session_file(session_id, project)
  stopifnot(identical(normalizePath(found), normalizePath(transcript)))
  sdk <- as.character(utils::packageVersion("ClaudeAgentSDK"))
  index <- ns$.build_claude_history_index(transcript, sdk_version = sdk)
  legacy <- index
  legacy$parser <- NULL
  legacy$revision <- ns$.claude_history_legacy_revision(legacy$source, sdk)
  sidecar <- ns$.claude_history_sidecar_path(transcript, ns$.claude_history_cache_root())
  ns$.write_history_sidecar(legacy, sidecar)
  list(version = as.character(utils::packageVersion("shinyAssistantUI")),
       path = find.package("shinyAssistantUI"), sidecar = file.exists(sidecar),
       entries = length(index$entries))
}, args = list(lib = lib, home = home, storage = storage, transcript = transcript,
               project = project, session_id = session_id))
cat(sprintf("transcript %.1f MB, %d entries, old sidecar written=%s, package %s from %s\n",
            file.size(transcript) / 1024^2, prep$entries, prep$sidecar, prep$version, prep$path))
stopifnot(identical(prep$version, expected_version), file.size(transcript) > 16 * 1024^2)

app <- callr::r_bg(function(root, port, lib) {
  .libPaths(c(lib, .libPaths()))
  setwd(root); suppressMessages(library(shiny))
  shiny::runApp("tests/verify/history_load_older_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, port = port, lib = lib), supervise = TRUE,
env = c(callr::rcmd_safe_env(), HOME = home, SHINYASSISTANTUI_HOME = storage,
        AUI_OLDER_PROJECT = project, AUI_OLDER_SESSION = session_id,
        R_LIBS_USER = Sys.getenv("R_LIBS_USER")),
stdout = tempfile("hlo-out-"), stderr = tempfile("hlo-err-"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit({ cleanup(); unlink(home, recursive = TRUE, force = TRUE) }, add = TRUE)
for (i in 1:300) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }
fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-62s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
chk("app started", app$is_alive(), if (!app$is_alive()) paste(tail(readLines(app$get_error_file()), 5), collapse = " | ") else "")
b <- ChromoteSession$new(width = 1100, height = 860)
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
count_js <- "Number(document.querySelector('[data-slot=aui_virtualized-messages]')?.dataset.messageCount||0)"
b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
waitf("document.querySelectorAll('[data-slot=aui_thread-list-item]').length>=3", 30)

# ── 1. growing large transcript + old sidecar: page to the earliest ──────────
t0 <- Sys.time()
chk("open the large session", isTRUE(open_session("Big growing")))
chk("newest page shows", waitf(sprintf("document.body.innerText.includes('TURN_%03d')", turns), 60),
    sprintf("(%.1f s)", as.numeric(difftime(Sys.time(), t0, units = "secs"))))
chk("Load older is offered", waitf("!!document.querySelector('[data-slot=aui_load_older]')", 10))
page_secs <- numeric()
grown <- turns
pages <- 0L
repeat {
  if (!isTRUE(ev("!!document.querySelector('[data-slot=aui_load_older]')"))) break
  # A reply in progress appends to the transcript before every older page.
  grown <- grown + 1L
  append_turns(grown)
  before <- ev(count_js)
  t1 <- Sys.time()
  ev("document.querySelector('[data-slot=aui_load_older]').click(); true")
  arrived <- waitf(sprintf("%s>%d || !!document.querySelector('[data-slot=aui_history_older_error]')", count_js, before), 30)
  page_secs <- c(page_secs, as.numeric(difftime(Sys.time(), t1, units = "secs")))
  pages <- pages + 1L
  if (!arrived || isTRUE(ev("!!document.querySelector('[data-slot=aui_history_older_error]')")) || pages > 40L) break
  waitf("!document.querySelector('[data-slot=aui_load_older][disabled]')", 5)
}
shot("10-big-paged")
chk("no older-page error while the transcript grows",
    isTRUE(ev("!document.querySelector('[data-slot=aui_history_older_error]')")),
    paste(ev("document.querySelector('[data-slot=aui_history_older_error]')?.dataset.error") %||% ""))
chk("older pages arrived", pages >= 3L, sprintf("(%d pages, median %.2f s, max %.2f s)", pages,
    stats::median(page_secs), max(page_secs)))
ev("(()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');v.style.scrollBehavior='auto';v.scrollTop=0;return true})()")
chk("the earliest turn is reached", waitf("document.body.innerText.includes('TURN_001')", 10),
    sprintf("(messages %s)", ev(count_js)))
chk("Load older is gone at the earliest page", isTRUE(ev("!document.querySelector('[data-slot=aui_load_older]')")))
chk("appended turns are not mixed into the older pages",
    !isTRUE(ev(sprintf("document.body.innerText.includes('TURN_%03d')", grown))))

# ── 2. an older page slower than the 15 s wait ───────────────────────────────
chk("open the slow session", isTRUE(open_session("Slow older")))
chk("its newest page shows", waitf("document.body.innerText.includes('PAGE NEWEST ARRIVED')", 10))
waitf("!!document.querySelector('[data-slot=aui_load_older]')", 5)
t2 <- Sys.time()
ev("document.querySelector('[data-slot=aui_load_older]').click(); true")
chk("Loading older is shown first", waitf("document.querySelector('[data-slot=aui_load_older]')?.disabled===true", 3))
chk("after the wait: taking longer + Retry, not endless loading",
    waitf("document.querySelector('[data-slot=aui_history_older_error]')?.dataset.error==='stalled'&&!!document.querySelector('[data-slot=aui_history_older_retry]')", 18),
    sprintf("(at %.1f s)", as.numeric(difftime(Sys.time(), t2, units = "secs"))))
shot("20-older-stalled")
chk("the late older page is still shown", waitf("document.body.innerText.includes('PAGE SLOW ARRIVED')", 10),
    sprintf("(at %.1f s)", as.numeric(difftime(Sys.time(), t2, units = "secs"))))
chk("the stalled notice is gone", isTRUE(ev("!document.querySelector('[data-slot=aui_history_older_error]')")))

# ── 3. an older page that R cannot read ──────────────────────────────────────
chk("open the failing session", isTRUE(open_session("Failing older")))
chk("its newest page shows", waitf("document.body.innerText.includes('PAGE NEWEST ARRIVED')", 10))
waitf("!!document.querySelector('[data-slot=aui_load_older]')", 5)
ev("document.querySelector('[data-slot=aui_load_older]').click(); true")
chk("the error is shown with Retry",
    waitf("document.querySelector('[data-slot=aui_history_older_error]')?.dataset.error==='index-failed'&&!!document.querySelector('[data-slot=aui_history_older_retry]')", 5))
shot("30-older-error")
ev("document.querySelector('[data-slot=aui_history_older_retry]').click(); true")
chk("Retry loads the page", waitf("document.body.innerText.includes('PAGE RETRIED ARRIVED')", 10))
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("HISTORY_LOAD_OLDER_DONE\n")

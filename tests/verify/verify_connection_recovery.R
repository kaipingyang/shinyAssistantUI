#!/usr/bin/env Rscript
# Plan 194 — after a lost connection (long idle, laptop sleep, proxy closing the
# WebSocket) the addin page says so, reloads itself when the app still answers,
# and reports the gap in diagnostics. A stopped app gives a clear message and no
# reload loop; Quit never triggers a reconnect. Apps run the way the Background
# Job runs them (`.claude_run_in_job`), with a temporary HOME.
#   Rscript tests/verify/verify_connection_recovery.R
#   AUI_SHOTS=/tmp/plan194-shots Rscript tests/verify/verify_connection_recovery.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
source("tests/verify/browser_nav.R")
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
work <- tempfile("conn-recovery-")
dir.create(file.path(work, "home"), recursive = TRUE)
start_app <- function(name) {
  project <- file.path(work, name); dir.create(project, showWarnings = FALSE)
  spec <- file.path(work, paste0(name, ".rds"))
  saveRDS(list(project = normalizePath(project), prewarm = FALSE, permission_mode = "default",
               .claude_bg_nonce = paste0("nonce-", name), .claude_bg_mode = "chat"), spec)
  port <- httpuv::randomPort()
  proc <- callr::r_bg(function(spec, port, work, name) {
    Sys.setenv(SHINYASSISTANTUI_HOME = file.path(work, "storage"), HOME = file.path(work, "home"),
               SHINYASSISTANTUI_DIAGNOSTICS = "1")
    run <- getFromNamespace(".claude_run_in_job", "shinyAssistantUI")
    run(spec, port, log_path = file.path(work, paste0(name, ".log")), nonce = paste0("nonce-", name), mode = "chat")
  }, args = list(spec = spec, port = port, work = work, name = name), supervise = TRUE,
  stdout = file.path(work, paste0(name, ".out")), stderr = file.path(work, paste0(name, ".err")))
  for (i in 1:300) { if (!proc$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }
  list(proc = proc, port = port)
}
a <- start_app("alpha")
z <- NULL
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() a$proc)
on.exit(if (!is.null(z)) try(z$proc$kill_tree(), silent = TRUE), add = TRUE)
on.exit(cleanup(), add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-62s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
b <- ChromoteSession$new(width = 1100, height = 760)
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 15) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
shot <- function(name) if (nzchar(shots)) writeBin(
  jsonlite::base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
open_page <- function(port) {
  aui_navigate(b, sprintf("http://127.0.0.1:%d/", port))
  waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 40)
}
banner <- "document.querySelector('[data-slot=aui_connection_lost]')"

# 1. The connection drops while the app keeps running: the page reloads itself.
chk("alpha app is up", open_page(a$port))
chk("diagnostics are enabled for the page", waitf("!!document.querySelector('.aui-root')", 5))
ev("window.__beforeReload = true")
ev("Shiny.shinyapp.$socket.close(); true")
chk("a lost connection is announced", waitf(paste0("!!", banner), 5),
    ev(paste0(banner, "?.getAttribute('data-phase')")) %||% "")
shot("60-connection-lost")
chk("the page reloads by itself and mounts again",
    waitf("window.__beforeReload!==true&&!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30))
chk("after the reload the banner is gone and the app is connected",
    waitf(paste0("!", banner, "&&!!(window.Shiny&&Shiny.shinyapp&&Shiny.shinyapp.isConnected())"), 10))
# Diagnostics are batched; wait for the gap row to be written.
diag_files <- character(); gaps <- character()
for (i in 1:40) {
  diag_files <- list.files(work, pattern = "^diag-.*\\.jsonl$", recursive = TRUE, full.names = TRUE, all.files = TRUE)
  gaps <- unlist(lapply(diag_files, function(f) grep("connection_gap", readLines(f, warn = FALSE), value = TRUE, fixed = TRUE)))
  if (length(gaps)) break
  Sys.sleep(0.5)
}
chk("diagnostics record the gap (auto_reload)", length(gaps) >= 1L && any(grepl("auto_reload", gaps, fixed = TRUE)),
    if (length(gaps)) substr(gaps[[1]], 1, 160) else sprintf("%d diagnostics files", length(diag_files)))

# 2. The app is gone (job stopped or crashed): a clear message, no reload loop.
z <- start_app("zeta")
chk("zeta app is up", open_page(z$port))
ev("window.__zetaPage = true")
z$proc$kill()
chk("a stopped app is reported as not responding",
    waitf(paste0(banner, "?.getAttribute('data-phase')==='unreachable'"), 20),
    ev(paste0(banner, "?.textContent")) %||% "")
Sys.sleep(12)
chk("no reload loop while the app is gone", isTRUE(ev("window.__zetaPage===true")))
shot("61-app-not-responding")

# 3. Quit addin is an intended disconnect: no reconnect.
chk("alpha app reopens", open_page(a$port))
ev("window.__beforeQuit = true")
ev("document.querySelector('[data-slot=aui_addin_quit]').click()")
waitf("!!document.querySelector('[data-slot=aui_addin_quit_confirm_button]')", 5)
ev("document.querySelector('[data-slot=aui_addin_quit_confirm_button]').click()")
chk("Quit shows the stopped screen", waitf("document.querySelector('[data-slot=aui_addin_stopped]')?.getAttribute('data-phase')==='stopped'", 15))
Sys.sleep(8)
chk("Quit does not trigger a reconnect or a reload",
    isTRUE(ev(paste0("window.__beforeQuit===true&&!", banner))))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("CONNECTION_RECOVERY_DONE\n")

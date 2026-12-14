#!/usr/bin/env Rscript
# Regression gate for "switching folder needs a second click": one click on the native
# picker must update the working-dir bar and the session list without any further input.
# AUI_PICK_DEFER=1 runs the fixture with the deferred push.
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()

main <- function() {
  root <- normalizePath(".")
  port <- httpuv::randomPort()
  app <- browser <- NULL
  cleanup <- make_verification_cleanup(function() browser, function() app, character())
  on.exit(cleanup(), add = TRUE)
  app <- callr::r_bg(function(root, port, defer) {
    setwd(root); Sys.setenv(AUI_PICK_DEFER = defer)
    shiny::runApp("tests/verify/working_dir_native_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
  }, args = list(root = root, port = port, defer = Sys.getenv("AUI_PICK_DEFER", "")))
  for (i in 1:300) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }
  browser <- ChromoteSession$new(width = 1100, height = 800)
  errors <- list()
  browser$Runtime$enable()
  browser$Runtime$exceptionThrown(callback_ = function(e) errors[[length(errors) + 1L]] <<- e$exceptionDetails$text)
  browser$Runtime$consoleAPICalled(callback_ = function(e) if (identical(e$type, "error")) errors[[length(errors) + 1L]] <<- e$args)
  value <- function(code) browser$Runtime$evaluate(code, returnByValue = TRUE)$result$value
  wait_for <- function(code, secs) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(value(code))) return(TRUE); Sys.sleep(0.1) }; FALSE }
  click <- function(sel) {
    p <- value(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return null;const r=e.getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2}})()", toJSON(sel, auto_unbox = TRUE)))
    if (is.null(p)) stop("missing ", sel)
    browser$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
    browser$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
  }
  dir_is <- function(name) sprintf("(document.querySelector('[data-slot=aui_working_dir]')?.getAttribute('data-working-dir')||'').endsWith(%s)", toJSON(name, auto_unbox = TRUE))
  session_is <- function(name) sprintf("document.body.innerText.includes(%s)", toJSON(paste(name, "session"), auto_unbox = TRUE))

  browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); browser$Page$loadEventFired()
  stopifnot(wait_for(dir_is("dir-A"), 20), wait_for(session_is("dir-A"), 10))
  results <- list()
  for (target in c("dir-B", "dir-A")) {
    click("[data-slot=aui_working_dir_change]")
    t0 <- Sys.time()
    ok <- wait_for(paste(dir_is(target), "&&", session_is(target)), 10)
    results[[target]] <- list(ok = ok, seconds = round(as.numeric(difftime(Sys.time(), t0, units = "secs")), 1))
    cat(sprintf("[%s] one click switches to %s (%.1fs)\n", if (ok) "PASS" else "FAIL", target, results[[target]]$seconds))
    if (!ok) break
  }
  failed <- !all(vapply(results, `[[`, TRUE, "ok")) || length(errors)
  cat("WORKING_DIR_NATIVE_DONE", if (failed) "FAIL" else "PASS", "page_errors=", length(errors), "\n")
  if (failed) stop("folder switch needed more than one click")
}
main()

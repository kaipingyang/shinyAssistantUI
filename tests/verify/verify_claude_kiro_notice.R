#!/usr/bin/env Rscript
# Gate (AUI_KIRO_STATUS=outdated|missing): claude-kiro notice -> Upgrade/Install opens the shipped installer app in a
# new tab (opened at click time, then navigated) -> Later hides the notice.
# AUI_KIRO_STATUS=current-flow: Install -> the launcher turns current while the app
# runs gc() every second -> the installer must stay alive (field report 2026-12-02)
# -> Settings "claude-kiro setup" reopens that same installer.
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
  status <- Sys.getenv("AUI_KIRO_STATUS", "outdated")
  stopifnot(status %in% c("outdated", "missing", "current-flow"))
  flow <- identical(status, "current-flow")
  status_file <- tempfile("kiro-status-")
  writeLines(if (flow) "missing" else status, status_file)
  if (flow) status <- "missing"
  app <- callr::r_bg(function(root, port, status, status_file, flow) {
    setwd(root); Sys.setenv(AUI_KIRO_STATUS = status, AUI_KIRO_STATUS_FILE = status_file)
    if (flow) Sys.setenv(AUI_KIRO_GC = "1")
    shiny::runApp("tests/verify/claude_kiro_notice_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
  }, args = list(root = root, port = port, status = status, status_file = status_file, flow = flow), supervise = TRUE)
  for (i in 1:300) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }
  browser <- ChromoteSession$new(width = 1000, height = 760)
  errors <- list()
  browser$Runtime$enable()
  browser$Runtime$exceptionThrown(callback_ = function(e) errors[[length(errors) + 1L]] <<- e$exceptionDetails$text)
  browser$Runtime$consoleAPICalled(callback_ = function(e) if (identical(e$type, "error")) errors[[length(errors) + 1L]] <<- e$args)
  value <- function(code) browser$Runtime$evaluate(code, returnByValue = TRUE)$result$value
  wait_for <- function(code, secs) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(value(code))) return(TRUE); Sys.sleep(0.2) }; FALSE }
  click <- function(sel) {
    p <- value(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return null;const r=e.getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2}})()", toJSON(sel, auto_unbox = TRUE)))
    if (is.null(p)) stop("missing ", sel)
    browser$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
    browser$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
  }
  check <- list()
  record <- function(name, ok) { check[[name]] <<- isTRUE(ok); cat(sprintf("[%s] %s\n", if (isTRUE(ok)) "PASS" else "FAIL", name)) }

  browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); browser$Page$loadEventFired()
  record(paste("notice shows for a", status, "launcher"),
         wait_for(sprintf("document.querySelector('[data-slot=aui_claude_kiro_notice]')?.dataset.status==='%s'", status), 20))
  record("button label matches", identical(
    value("document.querySelector('[data-slot=aui_claude_kiro_upgrade]')?.textContent"),
    if (status == "missing") "Install" else "Upgrade"))
  before <- vapply(browser$parent$Target$getTargets()$targetInfos, function(t) t$targetId, "")
  click("[data-slot=aui_claude_kiro_upgrade]")
  record("installer state reaches the page",
         wait_for("document.querySelector('[data-slot=aui_claude_kiro_notice]')?.dataset.status==='installer'", 90))
  url <- value("document.querySelector('[data-slot=aui_claude_kiro_link]')?.href || ''")
  record("installer URL is http(s)", grepl("^http://127\\.0\\.0\\.1:[0-9]+/$", url))
  # The tab opened at click time must now show the installer.
  tab_url <- ""
  t <- Sys.time() + 20
  while (Sys.time() < t) {
    infos <- browser$parent$Target$getTargets()$targetInfos
    new <- Filter(function(x) identical(x$type, "page") && !(x$targetId %in% before), infos)
    if (length(new) && identical(new[[1]]$url, url)) { tab_url <- new[[1]]$url; break }
    Sys.sleep(0.25)
  }
  record("pre-opened tab navigated to the installer", nzchar(url) && identical(tab_url, url))
  page <- tryCatch(paste(readLines(url, warn = FALSE), collapse = "\n"), error = function(e) "")
  record("installer page is the setup-claude-kiro app", grepl("claude-kiro", page, ignore.case = TRUE))
  if (flow) {
    alive <- function() isTRUE(tryCatch(nzchar(paste(readLines(url, warn = FALSE), collapse = "")),
                                         error = function(e) FALSE))
    writeLines("current", status_file)
    record("notice hides once claude-kiro is current",
           wait_for("!document.querySelector('[data-slot=aui_claude_kiro_notice]')", 15))
    Sys.sleep(5)    # several watch ticks and gc() runs
    record("installer survives gc after the launcher turned current", alive())
    click("button[aria-label=Settings]")
    record("Settings shows claude-kiro setup",
           wait_for("!!document.querySelector('[data-slot=aui_claude_kiro_setup] button')", 10))
    before2 <- vapply(browser$parent$Target$getTargets()$targetInfos, function(t) t$targetId, "")
    click("[data-slot=aui_claude_kiro_setup] button")
    record("Settings reopens the same installer",
           wait_for(sprintf("document.querySelector('[data-slot=aui_claude_kiro_link]')?.href===%s",
                            toJSON(url, auto_unbox = TRUE)), 20))
    t <- Sys.time() + 20; tab2 <- ""
    while (Sys.time() < t) {
      infos <- browser$parent$Target$getTargets()$targetInfos
      new <- Filter(function(x) identical(x$type, "page") && !(x$targetId %in% before2), infos)
      if (length(new) && identical(new[[1]]$url, url)) { tab2 <- new[[1]]$url; break }
      Sys.sleep(0.25)
    }
    record("Settings click navigated a new tab to the installer", identical(tab2, url))
    click("button[aria-label=Settings]")
  }
  click("[data-slot=aui_claude_kiro_dismiss]")
  record("Later hides the notice",
         wait_for("!document.querySelector('[data-slot=aui_claude_kiro_notice]')", 10))
  record("no page errors", length(errors) == 0L)
  ok <- all(unlist(check))
  cat("CLAUDE_KIRO_NOTICE_DONE", if (ok) "PASS" else "FAIL", "page_errors=", length(errors), "\n")
  if (!ok) stop("claude-kiro notice gate failed")
}
main()

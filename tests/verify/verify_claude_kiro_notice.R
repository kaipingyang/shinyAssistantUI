#!/usr/bin/env Rscript
# Gate (AUI_KIRO_STATUS=outdated|missing): claude-kiro notice -> Upgrade/Install opens the shipped installer app in a
# new tab (opened at click time, then navigated) -> Later hides the notice.
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()

main <- function() {
  root <- normalizePath(".")
  port <- httpuv::randomPort()
  app <- browser <- NULL
  cleanup <- make_verification_cleanup(function() browser, function() app, character())
  on.exit(cleanup(), add = TRUE)
  status <- Sys.getenv("AUI_KIRO_STATUS", "outdated")
  stopifnot(status %in% c("outdated", "missing"))
  app <- callr::r_bg(function(root, port, status) {
    setwd(root); Sys.setenv(AUI_KIRO_STATUS = status)
    shiny::runApp("tests/verify/claude_kiro_notice_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
  }, args = list(root = root, port = port, status = status), supervise = TRUE)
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
  click("[data-slot=aui_claude_kiro_dismiss]")
  record("Later hides the notice",
         wait_for("!document.querySelector('[data-slot=aui_claude_kiro_notice]')", 10))
  record("no page errors", length(errors) == 0L)
  ok <- all(unlist(check))
  cat("CLAUDE_KIRO_NOTICE_DONE", if (ok) "PASS" else "FAIL", "page_errors=", length(errors), "\n")
  if (!ok) stop("claude-kiro notice gate failed")
}
main()

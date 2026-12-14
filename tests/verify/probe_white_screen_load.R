#!/usr/bin/env Rscript
# Batch 4 probe 2: time-to-visible for the real addin on a project with a very large
# session (set AUI_WHITE_PROJECT). Read-only use of ~/.claude; prewarm off; no prompt is sent.
# Measures first HTTP byte, widget mount and history rendering on load and on reload,
# and whether the R process answers HTTP while the history is being opened.
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()

main <- function() {
  root <- normalizePath(".")
  project <- Sys.getenv("AUI_WHITE_PROJECT")
  if (!nzchar(project)) stop("set AUI_WHITE_PROJECT to a project with a very large session")
  out <- file.path(root, ".kiro/verification-evidence", paste0("white-load-", format(Sys.time(), "%Y%m%d-%H%M%S")))
  dir.create(out, recursive = TRUE)
  port <- httpuv::randomPort()
  logs <- file.path(out, c("app-stdout.log", "app-stderr.log"))
  app <- browser <- NULL
  cleanup <- make_verification_cleanup(function() browser, function() app, character())
  on.exit(cleanup(), add = TRUE)
  app <- callr::r_bg(function(port, project) {
    suppressMessages({ library(shiny); library(shinyAssistantUI) })
    a <- shinyAssistantUI:::.claude_chat_app(project = project, prewarm = FALSE)
    shiny::runApp(a, host = "127.0.0.1", port = port, launch.browser = FALSE)
  }, args = list(port = port, project = project), stdout = logs[[1]], stderr = logs[[2]])
  for (i in 1:600) { if (!app$is_alive() || any(grepl("Listening on", readLines(logs[[2]], warn = FALSE)))) break; Sys.sleep(0.1) }
  ttfb <- function() { t <- Sys.time(); ok <- tryCatch({ readLines(url(sprintf("http://127.0.0.1:%d/", port)), warn = FALSE); TRUE }, error = function(e) FALSE); round(as.numeric(difftime(Sys.time(), t, units = "secs")), 2) }

  browser <- ChromoteSession$new(width = 1200, height = 900)
  value <- function(code) tryCatch(browser$Runtime$evaluate(code, returnByValue = TRUE, timeout = 5)$result$value, error = function(e) NULL)
  timed <- function(code, secs = 240) { t <- Sys.time(); repeat { if (isTRUE(value(code))) break; if (difftime(Sys.time(), t, units = "secs") > secs) return(NA); Sys.sleep(0.2) }; round(as.numeric(difftime(Sys.time(), t, units = "secs")), 1) }
  composer <- "!!document.querySelector('.aui-lexical-input[contenteditable=true]')"
  res <- list(ttfb_cold = ttfb())
  browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port))
  res$mount_s <- timed(composer)
  # open the newest conversation in the list (the large one in the report)
  open_s <- NA
  Sys.sleep(3)
  res$threads <- value("document.querySelectorAll('[data-slot=aui_thread-list-item]').length")
  clicked <- value("(()=>{const i=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].filter(e=>!/^New chat/.test(e.innerText.trim())).map(e=>e.querySelector('[data-slot=aui_thread-list-item-trigger]'))[0];if(!i)return false;i.click();return true})()")
  if (isTRUE(clicked)) {
    t <- Sys.time()
    probe <- callr::r_bg(function(port) { t <- Sys.time(); try(readLines(url(sprintf("http://127.0.0.1:%d/", port)), warn = FALSE), silent = TRUE); as.numeric(difftime(Sys.time(), t, units = "secs")) }, args = list(port = port))
    res$open_history_s <- timed("document.body.innerText.includes('UAT 日志解析写好了')", 300)
    probe$wait(300000); res$http_while_opening_s <- round(probe$get_result(), 1)
  }
  browser$screenshot(file.path(out, "after-open.png"), show = FALSE)
  browser$Page$reload()
  res$reload_mount_s <- timed(composer)
  res$reload_history_s <- timed("document.body.innerText.includes('UAT 日志解析写好了')", 300)
  browser$screenshot(file.path(out, "after-reload.png"), show = FALSE)
  res$clicked <- isTRUE(clicked)
  cat("WHITE_LOAD", toJSON(res, auto_unbox = TRUE), "\n")
  writeLines(toJSON(res, auto_unbox = TRUE, pretty = TRUE), file.path(out, "results.json"))
  cat("evidence=", out, "\n")
}
main()

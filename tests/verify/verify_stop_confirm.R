#!/usr/bin/env Rscript
# 0.5.8.9057: Stop asks first when it would also end background agents (Claude Code
# ends every background sub-agent on an SDK interrupt); otherwise it stops at once.
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R")
source("tests/verify/window_error_capture.R")

main <- function() {
  project <- normalizePath(".", winslash = "/", mustWork = TRUE)
  home <- Sys.getenv("AUI_VERIFY_LIB", .libPaths()[1])
  stopifnot(identical(normalizePath(.libPaths()[1], winslash = "/"), home))
  port <- httpuv::randomPort()
  logs <- c(tempfile("stop-confirm-out-"), tempfile("stop-confirm-err-"))
  app <- browser <- NULL
  cleanup <- make_verification_cleanup(function() browser, function() app, logs)
  on.exit(cleanup(), add = TRUE)

  app <- callr::r_bg(function(project, home, port) {
    .libPaths(c(home, .libPaths()))
    setwd(project)
    library(shinyAssistantUI, lib.loc = home)
    stopifnot(identical(normalizePath(find.package("shinyAssistantUI")),
                        file.path(home, "shinyAssistantUI")))
    shiny::runApp("tests/verify/stop_confirm_app.R", host = "127.0.0.1",
                  port = port, launch.browser = FALSE)
  }, args = list(project = project, home = home, port = port),
  stdout = logs[[1]], stderr = logs[[2]], user_profile = FALSE, system_profile = FALSE)
  for (i in seq_len(160L)) {
    if (!app$is_alive()) break
    if (file.exists(logs[[2]]) && any(grepl("Listening on", readLines(logs[[2]], warn = FALSE), fixed = TRUE))) break
    Sys.sleep(0.1)
  }
  if (!app$is_alive()) stop(paste(tail(readLines(logs[[2]], warn = FALSE), 30), collapse = "\n"))

  chromote::set_chrome_args(unique(c(chromote::default_chrome_args(),
    "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
  browser <- ChromoteSession$new(width = 900, height = 820)
  stage <- "boot"
  window_errors <- capture_browser_window_errors(browser, function() stage)
  console_errors <- runtime_errors <- network_errors <- list()
  browser$Network$enable()
  browser$Runtime$consoleAPICalled(callback_ = function(event) {
    if (identical(event$type, "error")) console_errors[[length(console_errors) + 1L]] <<- event
  })
  browser$Runtime$exceptionThrown(callback_ = function(event) {
    runtime_errors[[length(runtime_errors) + 1L]] <<- event
  })
  browser$Network$loadingFailed(callback_ = function(event) {
    if (!isTRUE(event$canceled)) network_errors[[length(network_errors) + 1L]] <<- event
  })
  value <- function(code) {
    result <- browser$Runtime$evaluate(code, returnByValue = TRUE, awaitPromise = TRUE)
    if (!is.null(result$exceptionDetails)) stop(result$exceptionDetails$text, call. = FALSE)
    result$result$value
  }
  wait <- function(code, timeout = 15) {
    deadline <- Sys.time() + timeout
    repeat {
      if (isTRUE(tryCatch(value(code), error = function(error) FALSE))) return(invisible(TRUE))
      if (!app$is_alive() || Sys.time() >= deadline) {
        cat("STOP_CONFIRM_BODY ", tryCatch(value("document.body.innerText"), error = function(error) "<unavailable>"), "\n", sep = "")
        if (file.exists(logs[[2]])) cat(tail(readLines(logs[[2]], warn = FALSE), 30), sep = "\n")
        stop("Timed out: ", code, call. = FALSE)
      }
      Sys.sleep(0.05)
    }
  }
  click <- function(selector) {
    point <- value(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return null;const r=e.getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2}})()",
      toJSON(selector, auto_unbox = TRUE)))
    stopifnot(!is.null(point))
    browser$Input$dispatchMouseEvent(type = "mouseMoved", x = point$x, y = point$y)
    browser$Input$dispatchMouseEvent(type = "mousePressed", x = point$x, y = point$y, button = "left", clickCount = 1L)
    browser$Input$dispatchMouseEvent(type = "mouseReleased", x = point$x, y = point$y, button = "left", clickCount = 1L)
  }
  key <- function(key, code, vk, modifiers = 0L) {
    browser$Input$dispatchKeyEvent(type = "keyDown", key = key, code = code,
      windowsVirtualKeyCode = vk, modifiers = modifiers)
    browser$Input$dispatchKeyEvent(type = "keyUp", key = key, code = code,
      windowsVirtualKeyCode = vk, modifiers = modifiers)
  }

  cancels <- function() as.character(fromJSON(value("document.getElementById('cancels').textContent")))
  send <- function(text) {
    click(".aui-lexical-input[contenteditable=true]")
    browser$Input$insertText(text = text)
    key("Enter", "Enter", 13L)
    wait(sprintf("document.body.innerText.includes(%s)", toJSON(paste("working on", text), auto_unbox = TRUE)))
    wait("!!document.querySelector('.aui-composer-cancel')")
  }
  dialog <- "document.querySelector('[data-slot=aui_stop_confirm]')"
  stopped <- function(n) wait(sprintf("!document.querySelector('.aui-composer-cancel') && JSON.parse(document.getElementById('cancels').textContent||'[]').length===%d", n))

  browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port))
  browser$Page$loadEventFired()
  wait("!!document.querySelector('.aui-lexical-input[contenteditable=true]')")

  # 1. Nothing in the background: Stop stops at once.
  stage <- "plain"
  send("plain")
  click(".aui-composer-cancel")
  stopped(1L)
  stopifnot(isFALSE(value(sprintf("!!%s", dialog))))

  # 2. A foreground agent only (not in the background snapshot): no question.
  stage <- "foreground"
  send("foreground")
  click(".aui-composer-cancel")
  stopped(2L)
  stopifnot(isFALSE(value(sprintf("!!%s", dialog))))

  # 3. Two background agents plus a shell and a Monitor: Stop asks first.
  stage <- "agents-ask"
  send("agents")
  wait("!!document.querySelector('[data-slot=aui_background_activity]')")
  click(".aui-composer-cancel")
  wait(sprintf("!!%s", dialog))
  text <- value(sprintf("%s.textContent", dialog))
  stopifnot(grepl("Stopping will also end 2 background agents. Stop anyway?", text, fixed = TRUE))
  stopifnot(identical(value(sprintf("%s.getAttribute('data-agent-count')", dialog)), "2"))
  # The safe choice has the focus.
  wait("document.activeElement && document.activeElement.hasAttribute('data-stop-cancel')")

  stage <- "agents-cancel"
  click("[data-stop-cancel]")
  wait(sprintf("!%s", dialog))
  Sys.sleep(0.5)
  stopifnot(length(cancels()) == 2L, isTRUE(value("!!document.querySelector('.aui-composer-cancel')")))

  stage <- "agents-escape"
  click(".aui-composer-cancel")
  wait(sprintf("!!%s", dialog))
  key("Escape", "Escape", 27L)
  wait(sprintf("!%s", dialog))
  Sys.sleep(0.5)
  stopifnot(length(cancels()) == 2L, isTRUE(value("!!document.querySelector('.aui-composer-cancel')")))

  # Esc in the composer stops like the button, so it asks too.
  stage <- "composer-escape"
  click(".aui-lexical-input[contenteditable=true]")
  key("Escape", "Escape", 27L)
  wait(sprintf("!!%s", dialog))
  Sys.sleep(0.3)
  stopifnot(length(cancels()) == 2L)

  stage <- "agents-confirm"
  click("[data-stop-confirm]")
  stopped(3L)
  stopifnot(identical(cancels(), c("plain", "foreground", "agents")))
  stopifnot(isFALSE(value(sprintf("!!%s", dialog))))

  stopifnot(length(console_errors) == 0L, length(runtime_errors) == 0L,
            length(window_errors()) == 0L, length(network_errors) == 0L)
  cat("STOP_CONFIRM_DONE version=", as.character(packageVersion("shinyAssistantUI", lib.loc = home)),
      " cancels=", length(cancels()), " console=0 runtime=0 window=0 network=0\n", sep = "")
  cleanup()
}

main()

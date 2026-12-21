# OPT-009 gate: acknowledged model switching through the real make_claude_handler
# action path, with the scripted local client of model_switch_ack_app.R
# (MODEL_SWITCH_ACK_FAKE=1): no CLI, no model contact. Installed HOME package only.
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({
  library(callr)
  library(chromote)
  library(jsonlite)
})

main <- function() {
  source("tests/verify/ide_isolation.R", local = TRUE)
  source("tests/verify/owned_process_cleanup.R", local = TRUE)
  source("tests/verify/window_error_capture.R", local = TRUE)
  `%||%` <- function(x, y) if (is.null(x)) y else x
  project <- normalizePath(".", winslash = "/", mustWork = TRUE)
  expected <- file.path(Sys.getenv("AUI_VERIFY_LIB", .libPaths()[1]), "shinyAssistantUI")
  stopifnot(identical(normalizePath(find.package("shinyAssistantUI")), expected))
  port <- httpuv::randomPort()
  logs <- c(tempfile("aui-model-out-"), tempfile("aui-model-err-"))
  ack_log <- tempfile("aui-model-ack-", fileext = ".log")
  home <- tempfile("aui-model-home-")
  dir.create(home)
  browser <- NULL
  app <- callr::r_bg(function(project, port) {
    setwd(project)
    shiny::runApp("tests/verify/model_switch_ack_app.R",
                  host = "127.0.0.1", port = port, launch.browser = FALSE)
  }, args = list(project, port), stdout = logs[[1L]], stderr = logs[[2L]],
  env = c(callr::rcmd_safe_env(), MODEL_SWITCH_ACK_FAKE = "1",
          MODEL_SWITCH_ACK_LOG = ack_log, HOME = home,
          SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"),
          R_LIBS_USER = dirname(expected)))
  cleanup <- make_verification_cleanup(function() browser, function() app,
                                       c(logs, ack_log, home))
  on.exit(cleanup(), add = TRUE)
  for (i in seq_len(300L)) {
    if (!app$is_alive()) stop(paste(readLines(logs[[2L]], warn = FALSE), collapse = "\n"))
    if (file.exists(logs[[2L]]) &&
        any(grepl("Listening on", readLines(logs[[2L]], warn = FALSE)))) break
    Sys.sleep(0.1)
  }
  chromote::set_chrome_args(unique(c(
    chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox",
    "--disable-gpu", "--disable-breakpad", "--disable-crash-reporter", "--no-crash-upload"
  )))
  browser <- ChromoteSession$new(width = 1000, height = 820)
  errors <- character()
  window_errors <- capture_browser_window_errors(browser, function() "model-switch")
  browser$Runtime$consoleAPICalled(callback_ = function(event) {
    if (identical(event$type, "error")) errors <<- c(errors, paste(vapply(event$args, function(arg) {
      as.character(arg$value %||% arg$description %||% "")
    }, character(1)), collapse = " "))
  })
  browser$Runtime$exceptionThrown(callback_ = function(event) {
    errors <<- c(errors, event$exceptionDetails$exception$description %||% event$exceptionDetails$text)
  })
  value <- function(script) {
    result <- browser$Runtime$evaluate(script, returnByValue = TRUE)
    if (!is.null(result$exceptionDetails)) stop(result$exceptionDetails$text)
    result$result$value
  }
  wait_for <- function(script, timeout = 10) {
    deadline <- Sys.time() + timeout
    repeat {
      if (isTRUE(value(script))) return(TRUE)
      if (Sys.time() >= deadline) return(FALSE)
      Sys.sleep(0.05)
    }
  }
  failures <- character()
  check <- function(name, ok, detail = "") {
    cat(sprintf("[%s] %s %s\n", if (isTRUE(ok)) "PASS" else "FAIL", name, detail))
    if (!isTRUE(ok)) failures <<- c(failures, name)
    invisible(ok)
  }
  click_point <- function(script) {
    point <- value(script)
    if (is.null(point)) return(FALSE)
    for (type in c("mousePressed", "mouseReleased")) browser$Input$dispatchMouseEvent(
      type = type, x = point$x, y = point$y, button = "left", clickCount = 1L)
    TRUE
  }
  center_of <- function(selector, text = NULL) sprintf(paste0(
    "(()=>{const t=%s;const e=[...document.querySelectorAll(%s)].find(x=>!t||(x.innerText||'').includes(t));",
    "if(!e)return null;const r=e.getBoundingClientRect();",
    "if(r.width===0||r.bottom<0||r.top>innerHeight)return null;return {x:r.left+r.width/2,y:r.top+r.height/2};})()"),
    toJSON(text %||% "", auto_unbox = TRUE), toJSON(selector, auto_unbox = TRUE))
  choose_model <- function(label) {
    if (!click_point(center_of("[data-slot=model-selector-trigger]"))) return(FALSE)
    if (!wait_for(sprintf("!!%s", center_of("[data-slot=model-selector-item]", label)), 5)) return(FALSE)
    click_point(center_of("[data-slot=model-selector-item]", label))
  }
  trigger_text <- "(document.querySelector('[data-slot=model-selector-trigger]')?.innerText||'')"
  pending <- "document.querySelector('[data-slot=aui_model_control]')?.dataset.pending==='true'"
  ack_lines <- function() if (file.exists(ack_log)) readLines(ack_log, warn = FALSE) else character()

  browser$Page$navigate(sprintf("http://127.0.0.1:%d", port))
  browser$Page$loadEventFired()
  check("widget and model selector mount", wait_for(
    "!!document.querySelector('.aui-root')&&!!document.querySelector('[data-slot=model-selector-trigger]')", 30))
  check("initial model is Default", wait_for(sprintf("%s.includes('Default')", trigger_text), 5),
        value(trigger_text))

  # 1. Acknowledged switch: pending first, committed only after the ACK.
  check("choose Sonnet", choose_model("Sonnet"))
  check("Sonnet request shows pending", wait_for(pending, 2))
  check("trigger not committed before ACK", isTRUE(value(sprintf("!%s.includes('Sonnet')", trigger_text))),
        value(trigger_text))
  check("Sonnet committed after ACK", wait_for(sprintf("%s.includes('Sonnet')&&!(%s)", trigger_text, pending), 8),
        value(trigger_text))
  check("backend received set_model sonnet then ACK", all(c("SET_MODEL sonnet", "ACK sonnet") %in% ack_lines()))

  # 2. Rejected switch: error shown, previous model kept.
  check("choose Opus", choose_model("Opus"))
  check("rejection shows 'Model change failed'", wait_for(
    "document.querySelector('[data-slot=aui_model_error]')?.innerText==='Model change failed'", 8))
  check("rejected model is not committed", isTRUE(value(sprintf("%s.includes('Sonnet')&&!%s.includes('Opus')", trigger_text, trigger_text))),
        value(trigger_text))

  # 3. Late ACK: a submit during the pending switch waits for the ACK, then runs.
  check("choose Haiku", choose_model("Haiku"))
  check("Haiku pending ('Applying Haiku…')", wait_for(
    "(document.querySelector('[data-slot=aui_model_pending]')?.innerText||'').includes('Haiku')", 3))
  check("previous error cleared while pending", isTRUE(value("!document.querySelector('[data-slot=aui_model_error]')")))
  click_point(center_of(".aui-lexical-input[contenteditable='true']"))
  Sys.sleep(0.2)
  browser$Input$insertText(text = "model switch probe")
  Sys.sleep(0.15)
  for (type in c("keyDown", "keyUp")) browser$Input$dispatchKeyEvent(
    type = type, key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  check("submitted message appears", wait_for(
    "(document.querySelector('.aui-root')?.innerText||'').includes('model switch probe')", 5))
  Sys.sleep(0.8)
  check("no send before the late ACK", !any(ack_lines() == "SEND") ||
          which(ack_lines() == "ACK haiku")[1] < which(ack_lines() == "SEND")[1],
        paste(ack_lines(), collapse = " | "))
  check("Haiku committed after the late ACK", wait_for(sprintf("%s.includes('Haiku')&&!(%s)", trigger_text, pending), 10),
        value(trigger_text))
  check("reply arrives after the ACK", wait_for(
    "(document.querySelector('.aui-root')?.innerText||'').includes('MODEL_SWITCH_ACK_OK')", 15))
  lines <- ack_lines()
  check("only the scripted local client was used (no CLI, no model)",
        length(lines) > 0L && all(grepl("^(CLIENT|SET_MODEL|ACK|SEND)( |$)", lines)),
        paste(lines, collapse = " | "))
  check("send happened after ACK haiku",
        length(which(lines == "SEND")) >= 1L && which(lines == "ACK haiku")[1] < which(lines == "SEND")[1],
        paste(lines, collapse = " | "))

  Sys.sleep(0.4)
  check("console/runtime errors", length(errors) == 0L, paste(errors, collapse = " | "))
  check("direct window errors", length(window_errors()) == 0L)
  cleanup()
  if (length(failures)) stop("verification failed: ", paste(failures, collapse = ", "))
  cat("MODEL_SWITCH_ACK_VERIFY_DONE\n")
}
main()

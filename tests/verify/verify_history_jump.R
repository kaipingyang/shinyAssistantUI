# OPT-008 gate: sidebar search hit -> open session -> scroll to the matching message,
# open its turn footer, highlight briefly; older pages loaded when needed (bounded);
# an honest notice when the loaded history has no match. Installed HOME package only.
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
  for (file in c("shinyAssistantUI.js", "style.css")) {
    stopifnot(identical(
      unname(tools::md5sum(file.path(project, "inst/www", file))),
      unname(tools::md5sum(file.path(expected, "www", file)))
    ))
  }
  port <- httpuv::randomPort()
  logs <- c(tempfile("aui-jump-out-"), tempfile("aui-jump-err-"))
  browser <- NULL
  app <- callr::r_bg(function(project, port) {
    setwd(project)
    shiny::runApp("tests/verify/history_jump_app.R",
                  host = "127.0.0.1", port = port, launch.browser = FALSE)
  }, args = list(project, port), stdout = logs[[1L]], stderr = logs[[2L]])
  cleanup <- make_verification_cleanup(function() browser, function() app, logs)
  on.exit(cleanup(), add = TRUE)
  for (i in seq_len(150L)) {
    if (!app$is_alive()) stop(paste(readLines(logs[[2L]], warn = FALSE), collapse = "\n"))
    if (file.exists(logs[[2L]]) &&
        any(grepl("Listening on", readLines(logs[[2L]], warn = FALSE)))) break
    Sys.sleep(0.1)
  }
  chromote::set_chrome_args(unique(c(
    chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox",
    "--disable-gpu", "--disable-breakpad", "--disable-crash-reporter", "--no-crash-upload"
  )))
  browser <- ChromoteSession$new(width = 1100, height = 760)
  errors <- character()
  window_errors <- capture_browser_window_errors(browser, function() "history-jump")
  browser$Runtime$consoleAPICalled(callback_ = function(event) {
    if (identical(event$type, "error")) {
      errors <<- c(errors, paste(vapply(event$args, function(arg) {
        as.character(arg$value %||% arg$description %||% "")
      }, character(1)), collapse = " "))
    }
  })
  browser$Runtime$exceptionThrown(callback_ = function(event) {
    errors <<- c(errors, event$exceptionDetails$exception$description %||%
                    event$exceptionDetails$text)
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
  click_at <- function(selector) {
    point <- value(sprintf(paste0(
      "(()=>{const e=document.querySelector(%s);if(!e)return null;e.scrollIntoView({block:'nearest'});",
      "const r=e.getBoundingClientRect();return {x:r.left+Math.min(40,r.width/2),y:r.top+r.height/2};})()"),
      toJSON(selector, auto_unbox = TRUE)))
    if (is.null(point)) return(FALSE)
    for (type in c("mousePressed", "mouseReleased")) {
      browser$Input$dispatchMouseEvent(type = type, x = point$x, y = point$y,
                                       button = "left", clickCount = 1L)
    }
    TRUE
  }
  search_for <- function(text) {
    click_at("input[aria-label='Search history']")
    value("(()=>{const i=document.querySelector(\"input[aria-label='Search history']\");i.select();return true})()")
    browser$Input$dispatchKeyEvent(type = "keyDown", key = "Backspace", code = "Backspace",
                                   windowsVirtualKeyCode = 8L)
    browser$Input$dispatchKeyEvent(type = "keyUp", key = "Backspace", code = "Backspace",
                                   windowsVirtualKeyCode = 8L)
    if (nzchar(text)) browser$Input$insertText(text = text)
    Sys.sleep(0.3)
  }
  requests <- function() as.integer(value("document.querySelector('#history-request-count')?.innerText||'0'"))
  geometry <- "JSON.stringify((()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');const h=document.querySelector('[data-jump-highlight=true]');const r=h?.getBoundingClientRect(),vr=v?.getBoundingClientRect();return {top:v?.scrollTop,max:v?v.scrollHeight-v.clientHeight:null,id:h?.dataset.messageId,rowTop:r&&vr?r.top-vr.top:null,rowBottom:r&&vr?r.bottom-vr.top:null,vh:v?.clientHeight}})())"
  in_view <- paste0(
    "(()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');",
    "const h=document.querySelector('[data-jump-highlight=true]');if(!v||!h)return false;",
    "const r=h.getBoundingClientRect(),vr=v.getBoundingClientRect();",
    "return r.top>=vr.top-1&&r.top<vr.bottom-40;})()")

  browser$Page$navigate(sprintf("http://127.0.0.1:%d", port))
  browser$Page$loadEventFired()
  check("sessions arrive", wait_for("document.body.innerText.includes('Sapphire heron review')", 20))

  # 1. Match in the first loaded page (title hit; content has extra spaces/case).
  search_for("sapphire heron")
  check("search shows the hit", wait_for(
    "document.querySelectorAll('[data-slot=aui_thread-list-item]').length===1&&document.querySelector('[data-thread-id] [data-slot=aui_thread-list-item-trigger]')?.innerText.includes('Sapphire')"))
  before <- requests()
  click_at("[data-slot=aui_thread-list-item-trigger]")
  check("jump highlights the matching message", wait_for(
    "document.querySelector('[data-jump-highlight=true]')?.dataset.messageId==='sapphire-assistant-140'", 15),
    value(geometry))
  check("target is inside the viewport", wait_for(in_view, 3), value(geometry))
  check("viewport is not pinned to the bottom", isTRUE(value(
    "(()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');return v.scrollHeight-v.clientHeight-v.scrollTop>200})()")))
  check("target turn footer gap is open", isTRUE(value(
    "document.querySelector('[data-message-id=\"sapphire-assistant-140\"]')?.dataset.footer==='open'")))
  check("first-page match needs no older page", requests() - before == 1L, paste("requests", requests() - before))
  Sys.sleep(1.0)
  check("viewport holds the jump position (no pull to bottom)", wait_for(in_view, 1), value(geometry))
  check("highlight clears", wait_for("!document.querySelector('[data-jump-highlight]')", 5))
  check("footer gap collapses after the highlight", wait_for(
    "document.querySelector('[data-message-id=\"sapphire-assistant-140\"]')?.dataset.footer==='closed'", 3))

  # 2. Match three pages back (preview hit) -> bounded older-page loading.
  search_for("cobalt osprey")
  check("preview search hit", wait_for(
    "document.querySelectorAll('[data-slot=aui_thread-list-item]').length===1"))
  before <- requests()
  click_at("[data-slot=aui_thread-list-item-trigger]")
  check("older pages load until the match is found", wait_for(
    "document.querySelector('[data-jump-highlight=true]')?.dataset.messageId==='cobalt-assistant-100'", 25),
    value(geometry))
  check("older match is inside the viewport", wait_for(in_view, 3), value(geometry))
  check("exactly two older pages were requested", requests() - before == 3L,
        paste("requests", requests() - before))

  # 3. Renamed title: no loaded message matches -> honest notice.
  search_for("zircon renamed")
  before <- requests()
  click_at("[data-slot=aui_thread-list-item-trigger]")
  check("miss shows 'Match not in loaded history'", wait_for(
    "document.querySelector('[data-slot=aui_jump_notice]')?.innerText==='Match not in loaded history'", 25))
  check("miss stays bounded (<= 4 older pages)", requests() - before <= 5L, paste("requests", requests() - before))
  check("no row highlighted on a miss", isTRUE(value("!document.querySelector('[data-jump-highlight]')")))
  check("notice clears", wait_for("!document.querySelector('[data-slot=aui_jump_notice]')", 6))

  # 4. Plain click (no search) keeps the old open-at-bottom behaviour.
  search_for("")
  check("search cleared", wait_for("document.querySelectorAll('[data-slot=aui_thread-list-item]').length>=3&&!document.querySelector('[data-slot=aui_thread-list-outer-scroll]')?.dataset.searchQuery"))
  click_at("[data-thread-id='jump-sapphire'] [data-slot=aui_thread-list-item-trigger]")
  check("plain open shows the latest message at the bottom", wait_for(paste0(
    "(()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');",
    "return document.body.innerText.includes('sapphire answer 160')&&v.scrollHeight-v.clientHeight-v.scrollTop<8})()"), 15),
    value(geometry))
  check("plain open does not highlight", isTRUE(value("!document.querySelector('[data-jump-highlight]')")))

  Sys.sleep(0.4)
  check("console/runtime errors", length(errors) == 0L, paste(errors, collapse = " | "))
  check("direct window errors", length(window_errors()) == 0L)
  cleanup()
  if (length(failures)) stop("verification failed: ", paste(failures, collapse = ", "))
  cat("HISTORY_JUMP_VERIFY_DONE\n")
}
main()

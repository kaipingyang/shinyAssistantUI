#!/usr/bin/env Rscript
# Streaming-latency gate (Plan 170): a chunk must reach the page while the backend is
# still producing, not when the turn ends. Two handlers emit 20 chunks 100 ms apart:
#   "later"  - schedules each chunk on the event loop (the correct pattern);
#   "sync"   - sleeps between chunks inside one synchronous call (anti-pattern).
# For each chunk the browser records arrival time (MutationObserver on the text).
# PASS when, for "later", chunks arrive spread over the production window (first
# chunk long before the last) and per-chunk lag stays small.
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()

run_mode <- function(mode) {
  port <- httpuv::randomPort()
  app <- browser <- NULL
  cleanup <- make_verification_cleanup(function() browser, function() app, character())
  on.exit(cleanup(), add = TRUE)
  app <- callr::r_bg(function(port, mode) {
    suppressMessages({ library(shiny); library(shinyAssistantUI); library(promises) })
    handler <- function(message, on_chunk, on_done, ...) {
      n <- 20L
      if (identical(mode, "sync")) {
        for (i in seq_len(n)) { on_chunk(sprintf("[c%02d@%.3f] ", i, as.numeric(Sys.time()))); Sys.sleep(0.1) }
        on_done(); return(invisible(NULL))
      }
      promise(function(resolve, reject) {
        i <- 0L
        step <- function() {
          i <<- i + 1L
          on_chunk(sprintf("[c%02d@%.3f] ", i, as.numeric(Sys.time())))
          if (i < n) later::later(step, 0.1) else { on_done(); resolve(TRUE) }
        }
        later::later(step, 0.1)
      })
    }
    ui <- assistantUIPage(assistantUIOutput("chat", height = "100vh"))
    server <- function(input, output, session) assistantUIServer("chat", handler = handler)
    shiny::runApp(shinyApp(ui, server), port = port, launch.browser = FALSE)
  }, args = list(port = port, mode = mode))
  for (i in 1:300) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }
  browser <- ChromoteSession$new(width = 900, height = 700)
  value <- function(code) browser$Runtime$evaluate(code, returnByValue = TRUE)$result$value
  browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); browser$Page$loadEventFired()
  for (i in 1:150) { if (isTRUE(value("!!document.querySelector('.aui-lexical-input[contenteditable=true]')"))) break; Sys.sleep(0.2) }
  Sys.sleep(1)
  value("(()=>{window.__arr={};const seen=new Set();new MutationObserver(()=>{const t=document.body.innerText;for(const m of t.matchAll(/\\[c(\\d\\d)@([0-9.]+)\\]/g)){if(!seen.has(m[1])){seen.add(m[1]);window.__arr[m[1]]={sent:parseFloat(m[2]),seen:Date.now()/1000}}}}).observe(document.body,{subtree:true,childList:true,characterData:true});return true})()")
  p <- value("(()=>{const e=document.querySelector('.aui-lexical-input');const r=e.getBoundingClientRect();return {x:r.x+20,y:r.y+10}})()")
  browser$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
  browser$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
  browser$Input$insertText(text = "go")
  browser$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  browser$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  for (i in 1:100) { if (isTRUE(value("Object.keys(window.__arr).length>=20"))) break; Sys.sleep(0.2) }
  Sys.sleep(0.5)
  arr <- value("window.__arr")
  sent <- vapply(arr, `[[`, 0, "sent"); seen <- vapply(arr, `[[`, 0, "seen")
  lag <- seen - sent
  list(mode = mode, chunks = length(arr),
       produce_span_s = round(max(sent) - min(sent), 2),
       arrive_span_s = round(max(seen) - min(seen), 2),
       median_lag_ms = round(stats::median(lag) * 1000),
       max_lag_ms = round(max(lag) * 1000),
       first_chunk_lag_ms = round(lag[[which.min(sent)]] * 1000))
}

main <- function() {
  res <- lapply(c("later", "sync"), run_mode)
  for (r in res) cat("STREAM", toJSON(r, auto_unbox = TRUE), "\n")
  good <- res[[1]]
  ok <- good$chunks == 20 && good$arrive_span_s > 0.7 * good$produce_span_s && good$median_lag_ms < 300
  cat("STREAM_LATENCY_DONE", if (ok) "PASS" else "FAIL", "\n")
  if (!ok) stop("chunks were not delivered while the backend was producing")
}
main()

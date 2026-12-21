# OPT-021 diagnostic probe (not a gate): CPU profile + timeline trace of the
# cold open of the white-screen fixture's heavy 50-message first page.
#
# AUI_PROFILE_BUNDLE=/path/to/unminified/shinyAssistantUI.js (optional) is served
# in place of the installed bundle through CDP Fetch interception, so function
# names / source maps are readable. Outputs <AUI_PROFILE_OUT>/{profile,trace,summary}.json;
# analyse with tests/verify/analyze_heavy_history_trace.mjs. No model, no real history.
suppressPackageStartupMessages({
  library(callr)
  library(chromote)
  library(jsonlite)
})

main <- function() {
  source("tests/verify/ide_isolation.R", local = TRUE)
  source("tests/verify/owned_process_cleanup.R", local = TRUE)
  `%||%` <- function(x, y) if (is.null(x)) y else x
  out_dir <- Sys.getenv("AUI_PROFILE_OUT", tempfile("aui-heavy-trace-"))
  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
  bundle <- Sys.getenv("AUI_PROFILE_BUNDLE", "")
  project <- normalizePath(".", winslash = "/", mustWork = TRUE)
  port <- httpuv::randomPort()
  logs <- c(tempfile("aui-trace-out-"), tempfile("aui-trace-err-"))
  browser <- NULL
  app <- callr::r_bg(function(project, port) {
    setwd(project)
    shiny::runApp("tests/verify/white_screen_app.R",
                  host = "127.0.0.1", port = port, launch.browser = FALSE)
  }, args = list(project, port), stdout = logs[[1L]], stderr = logs[[2L]])
  cleanup <- make_verification_cleanup(function() browser, function() app, logs)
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
  browser <- ChromoteSession$new(width = 1200, height = 860)
  browser$Emulation$setFocusEmulationEnabled(enabled = TRUE)
  if (nzchar(bundle)) {
    body <- base64enc::base64encode(bundle)
    browser$Fetch$requestPaused(callback_ = function(event) {
      browser$Fetch$fulfillRequest(
        requestId = event$requestId, responseCode = 200L,
        responseHeaders = list(list(name = "Content-Type", value = "application/javascript")),
        body = body, wait_ = FALSE)
    })
    browser$Fetch$enable(patterns = list(list(urlPattern = "*shinyAssistantUI.js*")))
  }
  browser$Page$addScriptToEvaluateOnNewDocument(source = paste0(
    "(()=>{const s=window.__auiTrace={longTasks:[]};try{new PerformanceObserver(l=>{",
    "for(const e of l.getEntries())s.longTasks.push({start:e.startTime,duration:e.duration});",
    "}).observe({type:'longtask',buffered:true});}catch(e){}",
    # performance.mark on history frames, visible in the trace as blink.user_timing.
    "const N=window.WebSocket;window.WebSocket=class extends N{constructor(...a){super(...a);",
    "this.addEventListener('message',ev=>{const d=typeof ev.data==='string'?ev.data:'';",
    "if(d.includes('WHITE_ANSWER_150'))performance.mark('aui-history-newest');",
    "else if(d.includes('WHITE_ANSWER_133'))performance.mark('aui-history-older');});}};})();"))
  browser$Page$enable()
  browser$Runtime$enable()
  value <- function(script) {
    result <- browser$Runtime$evaluate(script, returnByValue = TRUE, timeout = 30000)
    if (!is.null(result$exceptionDetails)) stop(result$exceptionDetails$exception$description %||% result$exceptionDetails$text)
    result$result$value
  }
  wait_for <- function(script, timeout = 10) {
    deadline <- Sys.time() + timeout
    repeat {
      if (isTRUE(tryCatch(value(script), error = function(e) FALSE))) return(TRUE)
      if (Sys.time() >= deadline) return(FALSE)
      Sys.sleep(0.1)
    }
  }
  browser$Page$navigate(sprintf("http://127.0.0.1:%d", port))
  stopifnot(wait_for("document.querySelectorAll('[data-slot=aui_thread-list-item]').length>=100", 40))
  Sys.sleep(2)
  # AUI_PROFILE_SCENARIO: open (default) = cold open of the heavy session;
  # older = then "Load older" of a second heavy page; reload = then reload the page
  # (client persistence restores the thread, the server page replaces it).
  scenario <- Sys.getenv("AUI_PROFILE_SCENARIO", "open")
  fill_js <- paste0("(()=>{const l=document.querySelector('[data-slot=aui_virtualized-messages]');",
                    "return !!l&&(!l.dataset.progressivePending||l.dataset.progressivePending==='0');})()")
  click_big <- function() {
    click_at <- value(paste0(
      "(()=>{const e=[...document.querySelectorAll('[data-slot=aui_thread-list-item-trigger]')]",
      ".find(x=>(x.innerText||'').includes('Large white-screen history'));e.scrollIntoView({block:'nearest'});",
      "const r=e.getBoundingClientRect();const s=window.__auiTrace=window.__auiTrace||{longTasks:[]};if(!s.obs){s.obs=1;new PerformanceObserver(l=>{for(const x of l.getEntries())s.longTasks.push({start:x.startTime,duration:x.duration});}).observe({type:'longtask'});}s.clickAt=performance.now();",
      "return {x:r.left+20,y:r.top+r.height/2};})()"))
    for (type in c("mousePressed", "mouseReleased")) browser$Input$dispatchMouseEvent(
      type = type, x = click_at$x, y = click_at$y, button = "left", clickCount = 1L)
    stopifnot(wait_for("(document.querySelector('.aui-root')?.innerText||'').includes('WHITE_ANSWER_150')", 60))
    wait_for(fill_js, 30)
  }
  if (scenario != "open") { click_big(); Sys.sleep(2) }
  trace_chunks <- new.env(); trace_n <- 0L
  browser$Tracing$dataCollected(callback_ = function(event) {
    trace_n <<- trace_n + 1L; assign(sprintf("c%06d", trace_n), event$value, envir = trace_chunks)
  })
  browser$Profiler$enable()
  browser$Profiler$setSamplingInterval(interval = 200L)
  browser$Tracing$start(
    categories = Sys.getenv("AUI_TRACE_CATEGORIES", "devtools.timeline,disabled-by-default-devtools.timeline,blink.user_timing"),
    transferMode = "ReportEvents")
  browser$Profiler$start()
  if (scenario == "open") click_big()
  if (scenario == "older") {
    # Same as the gate: scroll the button into view, then a real mouse click.
    at <- value(paste0("(()=>{const b=document.querySelector('[data-slot=aui_load_older]');",
      "b.scrollIntoView({block:'nearest'});const r=b.getBoundingClientRect();",
      "return {x:r.left+Math.min(30,r.width/2),y:r.top+r.height/2};})()"))
    for (type in c("mousePressed", "mouseReleased")) browser$Input$dispatchMouseEvent(
      type = type, x = at$x, y = at$y, button = "left", clickCount = 1L)
    stopifnot(wait_for("document.querySelector('[data-slot=aui_virtualized-messages]')?.dataset.messageCount==='100'", 30))
    wait_for(fill_js, 30)
  }
  if (scenario == "reload") {
    browser$Page$reload()
    Sys.sleep(2)
    stopifnot(wait_for("(document.querySelector('.aui-root')?.innerText||'').includes('WHITE_ANSWER_150')", 60))
    wait_for(fill_js, 30)
  }
  Sys.sleep(4)
  profile <- browser$Profiler$stop()$profile
  done <- FALSE
  browser$Tracing$tracingComplete(callback_ = function(event) done <<- TRUE)
  browser$Tracing$end()
  for (i in seq_len(4000L)) { if (done) break; Sys.sleep(0.1); later::run_now(0.05) }
  summary <- value("JSON.stringify(window.__auiTrace||null)") %||% "null"
  writeLines(toJSON(profile, auto_unbox = TRUE, digits = NA, null = "null"), file.path(out_dir, "profile.json"))
  trace_events <- unlist(mget(sort(ls(trace_chunks)), envir = trace_chunks), recursive = FALSE, use.names = FALSE)
  writeLines(toJSON(trace_events, auto_unbox = TRUE, digits = NA, null = "null"), file.path(out_dir, "trace.json"))
  writeLines(summary, file.path(out_dir, "summary.json"))
  cat("HEAVY_TRACE_OUT ", out_dir, "\n", sep = "")
  cat("HEAVY_TRACE_SUMMARY ", summary, "\n", sep = "")
  cleanup()
}
main()

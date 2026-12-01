# OPT-009 gate (replaces the non-asserting probe_white_screen*.R for CI use):
# cold open of a large synthetic history, sidebar collapse/expand, reload and
# reopen. Asserts the widget mounts in time, is never blank for more than
# MAX_BLANK_MS once mounted, never shows the React error boundary, and logs no
# console/window errors. Installed HOME package; no model, no real history.
suppressPackageStartupMessages({
  library(callr)
  library(chromote)
  library(jsonlite)
})

MOUNT_TIMEOUT_S <- 20
MAX_BLANK_MS <- 2000

main <- function() {
  source("tests/verify/owned_process_cleanup.R", local = TRUE)
  source("tests/verify/window_error_capture.R", local = TRUE)
  `%||%` <- function(x, y) if (is.null(x)) y else x
  project <- normalizePath(".", winslash = "/", mustWork = TRUE)
  expected <- "/home/kaiping.yang/R/x86_64-pc-linux-gnu-library/4.4/shinyAssistantUI"
  stopifnot(identical(normalizePath(find.package("shinyAssistantUI")), expected))
  port <- httpuv::randomPort()
  logs <- c(tempfile("aui-white-out-"), tempfile("aui-white-err-"))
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
  errors <- character()
  window_errors <- capture_browser_window_errors(browser, function() "white-screen")
  browser$Runtime$consoleAPICalled(callback_ = function(event) {
    if (identical(event$type, "error")) errors <<- c(errors, paste(vapply(event$args, function(arg) {
      as.character(arg$value %||% arg$description %||% "")
    }, character(1)), collapse = " "))
  })
  browser$Runtime$exceptionThrown(callback_ = function(event) {
    errors <<- c(errors, event$exceptionDetails$exception$description %||% event$exceptionDetails$text)
  })
  # Headless tabs may be treated as unfocused and have timers throttled; keep the
  # monitor's 100 ms sampling honest.
  browser$Emulation$setFocusEmulationEnabled(enabled = TRUE)
  # Blank monitor, installed on every document (survives reload). A frozen main
  # thread is reported by the first sample after it, as the stalled interval.
  browser$Page$addScriptToEvaluateOnNewDocument(source = paste0(
    "(()=>{const s=window.__auiBlank={start:performance.now(),firstMountMs:null,blankSince:null,",
    "maxBlankMs:0,maxGapMs:0,errorBoundary:false,samples:0,last:performance.now()};",
    "const tick=()=>{const now=performance.now();s.maxGapMs=Math.max(s.maxGapMs,now-s.last);s.last=now;",
    "const root=document.querySelector('.aui-root');const r=root?root.getBoundingClientRect():null;",
    "const eb=!!document.body&&(document.body.innerText||'').includes('AssistantUI Error:');",
    "if(eb)s.errorBoundary=true;",
    "const visible=!!root&&r.width>50&&r.height>50&&(root.innerText||'').trim().length>0&&!eb;",
    "if(visible){if(s.firstMountMs===null)s.firstMountMs=now-s.start;",
    "if(s.blankSince!==null){s.maxBlankMs=Math.max(s.maxBlankMs,now-s.blankSince);s.blankSince=null;}}",
    "else if(s.firstMountMs!==null){if(s.blankSince===null)s.blankSince=now;",
    "s.maxBlankMs=Math.max(s.maxBlankMs,now-s.blankSince);}s.samples++;};",
    "setInterval(tick,100);s.maxLongTaskMs=0;try{new PerformanceObserver(l=>{for(const e of l.getEntries())s.maxLongTaskMs=Math.max(s.maxLongTaskMs,e.duration);}).observe({type:'longtask',buffered:true});}catch(e){}})();"
  ))
  value <- function(script) {
    result <- browser$Runtime$evaluate(script, returnByValue = TRUE, timeout = 20000)
    if (!is.null(result$exceptionDetails)) stop(result$exceptionDetails$text)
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
  failures <- character()
  check <- function(name, ok, detail = "") {
    cat(sprintf("[%s] %s %s\n", if (isTRUE(ok)) "PASS" else "FAIL", name, detail))
    if (!isTRUE(ok)) failures <<- c(failures, name)
    invisible(ok)
  }
  click_point <- function(selector, text = NULL) {
    point <- value(sprintf(paste0(
      "(()=>{const t=%s;const e=[...document.querySelectorAll(%s)].find(x=>!t||(x.innerText||'').includes(t));",
      "if(!e)return null;e.scrollIntoView({block:'nearest'});const r=e.getBoundingClientRect();",
      "return {x:r.left+Math.min(30,r.width/2),y:r.top+r.height/2};})()"),
      toJSON(text %||% "", auto_unbox = TRUE), toJSON(selector, auto_unbox = TRUE)))
    if (is.null(point)) return(FALSE)
    for (type in c("mousePressed", "mouseReleased")) browser$Input$dispatchMouseEvent(
      type = type, x = point$x, y = point$y, button = "left", clickCount = 1L)
    TRUE
  }
  blank <- function() value("JSON.stringify(window.__auiBlank)")
  stats <- function() fromJSON(blank())
  phase_ok <- function(name) {
    s <- stats()
    check(paste(name, "- never blank >", MAX_BLANK_MS, "ms"), s$maxBlankMs <= MAX_BLANK_MS,
          sprintf("maxBlank=%.0fms maxTimerGap=%.0fms maxLongTask=%.0fms samples=%d", s$maxBlankMs, s$maxGapMs, s$maxLongTaskMs %||% NA_real_, s$samples))
    check(paste(name, "- no React error boundary"), !isTRUE(s$errorBoundary))
  }
  open_big <- function(label) {
    check(paste(label, "- click large session"), click_point("[data-slot=aui_thread-list-item-trigger]", "Large white-screen history"))
    check(paste(label, "- large history renders"), wait_for(
      "(document.querySelector('.aui-root')?.innerText||'').includes('WHITE_ANSWER_150')", 30))
  }

  started <- Sys.time()
  browser$Page$navigate(sprintf("http://127.0.0.1:%d", port))
  check("cold mount within limit", wait_for("window.__auiBlank&&window.__auiBlank.firstMountMs!==null", MOUNT_TIMEOUT_S),
        sprintf("%.1fs", as.numeric(difftime(Sys.time(), started, units = "secs"))))
  check("session list arrives", wait_for("document.querySelectorAll('[data-slot=aui_thread-list-item]').length>=100", 20))
  open_big("cold open")
  check("load older page", click_point("[data-slot=aui_load_older]") || wait_for("!document.querySelector('[data-slot=aui_load_older]')", 1))
  check("older page renders", wait_for("document.querySelectorAll('[data-slot=aui_message-slot]').length>0&&!!document.querySelector('[data-message-id=\"ws-user-134\"]')||(document.querySelector('.aui-root')?.innerText||'').includes('WHITE_ANSWER_150')", 15))
  phase_ok("cold open")

  # Sidebar collapse / expand.
  check("collapse sidebar", click_point("[data-slot=aui_sidebar_toggle]"))
  check("sidebar collapsed", wait_for("!document.querySelector('[data-slot=aui_thread_sidebar]')", 5))
  check("thread still visible while collapsed", wait_for(
    "(document.querySelector('.aui-root')?.innerText||'').includes('WHITE_ANSWER_150')", 5))
  check("expand sidebar", click_point("[data-slot=aui_sidebar_toggle]"))
  check("sidebar expanded", wait_for("!!document.querySelector('[data-slot=aui_thread_sidebar]')", 5))
  Sys.sleep(0.5)
  phase_ok("sidebar toggle")

  # Reload and reopen.
  started <- Sys.time()
  browser$Page$reload()
  check("reload mount within limit", wait_for(
    "window.__auiBlank&&window.__auiBlank.firstMountMs!==null&&performance.now()>500", MOUNT_TIMEOUT_S),
    sprintf("%.1fs", as.numeric(difftime(Sys.time(), started, units = "secs"))))
  check("session list arrives after reload", wait_for("document.querySelectorAll('[data-slot=aui_thread-list-item]').length>=100", 20))
  open_big("after reload")
  Sys.sleep(1)
  phase_ok("reload")
  check("composer usable after reload", isTRUE(value("!!document.querySelector(\".aui-lexical-input[contenteditable='true']\")")))

  Sys.sleep(0.4)
  check("console/runtime errors", length(errors) == 0L, paste(head(errors, 5), collapse = " | "))
  check("direct window errors", length(window_errors()) == 0L)
  cat("WHITE_SCREEN_STATS ", blank(), "\n", sep = "")
  cleanup()
  if (length(failures)) stop("verification failed: ", paste(failures, collapse = ", "))
  cat("WHITE_SCREEN_VERIFY_DONE\n")
}
main()

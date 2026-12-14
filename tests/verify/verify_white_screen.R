# OPT-009 gate (replaces the non-asserting probe_white_screen*.R for CI use):
# cold open of a large synthetic history, sidebar collapse/expand, reload and
# reopen. Asserts the widget mounts in time, is never blank for more than
# MAX_BLANK_MS once mounted, never shows the React error boundary, and logs no
# console/window errors. Installed HOME package; no model, no real history.
# OPT-021 (Plan 184): also FAILS when any single main-thread long task exceeds
# MAX_LONG_TASK_MS while the heavy page opens (cold, after reload) or an older heavy
# page loads, when the newest message is not visible within MAX_NEWEST_VISIBLE_MS of
# the history frame arriving, or when the idle fill does not finish in MAX_FILL_S.
# Times are measured in the browser from the history WebSocket frame's arrival
# (network/server time excluded). The measured values are printed on every run
# ("MEASURE ..."). The shared server is often loaded (load ~10), so a phase that
# misses a threshold is re-measured once and fails only if the retry also misses;
# both attempts are printed. The first message of a brand-new empty thread must also
# submit (coordinator regression report).
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({
  library(callr)
  library(chromote)
  library(jsonlite)
})

MOUNT_TIMEOUT_S <- 20
MAX_BLANK_MS <- 2000
# User rule: 500 ms, raised to 800 ms if this server regularly measures 400–500 ms.
# Plan 184 runs (load ~4–9): cold open 151–215 ms, reload 370–478 ms, Load older
# 440–560 ms (two full restyles of the ~11k elements still mounted: 8 tail rows + the
# reading rows; ~31 µs/element, mostly inline-styled Prism tokens). Hence 800 ms.
MAX_LONG_TASK_MS <- 800
MAX_NEWEST_VISIBLE_MS <- 1000
MAX_FILL_S <- 10

main <- function() {
  source("tests/verify/ide_isolation.R", local = TRUE)
  source("tests/verify/owned_process_cleanup.R", local = TRUE)
  source("tests/verify/window_error_capture.R", local = TRUE)
  `%||%` <- function(x, y) if (is.null(x)) y else x
  project <- normalizePath(".", winslash = "/", mustWork = TRUE)
  expected <- file.path(Sys.getenv("AUI_VERIFY_LIB", .libPaths()[1]), "shinyAssistantUI")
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
    "setInterval(tick,100);s.maxLongTaskMs=0;s.longTasks=[];try{new PerformanceObserver(l=>{for(const e of l.getEntries()){",
    "s.maxLongTaskMs=Math.max(s.maxLongTaskMs,e.duration);s.longTasks.push({start:e.startTime,duration:e.duration});}}).observe({type:'longtask',buffered:true});}catch(e){}",
    # History frames: stamp arrival before Shiny's own onmessage handler runs.
    "s.arrivals=[];const NativeWS=window.WebSocket;window.WebSocket=class extends NativeWS{constructor(...a){super(...a);",
    "this.addEventListener('message',ev=>{const d=typeof ev.data==='string'?ev.data:'';",
    "if(d.includes('WHITE_ANSWER_150')){s.arrivals.push({kind:'newest',at:performance.now()});s.newestVisibleAt=null;}",
    "else if(d.includes('WHITE_ANSWER_133'))s.arrivals.push({kind:'older',at:performance.now()});});}};",
    # First frame in which the newest answer row intersects the thread viewport.
    "s.newestVisibleAt=null;const vis=()=>{const row=document.querySelector('[data-slot=aui_message-slot][data-message-id=\"ws-assistant-150\"]');",
    "const vp=document.querySelector('[data-slot=aui_thread-viewport]');",
    "if(row&&vp&&s.newestVisibleAt===null){const a=row.getBoundingClientRect(),b=vp.getBoundingClientRect();",
    "if(a.height>0&&a.bottom>b.top&&a.top<b.bottom)s.newestVisibleAt=performance.now();}",
    "requestAnimationFrame(vis);};requestAnimationFrame(vis);})();"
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
  now_ms <- function() value("performance.now()")
  fill_done <- function(timeout = MAX_FILL_S) wait_for(paste0(
    "(()=>{const l=document.querySelector('[data-slot=aui_virtualized-messages]');",
    "return !!l&&l.dataset.progressivePending==='0';})()"), timeout)
  longest_since <- function(since) {
    tasks <- stats()$longTasks
    durations <- if (is.null(tasks) || !length(tasks)) numeric() else tasks$duration[tasks$start >= since - 1]
    list(longest = if (length(durations)) max(durations) else 0, count = length(durations),
         top = paste(round(utils::head(sort(durations, decreasing = TRUE), 5)), collapse = ","))
  }
  fill_seconds <- function() {
    started <- Sys.time()
    if (!fill_done()) return(NA_real_)
    as.numeric(difftime(Sys.time(), started, units = "secs"))
  }
  # Newest answer row in the viewport, measured from the newest history frame's arrival.
  # No frame after `since` (cached reopen): measured from `since` (conservative).
  newest_delay <- function(since = 0) {
    wait_for("(()=>{const s=window.__auiBlank;return (s.arrivals||[]).length>0&&s.newestVisibleAt!==null;})()",
             MAX_NEWEST_VISIBLE_MS / 1000 + 3)
    s <- stats()
    arrivals <- s$arrivals
    after <- if (is.null(arrivals) || !length(arrivals)) numeric() else
      arrivals$at[arrivals$kind == "newest" & arrivals$at >= since]
    arrived <- if (length(after)) utils::tail(after, 1L) else since
    (s$newestVisibleAt %||% NA_real_) - arrived
  }
  measured <- list()
  # Run a measured phase; on a threshold miss re-measure once (retry_setup restores the
  # starting state). Fails only when the retry also misses. Prints both attempts.
  run_phase <- function(name, measure, retry_setup = NULL, visible = FALSE) {
    attempt <- function(index) {
      m <- measure()
      lt <- longest_since(m$since)
      ok_long <- lt$longest <= MAX_LONG_TASK_MS
      ok_visible <- !visible || (is.finite(m$delay) && m$delay <= MAX_NEWEST_VISIBLE_MS)
      ok_fill <- is.finite(m$fill) && m$fill <= MAX_FILL_S
      cat(sprintf("MEASURE %s attempt=%d longest_task_ms=%.0f long_tasks=%d top=%s newest_visible_ms=%s fill_s=%s\n",
                  name, index, lt$longest, lt$count, lt$top,
                  if (visible) sprintf("%.0f", m$delay) else "n/a", sprintf("%.1f", m$fill)))
      list(ok = ok_long && ok_visible && ok_fill, ok_long = ok_long, ok_visible = ok_visible,
           ok_fill = ok_fill, longest = lt$longest, delay = m$delay, fill = m$fill)
    }
    result <- attempt(1L)
    if (!result$ok && !is.null(retry_setup)) {
      cat(sprintf("MEASURE %s missed a threshold; re-measuring once\n", name))
      retry_setup()
      result <- attempt(2L)
    }
    check(paste(name, "- no long task >", MAX_LONG_TASK_MS, "ms"), result$ok_long,
          sprintf("longest=%.0fms", result$longest))
    if (visible) check(paste(name, "- newest message visible within", MAX_NEWEST_VISIBLE_MS,
                             "ms of history arrival"), result$ok_visible, sprintf("delay=%.0fms", result$delay))
    check(paste(name, "- idle fill completes within", MAX_FILL_S, "s"), result$ok_fill, sprintf("%.1fs", result$fill))
    measured[[name]] <<- result
    invisible(result)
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
  # OPT-021 regression guard (coordinator report): the first message of a brand-new,
  # empty thread must submit right after mount, clicking the composer the way the
  # real addin gates do (coordinates, no programmatic focus).
  composer <- ".aui-lexical-input[contenteditable='true']"
  check("fresh thread - composer present", wait_for(sprintf("!!document.querySelector(%s)", toJSON(composer, auto_unbox = TRUE)), 20))
  check("fresh thread - click composer", click_point(composer))
  Sys.sleep(0.3)
  browser$Input$insertText(text = "FIRST_FRESH_MESSAGE")
  Sys.sleep(0.3)
  for (type in c("keyDown", "keyUp")) browser$Input$dispatchKeyEvent(
    type = type, key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  check("fresh thread - first message submits and is answered", wait_for(paste0(
    "(()=>{const t=document.querySelector('.aui-root')?.innerText||'';",
    "return !!document.querySelector('[data-slot=aui_message-slot]')&&t.includes('ECHO[FIRST_FRESH_MESSAGE]');})()"), 20))
  check("session list arrives", wait_for("document.querySelectorAll('[data-slot=aui_thread-list-item]').length>=100", 20))
  # Measured phases: each returns its numbers; a miss is re-measured once.
  measure_open <- function(label) {
    value("window.__auiBlank.newestVisibleAt=null")
    since <- now_ms()
    open_big(label)
    list(since = since, delay = newest_delay(since), fill = fill_seconds())
  }
  measure_older <- function(label) {
    since <- now_ms()
    older_before <- value("(window.__auiBlank.arrivals||[]).filter(a=>a.kind==='older').length")
    check(paste(label, "- load older page"), click_point("[data-slot=aui_load_older]"))
    check(paste(label, "- older page arrives"), wait_for(sprintf(
      "(window.__auiBlank.arrivals||[]).filter(a=>a.kind==='older').length>%d", older_before), 15))
    check(paste(label, "- older page in the thread"), wait_for(
      "document.querySelector('[data-slot=aui_virtualized-messages]')?.dataset.messageCount==='100'", 15))
    list(since = since, delay = NA_real_, fill = fill_seconds())
  }
  reopen_first_page <- function() {
    check("retry - switch away", click_point("[data-slot=aui_thread-list-item-trigger]", "Small session 001"))
    Sys.sleep(1)
    open_big("retry reopen")
    fill_seconds()
    Sys.sleep(0.5)
  }
  run_phase("cold open", function() measure_open("cold open"), retry_setup = function() {
    check("retry - switch away", click_point("[data-slot=aui_thread-list-item-trigger]", "Small session 001"))
    Sys.sleep(1)
  }, visible = TRUE)
  run_phase("load older", function() measure_older("load older"), retry_setup = reopen_first_page)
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

  # Reload and reopen. The active thread is restored by the reload itself (client
  # persistence), so the heavy page may open before the click: the whole reloaded
  # document is the phase (its own app mount included).
  measure_reload <- function() {
    started <- Sys.time()
    browser$Page$reload()
    check("reload mount within limit", wait_for(
      "window.__auiBlank&&window.__auiBlank.firstMountMs!==null&&performance.now()>500", MOUNT_TIMEOUT_S),
      sprintf("%.1fs", as.numeric(difftime(Sys.time(), started, units = "secs"))))
    check("session list arrives after reload", wait_for("document.querySelectorAll('[data-slot=aui_thread-list-item]').length>=100", 20))
    open_big("after reload")
    list(since = 0, delay = newest_delay(), fill = fill_seconds())
  }
  run_phase("after reload", measure_reload, retry_setup = function() NULL, visible = TRUE)
  Sys.sleep(1)
  phase_ok("reload")
  check("composer usable after reload", isTRUE(value("!!document.querySelector(\".aui-lexical-input[contenteditable='true']\")")))

  Sys.sleep(0.4)
  check("console/runtime errors", length(errors) == 0L, paste(head(errors, 5), collapse = " | "))
  check("direct window errors", length(window_errors()) == 0L)
  cat(sprintf("WHITE_SCREEN_LONGEST_TASK_MS open=%.0f older=%.0f reopen=%.0f\n",
              measured[["cold open"]]$longest, measured[["load older"]]$longest, measured[["after reload"]]$longest))
  cat("WHITE_SCREEN_STATS ", blank(), "\n", sep = "")
  cleanup()
  if (length(failures)) stop("verification failed: ", paste(failures, collapse = ", "))
  cat("WHITE_SCREEN_VERIFY_DONE\n")
}
main()

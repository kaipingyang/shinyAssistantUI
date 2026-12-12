#!/usr/bin/env Rscript
# exp/upstream-message-list: measure one message-list renderer on a long synthetic
# history in headless Chromium. Run on a Workbench pod, one variant per run.
#
# Environment:
#   MLS_MODE     window | upstream | window-nowrite (window, programmatic viewport
#                scroll writes blocked during the wheel phases: diagnostic ablation)
#   MLS_N        history length (default 200)
#   MLS_LIB      library holding the build under test (required; never the Home library)
#   MLS_OUT      JSON result path (default tempfile)
#   MLS_SMOOTH   1 (default) = Chromium smooth wheel scrolling on, as in desktop browsers
suppressMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x

main <- function() {
  source("tests/verify/owned_process_cleanup.R", local = TRUE)
  mode <- Sys.getenv("MLS_MODE", "window")
  stopifnot(mode %in% c("window", "upstream", "window-nowrite"))
  page_mode <- if (identical(mode, "upstream")) "upstream" else "window"
  n <- as.integer(Sys.getenv("MLS_N", "200"))
  lib <- normalizePath(Sys.getenv("MLS_LIB"), mustWork = TRUE)
  home_lib <- "~/R/x86_64-pc-linux-gnu-library/4.4"
  stopifnot(!identical(lib, normalizePath(home_lib, mustWork = FALSE)))
  out <- Sys.getenv("MLS_OUT", tempfile("mls-", fileext = ".json"))
  smooth <- !identical(Sys.getenv("MLS_SMOOTH", "1"), "0")
  wheel_steps <- max(1L, as.integer(Sys.getenv("MLS_WHEEL_STEPS", "1")))
  port <- httpuv::randomPort()
  app_home <- tempfile("mls-home-")
  dir.create(app_home)
  log_paths <- c(tempfile("mls-out-"), tempfile("mls-err-"))
  b <- NULL
  p <- callr::r_bg(function(port, n) {
    Sys.setenv(SYNTH_HISTORY_N = n)
    cat("PKG_PATH ", find.package("shinyAssistantUI"), "\n", sep = "")
    cat("PKG_VERSION ", as.character(utils::packageVersion("shinyAssistantUI")), "\n", sep = "")
    shiny::runApp("tests/verify/message_list_scroll_app.R", host = "127.0.0.1", port = port,
                  launch.browser = FALSE)
  }, args = list(port = port, n = n), stdout = log_paths[[1L]], stderr = log_paths[[2L]],
  libpath = c(lib, setdiff(.libPaths(), lib)),
  env = c(callr::rcmd_safe_env(), HOME = app_home, R_LIBS = lib, R_LIBS_USER = home_lib,
          SHINYASSISTANTUI_HOME = file.path(app_home, ".shinyassistantui")))
  cleanup <- make_verification_cleanup(
    browser_session = function() b, app_process = function() p, paths = log_paths
  )
  on.exit(cleanup(), add = TRUE)
  booted <- FALSE
  for (i in 1:60) {
    Sys.sleep(0.5)
    if (!p$is_alive()) break
    up <- tryCatch({ suppressWarnings(readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE)); TRUE },
                   error = function(e) FALSE)
    if (up) { booted <- TRUE; break }
  }
  app_log <- readLines(log_paths[[1L]], warn = FALSE)
  if (!booted) {
    cat(tail(readLines(log_paths[[2L]], warn = FALSE), 20), sep = "\n")
    stop("fixture app failed to boot")
  }
  pkg_path <- sub("^PKG_PATH ", "", grep("^PKG_PATH ", app_log, value = TRUE))
  cat("package under test:", pkg_path, "\n")
  stopifnot(startsWith(normalizePath(pkg_path), lib))

  args <- c(chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox",
            "--disable-gpu", "--disable-breakpad", "--disable-crash-reporter", "--no-crash-upload")
  args <- if (smooth) c(args, "--enable-smooth-scrolling") else c(args, "--disable-smooth-scrolling")
  chromote::set_chrome_args(unique(args))
  b <- chromote::ChromoteSession$new(width = 1200, height = 900)
  b$Runtime$enable()
  b$Performance$enable()
  errs <- character()
  b$Runtime$exceptionThrown(callback_ = function(m) {
    errs <<- c(errs, m$exceptionDetails$exception$description %||% m$exceptionDetails$text %||% "")
  })
  probe <- paste(readLines("tests/verify/message_list_scroll_probe.js", warn = FALSE), collapse = "\n")
  b$Page$enable()
  b$Page$addScriptToEvaluateOnNewDocument(source = probe)
  ev <- function(js) {
    r <- b$Runtime$evaluate(js, returnByValue = TRUE, awaitPromise = TRUE)
    if (!is.null(r$exceptionDetails)) stop(r$exceptionDetails$exception$description %||% r$exceptionDetails$text)
    r$result$value
  }
  evj <- function(js) jsonlite::fromJSON(ev(sprintf("JSON.stringify(%s)", js)), simplifyVector = TRUE)
  metrics <- function() {
    v <- b$Performance$getMetrics()$metrics
    stats::setNames(vapply(v, function(x) x$value, numeric(1)), vapply(v, function(x) x$name, character(1)))
  }

  opt <- Sys.getenv("MLS_OPT", "")
  b$Page$navigate(sprintf("http://127.0.0.1:%d/?aui_message_list=%s&aui_message_cap=%d&aui_upstream_opt=%s",
                          port, page_mode, max(240L, n), utils::URLencode(opt, reserved = TRUE)))
  b$Page$loadEventFired()
  for (i in 1:60) {
    if (isTRUE(ev("!!document.querySelector('[data-slot=aui_thread-list-item]') && /Long History/.test(document.body.innerText)"))) break
    Sys.sleep(0.25)
  }
  stopifnot(identical(ev("document.querySelector('[data-slot=aui_thread-viewport]').dataset.messageList"), page_mode))
  probe_early <- isTRUE(ev("!!window.__mlp"))
  if (!probe_early) {
    r <- b$Runtime$evaluate(probe)
    if (!is.null(r$exceptionDetails)) stop("probe failed: ", r$exceptionDetails$exception$description %||% r$exceptionDetails$text)
  }
  cat("probe installed before page scripts:", probe_early, "\n")
  dom_empty <- as.integer(ev("document.querySelectorAll('*').length"))

  # ---- (b) open the long history ----
  last_id <- sprintf("msg-%04d", n)
  ev(sprintf("window.__mlp.watchOpen(%s)", jsonlite::toJSON(last_id, auto_unbox = TRUE)))
  xy <- evj("(()=>{const it=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].find(e=>/Long History/.test(e.innerText));const r=it.getBoundingClientRect();return {x:r.x+30,y:r.y+r.height/2}})()")
  b$Input$dispatchMouseEvent(type = "mouseMoved", x = xy$x, y = xy$y)
  b$Input$dispatchMouseEvent(type = "mousePressed", x = xy$x, y = xy$y, button = "left", clickCount = 1)
  b$Input$dispatchMouseEvent(type = "mouseReleased", x = xy$x, y = xy$y, button = "left", clickCount = 1)
  for (i in 1:240) {
    Sys.sleep(0.25)
    if (isTRUE(ev("window.__mlp.open.full !== null"))) break
  }
  # interactive: no long task for 1 s after the history is fully mounted
  quiet_deadline <- Sys.time() + 30
  repeat {
    Sys.sleep(0.25)
    last_end <- ev("Math.max(0,...window.__mlp.longtasks.map(t=>t.start+t.duration))")
    if (ev("performance.now()") - max(last_end, ev("window.__mlp.open.full || 0")) >= 1000) break
    if (Sys.time() > quiet_deadline) break
  }
  open <- evj("(()=>{const o=window.__mlp.open,lt=window.__mlp.longtasks.filter(t=>t.start>=o.t0);const end=Math.max(o.full||0,...lt.map(t=>t.start+t.duration));return {visible:o.visible-o.t0,full:o.full-o.t0,interactive:end-o.t0,longtaskCount:lt.length,longtaskTotal:lt.reduce((a,t)=>a+t.duration,0),longtaskMax:Math.max(0,...lt.map(t=>t.duration))}})()")
  cat(sprintf("[open] visible=%.0fms full=%.0fms interactive=%.0fms longtasks=%d total=%.0fms max=%.0fms\n",
              open$visible, open$full, open$interactive, open$longtaskCount, open$longtaskTotal, open$longtaskMax))
  geometry <- evj("(()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');return {scrollTop:v.scrollTop,scrollHeight:v.scrollHeight,clientHeight:v.clientHeight,rows:v.querySelectorAll('[data-slot=aui_message-slot]').length,placeholders:v.querySelectorAll('[data-slot=aui_message-placeholder]').length,messages:document.querySelectorAll('[data-message-id]').length}})()")
  cat("[geometry]", jsonlite::toJSON(geometry, auto_unbox = TRUE), "\n")

  # ---- (d) heap / DOM ----
  b$HeapProfiler$enable()
  b$HeapProfiler$collectGarbage()
  Sys.sleep(0.5)
  m <- metrics()
  memory <- list(jsHeapUsedMB = m[["JSHeapUsedSize"]] / 2^20, nodes = m[["Nodes"]],
                 domElements = as.integer(ev("document.querySelectorAll('*').length")),
                 domElementsEmpty = dom_empty)
  cat(sprintf("[memory] heap=%.1fMB nodes=%d elements=%d (empty %d)\n",
              memory$jsHeapUsedMB, as.integer(memory$nodes), memory$domElements, dom_empty))

  # ---- (c) typing latency ----
  for (i in 1:20) {
    if (isTRUE(ev("(()=>{const el=document.querySelector('.aui-lexical-input[contenteditable=\"true\"]');if(el)el.focus();return !!el})()"))) break
    Sys.sleep(0.25)
  }
  ev("window.__mlp.keyTimes=[]")
  lt_before <- ev("window.__mlp.longtasks.length")
  m0 <- metrics()
  text <- "typing latency probe with a long history 0123456789"
  profile_on <- identical(Sys.getenv("MLS_PROFILE", ""), "1")
  if (profile_on) {
    b$Profiler$enable()
    b$Profiler$setSamplingInterval(interval = 200L)
    b$Profiler$start()
  }
  for (ch in strsplit(text, "")[[1]]) {
    b$Input$insertText(text = ch)
    Sys.sleep(0.03)
  }
  Sys.sleep(0.5)
  m1 <- metrics()
  profile_top <- NULL
  if (profile_on) {
    prof <- b$Profiler$stop()$profile
    b$Profiler$disable()
    dt <- unlist(prof$timeDeltas)
    hits <- table(unlist(prof$samples))
    rows <- do.call(rbind, lapply(prof$nodes, function(node) {
      f <- node$callFrame
      data.frame(id = node$id, fn = f$functionName %||% "", url = basename(f$url %||% ""),
                 line = f$lineNumber %||% 0, col = f$columnNumber %||% 0, stringsAsFactors = FALSE)
    }))
    rows$hits <- as.numeric(hits[as.character(rows$id)])
    rows$hits[is.na(rows$hits)] <- 0
    us <- mean(dt) / 1000
    agg <- aggregate(hits ~ fn + url + line + col, rows, sum)
    agg$selfMs <- agg$hits * us
    profile_top <- utils::head(agg[order(-agg$selfMs), c("fn", "url", "line", "col", "selfMs")], 40)
  }
  keys <- as.numeric(unlist(evj("window.__mlp.keyTimes")))
  typing_lt <- as.numeric(unlist(evj(sprintf("window.__mlp.longtasks.slice(%d).map(t=>t.duration)", lt_before))))
  typing <- list(n = length(keys), p50 = stats::median(keys), p95 = unname(stats::quantile(keys, 0.95)),
                 max = max(keys), longtasks = length(typing_lt),
                 scriptMs = (m1[["ScriptDuration"]] - m0[["ScriptDuration"]]) * 1000,
                 styleMs = (m1[["RecalcStyleDuration"]] - m0[["RecalcStyleDuration"]]) * 1000,
                 layoutMs = (m1[["LayoutDuration"]] - m0[["LayoutDuration"]]) * 1000)
  cat(sprintf("[typing] n=%d p50=%.1f p95=%.1f max=%.1f ms longtasks=%d script=%.0f style=%.0f layout=%.0f ms\n",
              typing$n, typing$p50, typing$p95, typing$max, typing$longtasks,
              typing$scriptMs, typing$styleMs, typing$layoutMs))
  # clear the composer, then move the pointer onto the messages
  b$Input$dispatchKeyEvent(type = "keyDown", key = "a", code = "KeyA", modifiers = 2L, windowsVirtualKeyCode = 65L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "a", code = "KeyA", modifiers = 2L, windowsVirtualKeyCode = 65L)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Backspace", code = "Backspace", windowsVirtualKeyCode = 8L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Backspace", code = "Backspace", windowsVirtualKeyCode = 8L)
  Sys.sleep(0.3)

  # ---- (a)+(e) wheel smoothness ----
  # MLS_POINTER=edge puts the pointer in the content column's left padding (still over
  # the scroll viewport, never over a message row): no hover footers open while scrolling.
  pointer <- Sys.getenv("MLS_POINTER", "center")
  vc <- evj(sprintf("(()=>{const r=document.querySelector('[data-slot=aui_thread-viewport]').getBoundingClientRect();return {x:%s,y:r.top+r.height*0.4}})()",
                    if (identical(pointer, "edge")) "r.left+6" else "r.left+r.width/2"))
  over_row <- ev(sprintf("!!document.elementFromPoint(%f,%f)?.closest('[data-message-id]')", vc$x, vc$y))
  cat("pointer:", pointer, "over a message row:", over_row, "\n")
  b$Input$dispatchMouseEvent(type = "mouseMoved", x = vc$x, y = vc$y)
  Sys.sleep(0.3)
  if (identical(mode, "window-nowrite")) ev("window.__mlp.blockWrites = true")
  run_phase <- function(label, delta, gap, notches = 30L) {
    t_start <- ev("performance.now()")
    w0 <- ev("window.__mlp.writes.length")
    l0 <- ev("window.__mlp.longtasks.length")
    ev("window.__mlp.startSampling()")
    per <- vector("list", notches)
    for (k in seq_len(notches)) {
      before <- ev("document.querySelector('[data-slot=aui_thread-viewport]').scrollTop")
      # MLS_WHEEL_STEPS > 1 splits a notch into frame-spaced steps, approximating the
      # animated wheel of desktop browsers (headless Chromium scrolls a notch at once).
      for (step in seq_len(wheel_steps)) {
        b$Input$dispatchMouseEvent(type = "mouseWheel", x = vc$x, y = vc$y, deltaX = 0,
                                   deltaY = delta / wheel_steps)
        if (step < wheel_steps) Sys.sleep(0.016)
      }
      after <- ev("document.querySelector('[data-slot=aui_thread-viewport]').scrollTop")
      Sys.sleep(gap)
      later <- ev("document.querySelector('[data-slot=aui_thread-viewport]').scrollTop")
      per[[k]] <- c(before = before, after = after, later = later)
    }
    Sys.sleep(0.8)
    ev("window.__mlp.stopSampling()")
    frames <- evj("window.__mlp.frames")
    writes <- evj(sprintf("window.__mlp.writes.slice(%d)", w0))
    lts <- as.numeric(unlist(evj(sprintf("window.__mlp.longtasks.slice(%d).map(t=>t.duration)", l0))))
    per <- do.call(rbind, per)
    dir <- sign(delta)          # +1: scrollTop should grow (wheel down)
    dst <- diff(frames$st)
    st_rev <- dst * dir < -1
    vis <- frames$visual
    vis[is.na(vis)] <- 0
    content <- -vis * dir       # content travel in the wheel direction (px)
    vis_rev <- content < -1
    expected <- notches * abs(delta)
    reached_edge <- any(frames$st <= 0.5) ||
      any(frames$sh - frames$st - geometry$clientHeight <= 0.5 & dir > 0)
    notch_move <- (per[, "later"] - per[, "before"]) * dir
    nw <- if (is.data.frame(writes)) nrow(writes) else 0L
    moved_writes <- if (nw) writes[abs(writes$to - writes$from) > 0.5, , drop = FALSE] else NULL
    res <- list(
      label = label, delta = delta, gapMs = gap * 1000, notches = notches,
      expectedPx = expected, contentTravelPx = sum(content), lostPx = expected - sum(content),
      visualReversalFrames = sum(vis_rev), visualReversalPx = sum(-content[vis_rev]),
      scrollTopReversalFrames = sum(st_rev), scrollTopReversalPx = sum(-(dst * dir)[st_rev]),
      notchesAgainst = sum(notch_move < -1), notchesUnderHalf = sum(notch_move < abs(delta) / 2),
      programmaticWrites = nw, programmaticMovingWrites = NROW(moved_writes %||% data.frame()),
      writesAgainstWheel = if (!is.null(moved_writes)) sum((moved_writes$to - moved_writes$from) * dir < -0.5) else 0L,
      longtasks = length(lts), longtaskTotalMs = sum(lts), longtaskMaxMs = max(c(0, lts)),
      frames = NROW(frames), reachedEdge = reached_edge,
      startScrollTop = per[1, "before"], endScrollTop = per[notches, "later"]
    )
    cat(sprintf("[wheel %s] content %.0f/%.0f px (lost %.0f) visualRev=%d (%.0f px) scrollTopRev=%d (%.0f px) notchesAgainst=%d underHalf=%d writes=%d moving=%d against=%d longtasks=%d (%.0f ms, max %.0f)%s\n",
                label, res$contentTravelPx, expected, res$lostPx, res$visualReversalFrames, res$visualReversalPx,
                res$scrollTopReversalFrames, res$scrollTopReversalPx, res$notchesAgainst, res$notchesUnderHalf,
                res$programmaticWrites, res$programmaticMovingWrites, res$writesAgainstWheel,
                res$longtasks, res$longtaskTotalMs, res$longtaskMaxMs, if (reached_edge) " EDGE" else ""))
    stacks <- character()
    if (!is.null(moved_writes) && NROW(moved_writes)) {
      tab <- sort(table(moved_writes$stack), decreasing = TRUE)
      stacks <- utils::head(names(tab), 6)
      res$stackCounts <- as.integer(utils::head(tab, 6))
    }
    res$stacks <- stacks
    res$sampleWrites <- if (!is.null(moved_writes) && NROW(moved_writes)) utils::head(moved_writes[, c("t", "from", "to")], 12) else NULL
    res$perNotch <- per
    res$phaseStart <- t_start
    res$frameTrace <- frames
    res$writeTrace <- if (nw) writes[, c("t", "from", "to")] else NULL
    res
  }
  wheel <- list(
    # each upward phase enters rows not measured yet; downward phases return over them
    run_phase("up-300ms", -100, 0.3),
    run_phase("up-40ms", -100, 0.04),
    run_phase("down-40ms", 100, 0.04),
    run_phase("down-300ms", 100, 0.3)
  )

  # MLS_SCROLL_ALL=1: read through the whole history (top, then back to the bottom in
  # viewport-sized steps), then measure heap/DOM and typing again. Rows rendered by a
  # lazy renderer stay rendered, so this is its steady state after a long read.
  after_all <- NULL
  if (identical(Sys.getenv("MLS_SCROLL_ALL", ""), "1")) {
    ev("window.__mlp.blockWrites = false")
    total <- ev("document.querySelector('[data-slot=aui_thread-viewport]').scrollHeight")
    for (step in seq(total, 0, by = -800)) {
      ev(sprintf("document.querySelector('[data-slot=aui_thread-viewport]').scrollTop = %f", step))
      Sys.sleep(0.05)
    }
    Sys.sleep(1)
    ev("(()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');v.scrollTop=v.scrollHeight})()")
    Sys.sleep(2)
    b$HeapProfiler$collectGarbage()
    Sys.sleep(0.5)
    ma <- metrics()
    for (i in 1:20) {
      if (isTRUE(ev("(()=>{const el=document.querySelector('.aui-lexical-input[contenteditable=\"true\"]');if(el)el.focus();return !!el})()"))) break
      Sys.sleep(0.25)
    }
    ev("window.__mlp.keyTimes=[]")
    s0 <- metrics()
    for (ch in strsplit(text, "")[[1]]) {
      b$Input$insertText(text = ch)
      Sys.sleep(0.03)
    }
    Sys.sleep(0.5)
    s1 <- metrics()
    keys2 <- as.numeric(unlist(evj("window.__mlp.keyTimes")))
    after_all <- list(jsHeapUsedMB = ma[["JSHeapUsedSize"]] / 2^20, nodes = ma[["Nodes"]],
                      p50 = stats::median(keys2), p95 = unname(stats::quantile(keys2, 0.95)),
                      max = max(keys2), scriptMs = (s1[["ScriptDuration"]] - s0[["ScriptDuration"]]) * 1000)
    cat(sprintf("[after full read] heap=%.1fMB nodes=%d typing p50=%.1f p95=%.1f max=%.1f ms script=%.0f ms\n",
                after_all$jsHeapUsedMB, as.integer(after_all$nodes), after_all$p50, after_all$p95,
                after_all$max, after_all$scriptMs))
  }

  result <- list(afterFullRead = after_all, mode = mode, opt = opt, profileTop = profile_top, n = n, pointer = pointer, smooth = smooth, wheelSteps = wheel_steps, probeEarly = probe_early, pkgPath = pkg_path, open = open,
                 geometry = geometry, memory = memory, typing = typing, wheel = wheel,
                 errors = unique(errs))
  writeLines(jsonlite::toJSON(result, auto_unbox = TRUE, pretty = TRUE, digits = 6, null = "null"), out)
  cat("result:", out, "\n")
  cat("page errors:", length(errs), "\n")
  if (length(errs)) cat(utils::head(unique(errs), 5), sep = "\n")
  cleanup()
  cat("MLS_DONE\n")
}
main()

#!/usr/bin/env Rscript
# Plan 212 (0.5.7.9054) — network evidence around a blank Viewer.
#
# The page sends a heartbeat the Job answers; offline/online, WebSocket close/open and
# page-left moments are kept in browser storage and reported as diagnostics once the
# page can, or by the next page when a cleared Viewer destroyed it. Here:
#   1. the page heartbeats; the Job answers (round trip measured);
#   2. the network goes offline (CDP emulation), the WebSocket is closed and the
#      Viewer frame is cleared while offline — the old page is gone (a close while
#      offline ends abnormally, 1006: no closing handshake gets through);
#   3. the network is back; the Job asks for its page after the default 6 s and a
#      1-second poller (the main session's watcher) puts it back into the Viewer;
#   4. the new page reports the old page's offline / ws_closed / page_left and its
#      heartbeat summary; the page_session end row carries the last heartbeat report;
#      the internal report lists them around the departure;
#   5. a live offline/online on the new page is reported with its down time; a close
#      with code 4001 while online is reported (by the page connection recovery
#      reloads) with that code;
#   6. cost of the heartbeat: R time per ping in the Job's handler, and (for the
#      record) Job CPU while idle with a page, heartbeat 5 s vs off.
# Also prints the measured time "page left -> new page connected" with the default wait.
# The app runs the way the Background Job runs it with a temporary HOME and storage.
#   R_LIBS=<lib with this build> Rscript tests/verify/verify_network_watch.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x

real_home_dirs <- path.expand(c("~/.shinyassistantui/logs/jobs", "~/.shinyassistantui/diagnostics"))
real_before <- lapply(real_home_dirs, function(d) if (dir.exists(d)) sort(list.files(d, all.files = TRUE, no.. = TRUE)) else character())

work <- tempfile("network-watch-")
dir.create(file.path(work, "home"), recursive = TRUE)
dir.create(file.path(work, "gate"))
writeLines(c(
  "<!DOCTYPE html><html><head><title>IDE</title></head><body style='margin:0'>",
  "<iframe id='viewer' title='Viewer Pane' style='width:900px;height:640px;border:0' src='/'></iframe>",
  "</body></html>"
), file.path(work, "gate", "ide.html"))
project <- file.path(work, "project"); dir.create(project)

start_app <- function(tag, heartbeat) {
  spec <- file.path(work, paste0("spec-", tag, ".rds"))
  saveRDS(list(project = normalizePath(project), prewarm = FALSE, permission_mode = "default",
               .claude_bg_nonce = paste0("nonce-", tag), .claude_bg_mode = "chat"), spec)
  port <- httpuv::randomPort()
  reopen_log <- file.path(work, paste0("reopen-", tag, ".log"))
  proc <- callr::r_bg(function(spec, port, work, tag, heartbeat, reopen_log) {
    Sys.setenv(SHINYASSISTANTUI_HOME = file.path(work, paste0("storage-", tag)), HOME = file.path(work, "home"),
               SHINYASSISTANTUI_DIAGNOSTICS = "1")
    options(shinyAssistantUI.network_heartbeat_secs = heartbeat,
            shinyAssistantUI.diagnostics_ready_timeout = 30)
    cat("LIB", find.package("shinyAssistantUI"), as.character(packageVersion("shinyAssistantUI")), "\n")
    assignInNamespace(".viewer_restore_request", function(path, ...) {
      cat(format(as.numeric(Sys.time()), nsmall = 3), "\n", file = reopen_log, append = TRUE)
      invisible(TRUE)
    }, "shinyAssistantUI")
    shiny::addResourcePath("gate", file.path(work, "gate"))
    run <- getFromNamespace(".claude_run_in_job", "shinyAssistantUI")
    run(spec, port, log_path = file.path(work, paste0("job-", tag, ".log")), nonce = paste0("nonce-", tag), mode = "chat")
  }, args = list(spec = spec, port = port, work = work, tag = tag, heartbeat = heartbeat, reopen_log = reopen_log),
  supervise = TRUE, stdout = file.path(work, paste0("app-", tag, ".out")), stderr = file.path(work, paste0("app-", tag, ".err")))
  for (i in 1:300) {
    if (!proc$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE },
                                     error = function(e) FALSE)) break
    Sys.sleep(0.1)
  }
  list(proc = proc, port = port, reopen_log = reopen_log, tag = tag,
       out = function() paste(c(readLines(file.path(work, paste0("app-", tag, ".out")), warn = FALSE),
                                readLines(file.path(work, paste0("app-", tag, ".err")), warn = FALSE)), collapse = "\n"))
}

app <- start_app("main", 5)
b <- NULL
apps <- list(app)
cleanup <- make_verification_cleanup(function() b, function() NULL)
on.exit({ cleanup(); for (a in apps) try(a$proc$kill(), silent = TRUE) }, add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-70s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
lib_line <- grep("^LIB ", strsplit(app$out(), "\n")[[1]], value = TRUE)
cat(lib_line, "\n")
want_lib <- Sys.getenv("AUI_VERIFY_LIB", strsplit(Sys.getenv("R_LIBS"), ":")[[1]][1] %||% "")
chk("the app loads the build under test", nzchar(want_lib) && grepl(normalizePath(want_lib), lib_line, fixed = TRUE), lib_line)

b <- ChromoteSession$new(width = 1000, height = 720)
errors <- character()
b$Runtime$enable()
b$Network$enable()
b$Runtime$exceptionThrown(callback_ = function(e) errors <<- c(errors, e$exceptionDetails$text %||% "exception"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 15) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
in_frame <- function(js) ev(paste0("(()=>{try{const d=document.getElementById('viewer').contentDocument;const w=document.getElementById('viewer').contentWindow;", js, "}catch(e){return null}})()"))
frame_mounted <- "(()=>{try{return !!document.getElementById('viewer').contentDocument.querySelector('.aui-lexical-input[contenteditable=true]')}catch(e){return false}})()"
# The IDE page and the Viewer frame share an origin, so the parent reads the same
# localStorage (and still can after the frame is cleared).
store <- function() {
  raw <- ev("(()=>{const k=Object.keys(localStorage).find(k=>k.startsWith('aui-net:v1:'));return k?localStorage.getItem(k):null})()")
  if (is.null(raw)) NULL else fromJSON(raw, simplifyVector = FALSE)
}
page_hb <- function() { st <- store(); if (length(st$pages)) st$pages[[1]]$hb$pings else 0 }
offline <- function(on) invisible(b$Network$emulateNetworkConditions(offline = on, latency = 0,
                                                                   downloadThroughput = -1, uploadThroughput = -1))
diag_rows <- function(storage_tag) {
  files <- list.files(file.path(work, paste0("storage-", storage_tag)), pattern = "^diag-.*\\.jsonl$",
                      recursive = TRUE, full.names = TRUE, all.files = TRUE)
  rows <- unlist(lapply(files, readLines, warn = FALSE))
  lapply(rows, fromJSON, simplifyVector = FALSE)
}
diag_dir <- function(storage_tag) {
  files <- list.files(file.path(work, paste0("storage-", storage_tag)), pattern = "^diag-.*\\.jsonl$",
                      recursive = TRUE, full.names = TRUE, all.files = TRUE)
  if (length(files)) dirname(files[[1]]) else NA_character_
}

# 1. Heartbeat.
invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d/gate/ide.html", app$port))); Sys.sleep(1)
chk("addin page mounts inside the IDE's Viewer frame", waitf(frame_mounted, 40))
t <- Sys.time() + 25
while (Sys.time() < t && page_hb() < 2) Sys.sleep(0.5)
st <- store()
pings <- if (length(st$pages)) st$pages[[1]]$hb$pings else 0
rtts <- if (length(st$pages)) vapply(st$pages[[1]]$hb$rtts, function(x) as.numeric(x[[2]]), numeric(1)) else numeric()
chk("the page heartbeats and the Job answers (round trips measured)", pings >= 2 && length(rtts) >= 2,
    sprintf("pings=%d rtt=%s ms", pings, paste(round(rtts), collapse = ",")))

# 2. Offline, WebSocket closed, Viewer cleared while offline.
offline(TRUE)
chk("the page sees the network go offline", waitf("(()=>{try{return document.getElementById('viewer').contentWindow.navigator.onLine===false}catch(e){return false}})()", 5))
Sys.sleep(1)
invisible(in_frame("w.Shiny.shinyapp.$socket.close(4001, 'gate'); return true"))
Sys.sleep(1.5)
st <- store()
kinds <- unlist(lapply(st$pages[[1]]$events %||% list(), `[[`, "k"))
codes <- unlist(lapply(st$pages[[1]]$events %||% list(), function(e) e$code %||% NA))
chk("offline and the WebSocket close (with its code) are kept in browser storage",
    all(c("offline", "ws_closed") %in% kinds) && any(codes > 0, na.rm = TRUE),
    paste(kinds, "codes", paste(codes, collapse = ","), collapse = ","))
cleared_at <- as.numeric(Sys.time())
invisible(ev("document.getElementById('viewer').src='about:blank'; true"))
Sys.sleep(0.5)
kinds <- unlist(lapply(store()$pages[[1]]$events %||% list(), `[[`, "k"))
chk("the departure is written while the frame goes away (page_left)", "page_left" %in% kinds, paste(kinds, collapse = ","))

# 3. Network back; the Job asks after the default wait; a 1-second poller shows the page again.
offline(FALSE)
reopened <- FALSE
t <- Sys.time() + 30
while (Sys.time() < t) {
  if (file.exists(app$reopen_log) && length(readLines(app$reopen_log, warn = FALSE))) { reopened <- TRUE; break }
  Sys.sleep(1)
}
asked_at <- if (reopened) as.numeric(readLines(app$reopen_log, warn = FALSE)[[1]]) else NA
chk("the Job asks for its page again", reopened, sprintf("after %.1f s", asked_at - cleared_at))
invisible(ev("document.getElementById('viewer').src='/'; true"))
mounted <- waitf(frame_mounted, 40)
back_at <- as.numeric(Sys.time())
chk("the new page mounts", mounted)
cat(sprintf("MEASURE page left -> Job asks: %.1f s; page left -> new page mounted: %.1f s (default wait %s s, 1 s poller)\n",
            asked_at - cleared_at, back_at - cleared_at,
            callr::r(function() shinyAssistantUI:::.viewer_restore_grace_secs())))
chk("page left -> new page mounted within 15 s with the default wait", back_at - cleared_at <= 15,
    sprintf("%.1f s", back_at - cleared_at))

# 4. The new page reports what the old page left.
find_rows <- function() {
  rows <- diag_rows("main")
  list(net = Filter(function(r) identical(r$event, "network_event"), rows),
       hb = Filter(function(r) identical(r$event, "heartbeat_summary"), rows),
       ends = Filter(function(r) identical(r$event, "page_session") && identical(r$metrics$phase, "end"), rows))
}
t <- Sys.time() + 40
repeat {
  r <- find_rows()
  prev <- Filter(function(x) identical(x$metrics$replay, "previous_page"), r$net)
  if ((length(prev) >= 3 && length(r$hb) >= 1) || Sys.time() > t) break
  Sys.sleep(1)
}
prev_kinds <- vapply(prev, function(x) x$metrics$kind, "")
chk("the old page's offline / ws_closed / page_left are reported by the new page",
    all(c("offline", "ws_closed", "page_left") %in% prev_kinds), paste(prev_kinds, collapse = ","))
ws <- Filter(function(x) identical(x$metrics$kind, "ws_closed"), prev)
chk("the close code is kept (1006: closed while offline)", length(ws) && ws[[1]]$metrics$closeCode == 1006,
    if (length(ws)) ws[[1]]$metrics$closeCode else "none")
left <- Filter(function(x) identical(x$metrics$kind, "page_left"), prev)
left_real <- if (length(left)) left[[1]]$ts - left[[1]]$metrics$delayMs / 1000 else NA
chk("a replayed row is placed at its real time (ts - delayMs)", length(left) && abs(left_real - cleared_at) <= 2,
    sprintf("%.1f s from the clear", left_real - cleared_at))
hb <- if (length(r$hb)) r$hb[[1]]$metrics else list()
chk("the old page's heartbeat summary is reported", length(hb) && hb$pings >= 2 && hb$rttMaxMs >= hb$rttP50Ms,
    paste(names(hb), unlist(hb), sep = "=", collapse = " "))
end <- if (length(r$ends)) r$ends[[length(r$ends)]]$metrics else list()
chk("page_session end carries the last heartbeat report", length(end) && end$pings >= 2 && end$pingAgoMs > 0,
    paste(c("pings", "pingAgoMs", "rttP50Ms", "rttMaxMs", "offlineCount", "offlineAgoMs"),
          unlist(end[c("pings", "pingAgoMs", "rttP50Ms", "rttMaxMs", "offlineCount", "offlineAgoMs")]), sep = "=", collapse = " "))
report <- callr::r(function(dir) shinyAssistantUI:::.addin_network_report(dir = dir, window = 60),
                   args = list(dir = diag_dir("main")))
print(report)
chk("the network report lists the old page's events around the departure",
    nrow(report) > 0 && all(c("offline", "ws_closed", "page_left") %in% report$kind))

# 5. A live offline/online on the new page.
offline(TRUE); Sys.sleep(2); offline(FALSE)
t <- Sys.time() + 40
repeat {
  live <- Filter(function(x) identical(x$metrics$replay, "live"), find_rows()$net)
  lk <- vapply(live, function(x) x$metrics$kind, "")
  if (all(c("offline", "online") %in% lk) || Sys.time() > t) break
  Sys.sleep(1)
}
on <- Filter(function(x) identical(x$metrics$kind, "online"), live)
chk("a live offline/online is reported with its down time", all(c("offline", "online") %in% lk) &&
      length(on) && on[[1]]$metrics$downMs >= 1500, paste(lk, collapse = ","))
if (nzchar(Sys.getenv("AUI_SHOTS"))) {
  dir.create(Sys.getenv("AUI_SHOTS"), recursive = TRUE, showWarnings = FALSE)
  b$screenshot(file.path(Sys.getenv("AUI_SHOTS"), "network-watch-restored.png"))
}
# A close while online: the page's connection recovery reloads it; the reloaded page
# reports the close the old page saw, with the code the browser gave (httpuv does
# not answer the closing handshake, so Chrome reports 1006 even for close(4001)).
# (The 2 s offline above already closed the WebSocket and the page reloaded: wait
# for a connected page first.)
connected <- "(()=>{try{const w=document.getElementById('viewer').contentWindow;return w.Shiny&&w.Shiny.shinyapp&&w.Shiny.shinyapp.isConnected()&&!!w.document.querySelector('.aui-lexical-input[contenteditable=true]')}catch(e){return false}})()"
chk("a connected page before the coded close", waitf(connected, 40))
Sys.sleep(2)
closed_at <- as.numeric(Sys.time())
invisible(in_frame("w.Shiny.shinyapp.$socket.close(4001,'gate'); return true"))
t <- Sys.time() + 60
repeat {
  coded <- Filter(function(x) identical(x$metrics$kind, "ws_closed") && x$metrics$closeCode > 0 &&
                    abs(x$ts - x$metrics$delayMs / 1000 - closed_at) <= 3, find_rows()$net)
  if (length(coded) || Sys.time() > t) break
  Sys.sleep(1)
}
chk("a close while online reaches diagnostics with the browser's close code (after the recovery reload)",
    length(coded) > 0, if (length(coded)) paste(coded[[1]]$metrics$replay, "code", coded[[1]]$metrics$closeCode) else "none")
chk("the page is back after the connection recovery reload", waitf(frame_mounted, 40))
# The plain case: the Viewer is cleared while the connection is fine (no earlier
# disconnect), as on Workbench 2026-12-06. Time from the clear to the new page.
Sys.sleep(3)
n_before <- if (file.exists(app$reopen_log)) length(readLines(app$reopen_log, warn = FALSE)) else 0L
cleared2 <- as.numeric(Sys.time())
invisible(ev("document.getElementById('viewer').src='about:blank'; true"))
t <- Sys.time() + 30
while (Sys.time() < t && (if (file.exists(app$reopen_log)) length(readLines(app$reopen_log, warn = FALSE)) else 0L) <= n_before) Sys.sleep(1)
asked2 <- as.numeric(tail(readLines(app$reopen_log, warn = FALSE), 1))
invisible(ev("document.getElementById('viewer').src='/'; true"))
ok2 <- waitf(frame_mounted, 40)
cat(sprintf("MEASURE plain clear: page left -> Job asks %.1f s; -> new page mounted %.1f s\n",
            asked2 - cleared2, as.numeric(Sys.time()) - cleared2))
chk("plain clear: the new page is back within 12 s", ok2 && as.numeric(Sys.time()) - cleared2 <= 12,
    sprintf("%.1f s", as.numeric(Sys.time()) - cleared2))
chk("no exceptions in the page", !length(errors), paste(head(errors, 3), collapse = " | "))

# 6. Job CPU while idle with a page connected: heartbeat 5 s vs off.
cpu_ms <- function(pid) {
  f <- sprintf("/proc/%d/stat", pid)
  if (!file.exists(f)) return(NA_real_)
  x <- strsplit(sub("^.*\\) ", "", readLines(f, warn = FALSE)), " ")[[1]]
  (as.numeric(x[[12]]) + as.numeric(x[[13]])) * 10  # utime + stime, 100 ticks/s
}
# The Job's work per ping, measured directly (the idle CPU of a whole Job is too
# noisy on a shared machine to show a few pings a minute).
# testServer's own input handling costs ms per setInputs, so the same number of
# inputs nobody observes is the baseline.
per_ping <- callr::r(function() {
  w <- shinyAssistantUI:::.new_network_watch(heartbeat_secs = 15)
  n <- 400
  out <- c(base = NA_real_, ping = NA_real_)
  shiny::testServer(function(input, output, session) {
    session$sendCustomMessage <- function(type, message) NULL
    shinyAssistantUI:::.bind_network_watch(w, session, "chat_input")
  }, {
    msg <- function(i) list(seq = i, rttP50Ms = 30, rttMaxMs = 90, offlineCount = 0)
    for (round in 1:2) {  # second round counts (warm)
      t0 <- proc.time()[["elapsed"]]
      for (i in seq_len(n)) session$setInputs(unobserved = msg(i))
      t1 <- proc.time()[["elapsed"]]
      for (i in seq_len(n)) session$setInputs(chat_input_page_ping = msg(i + round * n))
      t2 <- proc.time()[["elapsed"]]
      out[["base"]] <<- (t1 - t0) / n * 1000
      out[["ping"]] <<- (t2 - t1) / n * 1000
    }
  })
  out
})
handler_ms <- max(0, per_ping[["ping"]] - per_ping[["base"]])
cat(sprintf("MEASURE heartbeat cost in the Job: %.2f ms per ping above an unobserved input (%.2f vs %.2f ms) = %.1f ms/min at 15 s\n",
            handler_ms, per_ping[["ping"]], per_ping[["base"]], handler_ms * 4))
# (informational: testServer's flush dominates; the whole-Job comparison below is the check)
# Both Jobs measured over the same minute, each with its own page (a second tab), so
# machine load affects both alike.
if (!identical(Sys.getenv("AUI_NET_SKIP_CPU"), "1")) {
  off <- start_app("off", 0); apps[[length(apps) + 1L]] <- off
  b2 <- ChromoteSession$new(width = 1000, height = 720)
  on.exit(try(b2$close(), silent = TRUE), add = TRUE)
  invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d/gate/ide.html", app$port)))
  invisible(b2$Page$navigate(sprintf("http://127.0.0.1:%d/gate/ide.html", off$port)))
  Sys.sleep(1); waitf(frame_mounted, 40)
  t2 <- Sys.time() + 40
  while (Sys.time() < t2 && !isTRUE(tryCatch(b2$Runtime$evaluate(frame_mounted, returnByValue = TRUE)$result$value, error = function(e) FALSE))) Sys.sleep(0.5)
  Sys.sleep(10)
  pids <- c(on = app$proc$get_pid(), off = off$proc$get_pid())
  c0 <- vapply(pids, cpu_ms, 0); Sys.sleep(60); c1 <- vapply(pids, cpu_ms, 0)
  cpu <- (c1 - c0)
  cat(sprintf("MEASURE Job CPU over the same idle minute with a page: heartbeat 5 s = %.0f ms, heartbeat off = %.0f ms\n",
              cpu[["on"]], cpu[["off"]]))
  chk("a 5 s heartbeat adds under 1.5 s of Job CPU per minute (same-minute comparison)",
      all(is.finite(cpu)) && cpu[["on"]] - cpu[["off"]] < 1500, sprintf("%+.0f ms/min", cpu[["on"]] - cpu[["off"]]))
}

real_after <- lapply(real_home_dirs, function(d) if (dir.exists(d)) sort(list.files(d, all.files = TRUE, no.. = TRUE)) else character())
new_real <- unlist(Map(setdiff, real_after, real_before))
# The user's own Job may refresh its files; only new names count.
chk("nothing new in the user's real ~/.shinyassistantui logs/jobs and diagnostics", !length(new_real),
    paste(new_real, collapse = ","))
if (length(fail)) { cat(app$out(), "\n"); stop("FAILED: ", paste(fail, collapse = ", ")) }
cat("NETWORK_WATCH_DONE\n")

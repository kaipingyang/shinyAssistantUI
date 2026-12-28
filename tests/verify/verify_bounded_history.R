# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
main <- function() {
suppressPackageStartupMessages({
  library(callr)
  library(chromote)
  library(jsonlite)
})

`%||%` <- function(x, y) if (is.null(x)) y else x
project <- aui_source_root()
port <- httpuv::randomPort()
failures <- character()
source("tests/verify/ide_isolation.R", local = TRUE)
source("tests/verify/owned_process_cleanup.R", local = TRUE)
log_paths <- c("/tmp/aui-bounded-history.out", "/tmp/aui-bounded-history.err")
unlink(log_paths)

check <- function(name, condition, detail = "") {
  passed <- isTRUE(condition)
  cat(sprintf("[%s] %-46s %s\n", if (passed) "PASS" else "FAIL", name, detail))
  if (!passed) failures <<- c(failures, name)
  invisible(passed)
}

browser <- NULL
app <- callr::r_bg(
  function(project, port) {
    setwd(project)
    suppressPackageStartupMessages(library(shiny))
    shiny::runApp(
      "tests/verify/bounded_history_app.R",
      host = "127.0.0.1", port = port, launch.browser = FALSE
    )
  },
  args = list(project = project, port = port),
  stdout = log_paths[[1L]], stderr = log_paths[[2L]]
)
cleanup <- make_verification_cleanup(
  browser_session = function() browser,
  app_process = function() app,
  paths = log_paths
)
on.exit(cleanup(), add = TRUE)

for (i in seq_len(80L)) {
  if (!app$is_alive()) break
  if (file.exists(log_paths[[2L]]) &&
      any(grepl("Listening on", readLines(log_paths[[2L]], warn = FALSE)))) break
  Sys.sleep(0.25)
}
if (!app$is_alive()) {
  cat(tail(readLines(log_paths[[2L]], warn = FALSE), 30L), sep = "\n")
  stop("Bounded-history fixture failed to boot")
}

chromote::set_chrome_args(unique(c(
  chromote::default_chrome_args(),
  "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu",
  "--disable-breakpad", "--disable-crash-reporter", "--no-crash-upload"
)))
browser <- ChromoteSession$new()
console_errors <- character()
current_stage <- "boot"
browser$Runtime$enable()
browser$Runtime$consoleAPICalled(callback_ = function(message) {
  if (!identical(message$type, "error")) return()
  text <- paste(vapply(message$args, function(arg) {
    as.character(arg$value %||% arg$description %||% "")
  }, character(1)), collapse = " ")
  console_errors <<- c(console_errors, paste(current_stage, "console:", text))
})
browser$Runtime$exceptionThrown(callback_ = function(message) {
  detail <- message$exceptionDetails
  console_errors <<- c(console_errors, paste(
    current_stage, "exception:",
    detail$exception$description %||% detail$text %||% "unknown"
  ))
})

value <- function(script) {
  response <- browser$Runtime$evaluate(script, returnByValue = TRUE)
  if (!is.null(response$exceptionDetails)) stop(response$exceptionDetails$text)
  response$result$value
}
wait_for <- function(script, timeout = 10, interval = 0.05) {
  deadline <- Sys.time() + timeout
  repeat {
    answer <- tryCatch(value(script), error = function(error) FALSE)
    if (isTRUE(answer)) return(TRUE)
    if (Sys.time() >= deadline) return(FALSE)
    Sys.sleep(interval)
  }
}
request_count <- function() as.integer(value(
  "Number((document.getElementById('history-request-count')?.textContent||'0').trim())"
))

browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port))
browser$Page$loadEventFired()
check("installed widget mounts", wait_for("!!document.querySelector('.aui-root')", 15))
check("history thread appears", wait_for(
  "Array.from(document.querySelectorAll('[data-slot=aui_thread-list-item]')).some(e=>(e.innerText||'').includes('Bounded History Fixture'))",
  10
))

current_stage <- "open-history"
value("(()=>{const e=Array.from(document.querySelectorAll('[data-slot=aui_thread-list-item]')).find(e=>(e.innerText||'').includes('Bounded History Fixture'));const b=e?.querySelector('[data-slot=aui_thread-list-item-trigger]')||e;b?.click();return !!b})()")
check("newest page loads", wait_for(
  "document.body.innerText.includes('BOUNDED_ASSISTANT_160') && Number((document.getElementById('history-request-count')?.textContent||'0').trim())===1",
  12
))
check("initial page excludes oldest turn", !isTRUE(value(
  "document.body.innerText.includes('BOUNDED_USER_001')"
)))

current_stage <- "load-to-window-limit"
# 0.5.9.9001: the 240-message window slides. An older page that does not fit evicts
# whole pages from the newest end, so "Load older messages" stays until the first
# message; every click is exactly one history request.
window_count <- function() as.integer(value(
  "Number(document.querySelector('[data-slot=aui_virtualized-messages]')?.dataset.messageCount||0)"
))
has_text <- function(text) isTRUE(value(sprintf(
  "document.body.innerText.includes(%s)", as.character(toJSON(text, auto_unbox = TRUE))
)))
max_window <- window_count()
stored_max <- 0L
storage_summary <- "(()=>{let n=0,max=0;for(const k of Object.keys(localStorage)){if(!k.includes(':msgs:'))continue;let xs=[];try{xs=JSON.parse(localStorage.getItem(k)||'[]')}catch{};n++;max=Math.max(max,xs.length)}return JSON.stringify({n,max})})()"
clicks <- 0L
slid_at <- NA_integer_
for (attempt in seq_len(10L)) {
  if (!wait_for("!!document.querySelector('[data-slot=aui_load_older]')", 5)) break
  before <- request_count()
  before_window <- window_count()
  action <- value("(()=>{const b=document.querySelector('[data-slot=aui_load_older]');if(!b)return false;b.click();return true})()")
  # A slid window keeps its size, so wait for the request and then for the page to settle.
  ok <- isTRUE(action) && wait_for(sprintf(
    "Number((document.getElementById('history-request-count')?.textContent||'0').trim())>%d", before
  ), 12)
  if (ok) Sys.sleep(1.5)
  if (isTRUE(action)) clicks <- clicks + 1L
  wc <- window_count()
  st <- fromJSON(value(storage_summary))
  cat(sprintf("  page %d: requests=%d window=%d stored_entries=%d stored_max=%d\n",
              attempt, request_count(), wc, st$n, st$max))
  max_window <- max(max_window, wc)
  stored_max <- max(stored_max, as.integer(st$max))
  if (is.na(slid_at) && wc <= before_window) slid_at <- attempt
  check(sprintf("older page %d settles", attempt), ok)
  if (!ok) break
}

requests <- request_count()
dom_count <- as.integer(value(
  "document.querySelectorAll('[data-role=user],[data-role=assistant]').length"
))
check("one history request per Load older click", requests == clicks + 1L,
      sprintf("requests=%d clicks=%d", requests, clicks))
check("the window slid instead of dropping the older page", !is.na(slid_at),
      sprintf("slid_at=%s", slid_at))
check("Load older ends at the first message",
      !isTRUE(value("!!document.querySelector('[data-slot=aui_load_older]')")) && clicks == 6L,
      sprintf("clicks=%d", clicks))
check("retained window never exceeds 240 messages", max_window <= 240L,
      sprintf("max_window=%d", max_window))
check("browser DOM message window is bounded", dom_count < 240L,
      sprintf("dom_messages=%d", dom_count))
value("(()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');v.style.scrollBehavior='auto';v.scrollTop=0;return true})()")
check("oldest turn is reachable by scrolling", wait_for(
  "document.body.innerText.includes('BOUNDED_USER_001')"
))
check("newest page left the window", !has_text("BOUNDED_ASSISTANT_160"))
check("localStorage message graph is bounded", stored_max <= 240L,
      sprintf("stored_max=%d", stored_max))
check("no browser console errors or exceptions", length(console_errors) == 0L,
      if (length(console_errors)) paste(unique(console_errors), collapse = " | ") else "0 errors")
check("widget survives bounded paging", isTRUE(value("!!document.querySelector('.aui-root')")))

cleanup()
rm(browser)
invisible(gc())
Sys.sleep(0.3)
if (length(failures)) stop(
  "Bounded-history Chromium verification failed: ", paste(failures, collapse = ", ")
)
cat("BOUNDED_HISTORY_CHROMIUM_DONE\n")
}
main()

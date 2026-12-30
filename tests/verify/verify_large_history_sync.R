# Plan 173 / OPT-002 gate (real install + headless Chromium).
#
# Run AFTER `npm run build && R CMD INSTALL --no-multiarch --with-keep.source .`
# (Home library):
#   Rscript tests/verify/verify_large_history_sync.R   (from the package root)
# Optional: AUI_LARGE_HISTORY_MB (default 300), AUI_LARGE_HISTORY_BUILD_TIMEOUT
# (seconds, default 900), AUI_LARGE_HISTORY_WORKER_DELAY (seconds the index
# worker sleeps before building, default 15, so every first build outlives the
# loader's 12 s wait), AUI_LARGE_HISTORY_SWITCH_MB (second never-indexed
# transcript, default 24). Uses an isolated CLAUDE_CONFIG_DIR and index dir with
# synthetic transcripts; never reads the user's Claude config or calls a model.
#
# Checks: a cold open of a large transcript does not stall the Shiny event loop
# (background index worker); OPT-012: it shows the indexing placeholder (no
# error/reopen text) and the history appears without user action after the 12 s
# wait; the reopened thread shows the newest turn and older pages load; appending
# one turn makes the reconciler snapshot read < 5 s (incremental), an unchanged
# re-read < 0.5 s; OPT-012: after each end-of-turn authoritative refresh
# (bounded tail) "load older" is still offered and loads older turns; switching
# away while a second session indexes does not inject its history into the
# other thread, and switching back shows it; 0 console/window errors.
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
main <- function() {
suppressPackageStartupMessages({
  library(callr)
  library(chromote)
})

`%||%` <- function(x, y) if (is.null(x)) y else x
project <- normalizePath(getwd(), winslash = "/")
stopifnot(file.exists(file.path(project, "tests/verify/large_history_sync_app.R")))

port <- httpuv::randomPort()
failures <- character()
source("tests/verify/ide_isolation.R", local = TRUE)
source("tests/verify/owned_process_cleanup.R", local = TRUE)
work <- tempfile("aui-large-history-")
config_dir <- file.path(work, "claude-config")
index_dir <- file.path(work, "history-index")
project_dir <- file.path(config_dir, "projects", "-synthetic-large-history")
dir.create(project_dir, recursive = TRUE)
dir.create(index_dir, recursive = TRUE)
session_id <- "17317317-3173-4173-8173-173173173173"
switch_session <- "17317317-3173-4173-8173-173173170002"
small_session <- "17317317-3173-4173-8173-173173170003"
transcript <- file.path(project_dir, paste0(session_id, ".jsonl"))
log_paths <- file.path(work, c("app.out", "app.err"))

check <- function(name, condition, detail = "") {
  passed <- isTRUE(condition)
  cat(sprintf("[%s] %-52s %s\n", if (passed) "PASS" else "FAIL", name, detail))
  if (!passed) failures <<- c(failures, name)
  invisible(passed)
}

line <- function(type, uuid, parent, content, sid = session_id) {
  as.character(jsonlite::toJSON(list(
    type = type, uuid = uuid, parentUuid = parent, sessionId = sid,
    message = list(role = type, content = content)
  ), auto_unbox = TRUE, null = "null"))
}
payload <- strrep("x", 20000L)
turn_lines <- function(n, parent, sid = session_id, label = "LARGE") c(
  line("user", paste0("u", n), parent, paste0(label, "_QUESTION ", n), sid),
  line("assistant", paste0("a", n), paste0("u", n), list(list(
    type = "tool_use", id = paste0("tool-", n), name = "Read", input = list(file_path = "R/x.R")
  )), sid),
  line("user", paste0("r", n), paste0("a", n), list(list(
    type = "tool_result", tool_use_id = paste0("tool-", n), content = payload, is_error = FALSE
  )), sid),
  line("assistant", paste0("b", n), paste0("r", n), list(list(
    type = "text", text = paste0(label, "_ANSWER_", n)
  )), sid)
)
write_transcript <- function(path, turns, sid, label) {
  connection <- file(path, open = "wb")
  on.exit(close(connection), add = TRUE)
  previous <- NULL
  for (chunk in split(seq_len(turns), ceiling(seq_len(turns) / 500))) {
    lines <- unlist(lapply(chunk, function(n) {
      out <- turn_lines(n, previous, sid, label)
      previous <<- paste0("b", n)
      out
    }))
    writeBin(charToRaw(paste0(paste(lines, collapse = "\n"), "\n")), connection)
  }
  previous
}
target_mb <- as.numeric(Sys.getenv("AUI_LARGE_HISTORY_MB", "300"))
turns <- max(10L, as.integer(target_mb * 1e6 / 20900))
parent <- write_transcript(transcript, turns, session_id, "LARGE")
cat(sprintf("synthetic transcript: %.1f MB, %d turns\n", file.info(transcript)$size / 1e6, turns))
switch_turns <- max(10L, as.integer(as.numeric(Sys.getenv("AUI_LARGE_HISTORY_SWITCH_MB", "24")) * 1e6 / 20900))
write_transcript(file.path(project_dir, paste0(switch_session, ".jsonl")), switch_turns,
                 switch_session, "SWITCH")
write_transcript(file.path(project_dir, paste0(small_session, ".jsonl")), 5L,
                 small_session, "SMALL")
worker_delay <- Sys.getenv("AUI_LARGE_HISTORY_WORKER_DELAY", "15")

browser <- NULL
app <- callr::r_bg(
  function(project) {
    setwd(project)
    shiny::runApp("tests/verify/large_history_sync_app.R",
                  host = "127.0.0.1", port = as.integer(Sys.getenv("AUI_GATE_PORT")),
                  launch.browser = FALSE)
  },
  args = list(project = project),
  env = c(callr::rcmd_safe_env(),
          CLAUDE_CONFIG_DIR = config_dir,
          AUI_LARGE_HISTORY_INDEX_DIR = index_dir,
          AUI_LARGE_HISTORY_SESSION = session_id,
          AUI_LARGE_HISTORY_SWITCH_SESSION = switch_session,
          AUI_LARGE_HISTORY_SMALL_SESSION = small_session,
          AUI_LARGE_HISTORY_WORKER_DELAY = worker_delay,
          AUI_GATE_PORT = as.character(port),
          HOME = Sys.getenv("HOME")),
  stdout = log_paths[[1L]], stderr = log_paths[[2L]]
)
cleanup <- make_verification_cleanup(
  browser_session = function() browser,
  app_process = function() app,
  paths = log_paths
)
on.exit({
  cleanup()
  unlink(work, recursive = TRUE, force = TRUE)
}, add = TRUE)

for (i in seq_len(120L)) {
  if (!app$is_alive()) break
  if (file.exists(log_paths[[2L]]) &&
      any(grepl("Listening on", readLines(log_paths[[2L]], warn = FALSE)))) break
  Sys.sleep(0.25)
}
if (!app$is_alive()) {
  cat(tail(readLines(log_paths[[2L]], warn = FALSE), 30L), sep = "\n")
  stop("Large-history fixture failed to boot")
}

chromote::set_chrome_args(unique(c(
  chromote::default_chrome_args(),
  "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu",
  "--disable-breakpad", "--disable-crash-reporter", "--no-crash-upload"
)))
browser <- ChromoteSession$new()
source("tests/verify/window_error_capture.R", local = TRUE)
current_stage <- "boot"
window_errors <- capture_browser_window_errors(browser, stage = function() current_stage)
console_errors <- character()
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
    current_stage, "exception:", detail$exception$description %||% detail$text %||% "unknown"
  ))
})
value <- function(script) {
  response <- browser$Runtime$evaluate(script, returnByValue = TRUE)
  if (!is.null(response$exceptionDetails)) stop(response$exceptionDetails$text)
  response$result$value
}
wait_for <- function(script, timeout = 10, interval = 0.1) {
  deadline <- Sys.time() + timeout
  repeat {
    answer <- tryCatch(value(script), error = function(error) FALSE)
    if (isTRUE(answer)) return(TRUE)
    if (Sys.time() >= deadline) return(FALSE)
    Sys.sleep(interval)
  }
}
gap <- function() as.numeric(value(
  "Number((document.getElementById('heartbeat-gap')?.textContent||'0').trim())"
))
click_thread <- function(title) {
  wait_for(sprintf(
    "Array.from(document.querySelectorAll('[data-slot=aui_thread-list-item]')).some(e=>(e.innerText||'').includes('%s'))",
    title
  ), 15) && isTRUE(value(sprintf(
    "(()=>{const e=Array.from(document.querySelectorAll('[data-slot=aui_thread-list-item]')).find(e=>(e.innerText||'').includes('%s'));const b=e?.querySelector('[data-slot=aui_thread-list-item-trigger]')||e;b?.click();return !!b})()",
    title
  )))
}
open_thread <- function(title = "Large History Fixture") {
  browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port))
  browser$Page$loadEventFired()
  wait_for("!!document.querySelector('.aui-root')", 20) && click_thread(title)
}
thread_text <- function() value(
  "(document.querySelector('.aui-thread-viewport')||document.querySelector('.aui-root')||document.body).innerText"
)
error_text_pattern <- "Reopen the conversation|still unavailable|History synchronization failed|Conversation history indexed"
sidecar_count <- function() length(list.files(index_dir, pattern = "^history-.*[.]rds$"))
newest <- sprintf("LARGE_ANSWER_%d", turns)

# Phase 1: cold open of a large transcript (worker slowed past the 12 s wait).
current_stage <- "cold-open"
check("cold open: widget and thread mount", open_thread())
started <- Sys.time()
check("cold open: indexing placeholder shown in the history area",
      wait_for("!!document.querySelector('[data-slot=aui_history_indexing]')", 10))
sidecar_ready <- function() sidecar_count() >= 1L
build_timeout <- as.numeric(Sys.getenv("AUI_LARGE_HISTORY_BUILD_TIMEOUT", "900"))
error_seen <- FALSE
placeholder_lost <- FALSE
arrived <- FALSE
# Read the text and the placeholder in one evaluate: two separate reads let the
# history arrive in between and report a missing placeholder that never was.
cold_snapshot <- "({text:document.body.innerText,placeholder:!!document.querySelector('[data-slot=aui_history_indexing]')})"
while (as.numeric(difftime(Sys.time(), started, units = "secs")) < build_timeout) {
  snap <- tryCatch(value(cold_snapshot), error = function(error) NULL)
  if (is.null(snap)) { Sys.sleep(0.5); next }
  text <- snap$text %||% ""
  if (grepl(error_text_pattern, text)) error_seen <- TRUE
  if (grepl(newest, text, fixed = TRUE)) { arrived <- TRUE; break }
  if (!isTRUE(snap$placeholder)) placeholder_lost <- TRUE
  Sys.sleep(0.5)
}
arrival_seconds <- as.numeric(difftime(Sys.time(), started, units = "secs"))
check("background index build finishes", sidecar_ready(), sprintf("%.1f s", arrival_seconds))
check("cold open: history appears without user action", arrived, sprintf("%.1f s", arrival_seconds))
check("cold open: delivered after the 12 s loader wait (late path)", arrival_seconds > 12,
      sprintf("%.1f s", arrival_seconds))
check("cold open: no error or reopen text while indexing", !error_seen)
check("cold open: placeholder stays until the history arrives", !placeholder_lost)
check("cold open: placeholder gone after delivery",
      wait_for("!document.querySelector('[data-slot=aui_history_indexing]')", 5))
Sys.sleep(1)
check("event loop never stalled > 2 s while indexing", gap() < 2, sprintf("max gap %.2f s", gap()))

# Phase 2: reopen shows the newest turn from the index.
current_stage <- "reopen"
check("reopen: thread mounts", open_thread())
check("reopen: newest turn renders within 10 s",
      wait_for(sprintf("document.body.innerText.includes('%s')", newest), 10))
message_count <- function() as.integer(value(
  "Number(document.querySelector('[data-slot=aui_virtualized-messages]')?.dataset.messageCount || document.querySelectorAll('[data-role=user],[data-role=assistant]').length)"
))
has_older <- wait_for("!!document.querySelector('[data-slot=aui_load_older]')", 10)
check("reopen: older-page control is offered", has_older)
if (has_older) {
  before_count <- message_count()
  value("document.querySelector('[data-slot=aui_load_older]').click()")
  grew <- wait_for(sprintf(
    "Number(document.querySelector('[data-slot=aui_virtualized-messages]')?.dataset.messageCount || document.querySelectorAll('[data-role=user],[data-role=assistant]').length) > %d",
    before_count
  ), 15)
  check("older page loads", grew, sprintf("messages %d -> %d", before_count, message_count()))
}

# Phase 3: reconciler snapshot read after one appended turn.
read_probe <- function(serial, timeout = 60) {
  # The app prefixes each result with the probe serial, so a stale result can
  # never be mistaken for this one. Fields: serial|status|seconds|count|last-id.
  value(sprintf("Shiny.setInputValue('reconcile_probe', %d, {priority:'event'})", serial))
  ok <- wait_for(sprintf(
    "(document.getElementById('reconcile-result')?.textContent||'').trim().startsWith('%d|')",
    serial
  ), timeout, interval = 0.25)
  if (!ok) {
    cat("probe", serial, "timed out; last result:",
        tryCatch(value("document.getElementById('reconcile-result')?.textContent||''"),
                 error = function(error) conditionMessage(error)), "\n")
    return(NULL)
  }
  fields <- trimws(strsplit(trimws(value(
    "document.getElementById('reconcile-result').textContent"
  )), "|", fixed = TRUE)[[1L]])
  fields[-1L]
}
current_stage <- "reconcile-probe"
warm <- read_probe(1L, timeout = 120)
check("warm reconcile snapshot succeeds", identical(warm[[1L]], "ok"), paste(warm, collapse = " "))
connection <- file(transcript, open = "ab")
writeBin(charToRaw(paste0(paste(turn_lines(turns + 1L, parent), collapse = "\n"), "\n")), connection)
close(connection)
appended <- read_probe(2L)
check("append one turn: reconcile read < 5 s",
      identical(appended[[1L]], "ok") && as.numeric(appended[[2L]]) < 5,
      paste(appended, collapse = " "))
check("append one turn: snapshot ends with the new turn",
      identical(appended[[4L]], sprintf("h-b%d", turns + 1L)))
stable <- read_probe(3L)
check("unchanged transcript: reconcile read < 0.5 s",
      identical(stable[[1L]], "ok") && as.numeric(stable[[2L]]) < 0.5,
      paste(stable, collapse = " "))
check("event loop max gap stays < 5 s overall", gap() < 5, sprintf("max gap %.2f s", gap()))

# Phase 4 (OPT-012): after each end-of-turn authoritative refresh (a bounded
# tail), "load older" stays available and loads older turns.
current_stage <- "end-of-turn"
send_composer <- function(text) {
  value("document.querySelector('[contenteditable=true]')?.focus()")
  Sys.sleep(0.3)
  browser$Input$insertText(text = text)
  Sys.sleep(0.3)
  browser$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  browser$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
publish <- function(serial) {
  value(sprintf("Shiny.setInputValue('publish_probe', %d, {priority:'event'})", serial))
  ok <- wait_for(sprintf(
    "(document.getElementById('publish-result')?.textContent||'').trim().startsWith('%d|')", serial
  ), 60, interval = 0.25)
  if (!ok) return(NULL)
  strsplit(trimws(value("document.getElementById('publish-result').textContent")), "|", fixed = TRUE)[[1L]][-1L]
}
end_of_turn <- function(serial, turn) {
  connection <- file(transcript, open = "ab")
  writeBin(charToRaw(paste0(paste(turn_lines(turn, paste0("b", turn - 1L)), collapse = "\n"), "\n")),
           connection)
  close(connection)
  published <- publish(serial)
  check(sprintf("turn %d: tail published with a cursor", serial),
        identical(published[[1L]], "ok") && identical(published[[3L]], "cursor"),
        paste(published, collapse = " "))
  check(sprintf("turn %d: newest turn renders", serial),
        wait_for(sprintf("document.body.innerText.includes('LARGE_ANSWER_%d')", turn), 15))
  offered <- wait_for("!!document.querySelector('[data-slot=aui_load_older]')", 10)
  check(sprintf("turn %d: load older still offered", serial), offered)
  if (offered) {
    before_count <- message_count()
    value("document.querySelector('[data-slot=aui_load_older]').click()")
    grew <- wait_for(sprintf(
      "Number(document.querySelector('[data-slot=aui_virtualized-messages]')?.dataset.messageCount || document.querySelectorAll('[data-role=user],[data-role=assistant]').length) > %d",
      before_count
    ), 15)
    check(sprintf("turn %d: older turns load", serial), grew,
          sprintf("messages %d -> %d", before_count, message_count()))
  }
}
send_composer("OPT012 probe turn")
check("end-of-turn: probe turn completes",
      wait_for("document.body.innerText.includes('PROBE_REPLY')", 15))
# The probe-read phase above already appended turn `turns + 1`.
parent <- paste0("b", turns + 1L)
end_of_turn(10L, turns + 2L)
end_of_turn(11L, turns + 3L)

# Phase 5 (OPT-012): switching away while another never-indexed session builds
# its index does not inject that history into the selected thread.
current_stage <- "switch-away"
before_sidecars <- sidecar_count()
check("switch: second large session opens", click_thread("Switch Indexing Fixture"))
check("switch: indexing placeholder shown",
      wait_for("!!document.querySelector('[data-slot=aui_history_indexing]')", 10))
check("switch: small session opens", click_thread("Small Fixture"))
check("switch: small history renders",
      wait_for("document.body.innerText.includes('SMALL_ANSWER_5')", 15))
switch_started <- Sys.time()
while (sidecar_count() < before_sidecars + 2L &&
       as.numeric(difftime(Sys.time(), switch_started, units = "secs")) < build_timeout) {
  Sys.sleep(1)
}
Sys.sleep(3)
small_view <- thread_text()
check("switch: second index finished", sidecar_count() >= before_sidecars + 2L)
check("switch: selected thread keeps its own history",
      grepl("SMALL_ANSWER_5", small_view, fixed = TRUE) &&
        !grepl("SWITCH_ANSWER_", small_view, fixed = TRUE) &&
        !grepl("LARGE_ANSWER_", small_view, fixed = TRUE))
check("switch: no indexing placeholder on the selected thread",
      isTRUE(value("!document.querySelector('[data-slot=aui_history_indexing]')")))
check("switch: back to the indexed session shows its newest turn",
      click_thread("Switch Indexing Fixture") &&
        wait_for(sprintf("document.body.innerText.includes('SWITCH_ANSWER_%d')", switch_turns), 15))
check("no error or reopen text at the end", !grepl(error_text_pattern, value("document.body.innerText")))

current_stage <- "final"
check("0 console errors/exceptions", length(console_errors) == 0L,
      paste(utils::head(console_errors, 5L), collapse = " | "))
check("0 window errors", length(window_errors()) == 0L)

cleanup()
rm(browser)
invisible(gc())
if (length(failures)) stop(
  "Large-history verification failed: ", paste(failures, collapse = ", ")
)
cat("LARGE_HISTORY_SYNC_DONE\n")
}
main()

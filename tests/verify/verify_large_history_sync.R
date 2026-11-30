# Plan 173 / OPT-002 gate (real install + headless Chromium).
#
# Run AFTER `npm run build && R CMD INSTALL --no-multiarch --with-keep.source .`
# (Home library):
#   Rscript tests/verify/verify_large_history_sync.R   (from the package root)
# Optional: AUI_LARGE_HISTORY_MB (default 300), AUI_LARGE_HISTORY_BUILD_TIMEOUT
# (seconds, default 900). Uses an isolated CLAUDE_CONFIG_DIR and index dir with a
# synthetic transcript; never reads the user's Claude config or calls a model.
#
# Checks: a cold open of a large transcript does not stall the Shiny event loop
# (background index worker, "Indexing" status), the reopened thread shows the
# newest turn, appending one turn makes the reconciler snapshot read < 5 s
# (incremental), an unchanged re-read < 0.5 s, and older pages still load.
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
source("tests/verify/owned_process_cleanup.R", local = TRUE)
work <- tempfile("aui-large-history-")
config_dir <- file.path(work, "claude-config")
index_dir <- file.path(work, "history-index")
project_dir <- file.path(config_dir, "projects", "-synthetic-large-history")
dir.create(project_dir, recursive = TRUE)
dir.create(index_dir, recursive = TRUE)
session_id <- "17317317-3173-4173-8173-173173173173"
transcript <- file.path(project_dir, paste0(session_id, ".jsonl"))
log_paths <- file.path(work, c("app.out", "app.err"))

check <- function(name, condition, detail = "") {
  passed <- isTRUE(condition)
  cat(sprintf("[%s] %-52s %s\n", if (passed) "PASS" else "FAIL", name, detail))
  if (!passed) failures <<- c(failures, name)
  invisible(passed)
}

line <- function(type, uuid, parent, content) {
  as.character(jsonlite::toJSON(list(
    type = type, uuid = uuid, parentUuid = parent, sessionId = session_id,
    message = list(role = type, content = content)
  ), auto_unbox = TRUE, null = "null"))
}
payload <- strrep("x", 20000L)
turn_lines <- function(n, parent) c(
  line("user", paste0("u", n), parent, paste("LARGE_QUESTION", n)),
  line("assistant", paste0("a", n), paste0("u", n), list(list(
    type = "tool_use", id = paste0("tool-", n), name = "Read", input = list(file_path = "R/x.R")
  ))),
  line("user", paste0("r", n), paste0("a", n), list(list(
    type = "tool_result", tool_use_id = paste0("tool-", n), content = payload, is_error = FALSE
  ))),
  line("assistant", paste0("b", n), paste0("r", n), list(list(
    type = "text", text = paste0("LARGE_ANSWER_", n)
  )))
)
target_mb <- as.numeric(Sys.getenv("AUI_LARGE_HISTORY_MB", "300"))
turns <- max(10L, as.integer(target_mb * 1e6 / 20900))
connection <- file(transcript, open = "wb")
parent <- NULL
for (chunk in split(seq_len(turns), ceiling(seq_len(turns) / 500))) {
  lines <- unlist(lapply(chunk, function(n) {
    out <- turn_lines(n, parent)
    parent <<- paste0("b", n)
    out
  }))
  writeBin(charToRaw(paste0(paste(lines, collapse = "\n"), "\n")), connection)
}
close(connection)
cat(sprintf("synthetic transcript: %.1f MB, %d turns\n", file.info(transcript)$size / 1e6, turns))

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
open_thread <- function() {
  browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port))
  browser$Page$loadEventFired()
  wait_for("!!document.querySelector('.aui-root')", 20) &&
    wait_for("Array.from(document.querySelectorAll('[data-slot=aui_thread-list-item]')).some(e=>(e.innerText||'').includes('Large History Fixture'))", 15) &&
    isTRUE(value("(()=>{const e=Array.from(document.querySelectorAll('[data-slot=aui_thread-list-item]')).find(e=>(e.innerText||'').includes('Large History Fixture'));const b=e?.querySelector('[data-slot=aui_thread-list-item-trigger]')||e;b?.click();return !!b})()"))
}
newest <- sprintf("LARGE_ANSWER_%d", turns)

# Phase 1: cold open of a large transcript.
check("cold open: widget and thread mount", open_thread())
indexing_seen <- wait_for(sprintf(
  "document.body.innerText.includes('Indexing') || document.body.innerText.includes('%s')", newest
), 10)
check("cold open: indexing status or history appears", indexing_seen)
sidecar_ready <- function() length(list.files(index_dir, pattern = "^history-.*[.]rds$")) > 0L
build_timeout <- as.numeric(Sys.getenv("AUI_LARGE_HISTORY_BUILD_TIMEOUT", "900"))
started <- Sys.time()
while (!sidecar_ready() && as.numeric(difftime(Sys.time(), started, units = "secs")) < build_timeout) {
  Sys.sleep(1)
}
build_seconds <- as.numeric(difftime(Sys.time(), started, units = "secs"))
check("background index build finishes", sidecar_ready(), sprintf("%.1f s", build_seconds))
Sys.sleep(1)
check("event loop never stalled > 2 s while indexing", gap() < 2, sprintf("max gap %.2f s", gap()))

# Phase 2: reopen shows the newest turn from the index.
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

cleanup()
rm(browser)
invisible(gc())
if (length(failures)) stop(
  "Large-history verification failed: ", paste(failures, collapse = ", ")
)
cat("LARGE_HISTORY_SYNC_DONE\n")
}
main()

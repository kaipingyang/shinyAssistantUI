# Plan 204 gate: an idle Claude Code process is closed and the next message
# resumes the conversation. Installed package + ClaudeAgentSDK + headless
# Chromium against the local fake CLI (tests/verify/fixtures/claude_keep_runs.py);
# temporary HOME and CLAUDE_CONFIG_DIR, no provider, nothing executed.
# The idle limit is set to a few seconds for the gate.
#   Rscript tests/verify/verify_idle_cli_reclaim.R
# Checks: after a reply the CLI process stays (busy/recent); once idle past the
# limit it is closed (process gone, no orphan); the next message starts a CLI
# that resumes the same session and replies; a reply that is still running is
# never closed. 0.5.8.9056: a CLI with a running background shell or a
# scheduled cron is not closed while they last, and is closed once they end
# and it has been idle again; a CLI that ends by itself says so (exit code).
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x) || !length(x) || is.na(x[1])) y else x
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
project <- normalizePath(".")
root <- tempfile("idle-cli-"); dir.create(root, mode = "0700")
sid <- "44444444-1111-4111-8111-111111111111"
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
IDLE_MINUTES <- 0.1   # 6 s
app <- callr::r_bg(function(project, root, port, sid, idle) {
  config <- file.path(root, "claude-config")
  Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config, AUI_KEEP_ROOT = root,
             AUI_KEEP_SECONDS = "8", AUI_BG_SECONDS = "15", CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
             SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  options(shinyAssistantUI.claude_idle_start_delay = 0,
          shinyAssistantUI.cli_idle_minutes = idle,
          shinyAssistantUI.cli_idle_check_seconds = 1)
  stopifnot(file.copy(file.path(project, "tests/verify/fixtures/claude_keep_runs.py"), file.path(root, "claude")))
  Sys.chmod(file.path(root, "claude"), "0755")
  Sys.setenv(PATH = paste(root, Sys.getenv("PATH"), sep = .Platform$path.sep))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI); library(ClaudeAgentSDK) })
  dir <- file.path(config, "projects", gsub("[^a-zA-Z0-9]", "-", root))
  dir.create(dir, recursive = TRUE)
  rec <- function(role, content, id, parent) as.character(jsonlite::toJSON(list(
    type = role, uuid = id, parentUuid = parent, sessionId = sid, cwd = root,
    timestamp = "2026-12-06T00:00:00Z", message = list(role = role, content = content)
  ), auto_unbox = TRUE, null = "null"))
  writeLines(c(rec("user", "HELLO_Idle", "i-u", NULL),
               rec("assistant", list(list(type = "text", text = "HISTORY_READY_Idle")), "i-a", "i-u")),
             file.path(dir, paste0(sid, ".jsonl")))
  handler <- make_claude_handler(
    options = ClaudeAgentOptions(cwd = root, include_partial_messages = TRUE,
                                 permission_mode = "default", permission_prompt_tool_name = "stdio"),
    session_map_path = file.path(root, "session-map.rds"),
    cwd_provider = function(...) root
  )
  onStop(attr(handler, "cleanup"))
  ui <- bslib::page_fluid(tags$head(tags$link(rel = "icon", href = "data:,")),
                          assistantUIOutput("chat", height = "94vh"))
  server <- function(input, output, session) {
    loader <- make_claude_session_loader(file.path(root, "session-map.rds"))
    api <- assistantUIServer(
      "chat", handler, persistence = "server", show_thread_list = TRUE,
      on_session_load = function(session_id, thread_id, send_thread, cursor = NULL, limit = 50L, project = NULL) {
        loader(session_id, thread_id, send_thread, cursor, limit, project)
      }
    )
    session$onFlushed(function() {
      api$send_sessions(list(sessions = list(list(id = sid, title = "Idle", project = root))))
    }, once = TRUE)
  }
  runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(project = project, root = root, port = port, sid = sid, idle = IDLE_MINUTES),
supervise = TRUE, stderr = stderr, stdout = file.path(root, "app.out"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit({ cleanup(); unlink(root, recursive = TRUE) }, add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok); cat(sprintf("[%s] %-66s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
for (i in 1:300) {
  if (!app$is_alive() || (file.exists(stderr) && any(grepl("Listening on", readLines(stderr, warn = FALSE), fixed = TRUE)))) break
  Sys.sleep(0.1)
}
b <- ChromoteSession$new(width = 1200, height = 900)
errs <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, "exception"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
wait_r <- function(fn, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(fn())) return(TRUE); Sys.sleep(0.25) }; FALSE }
has <- function(text) sprintf("document.body.innerText.includes(%s)", toJSON(text, auto_unbox = TRUE))
count_text <- function(text) ev(sprintf("document.body.innerText.split(%s).length-1", toJSON(text, auto_unbox = TRUE))) %||% 0
shot <- function(name) if (nzchar(shots)) writeBin(base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
peer <- function() {
  path <- file.path(root, "peer-events.jsonl")
  if (!file.exists(path)) return(list())
  lapply(readLines(path, warn = FALSE), fromJSON)
}
kinds <- function(kind) Filter(function(e) identical(e$kind, kind), peer())
pid_alive <- function(pid) isTRUE(tryCatch(tools::pskill(as.integer(pid), 0L), error = function(e) FALSE))
send <- function(text) {
  ev("document.querySelector('[contenteditable=true]').focus(); true"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
chk("history opens", waitf(sprintf("(()=>{const row=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].find(x=>x.innerText.includes('Idle'));const btn=row?.querySelector('[data-slot=aui_thread-list-item-trigger]');if(!btn)return false;btn.click();return true})()"), 20) &&
      waitf(has("HISTORY_READY_Idle"), 20))

# 1) A running reply (8 s, longer than the 6 s idle limit) is never closed.
send("SLOW_STREAM")
chk("first reply finishes on its CLI", waitf(has("SLOW_STREAM_DONE"), 40))
first <- kinds("connected")
chk("one CLI process served the first reply", length(first) == 1L)
chk("the CLI was not closed during the 8 s reply", length(kinds("exited")) == 0L &&
      length(kinds("interrupt")) == 0L)
shot("01-first-reply")

# 2) Idle past the limit: the CLI is closed and its process ends.
first_pid <- first[[1L]]$pid
chk("the idle CLI is closed", wait_r(function() length(kinds("exited")) >= 1L, 30))
chk("its process is gone", wait_r(function() !pid_alive(first_pid), 10), paste("pid", first_pid))

# 3) The next message resumes the same session on a new CLI.
send("SLOW_STREAM")
chk("second reply finishes", waitf(sprintf("%s>=2", "document.body.innerText.split('SLOW_STREAM_DONE').length-1"), 40))
conns <- kinds("connected")
chk("a new CLI was started", length(conns) == 2L && !identical(conns[[2L]]$pid, first_pid))
chk("it resumed the same session", identical(conns[[2L]]$session, sid))
shot("02-resumed")

# 4) A background shell (15 s) outlives the 6 s idle limit: kept while it runs.
exits <- function() length(kinds("exited"))
before <- exits()
send("BG_SHELL")
chk("background shell reply finishes", waitf(has("BG_SHELL_STARTED"), 40))
shell <- kinds("bg_shell_started")
chk("the fake CLI started a shell process", length(shell) == 1L)
Sys.sleep(10)
chk("CLI kept while its background shell runs (10 s > idle limit)", exits() == before)
chk("the shell process is still running", length(shell) == 1L && pid_alive(shell[[1L]]$pid))
chk("the shell finishes by itself", wait_r(function() length(kinds("bg_shell_finished")) == 1L, 20))
chk("then the idle CLI is closed", wait_r(function() exits() == before + 1L, 30))

# 5) A scheduled cron keeps the CLI until it is deleted.
before <- exits()
send("CRON_CREATE")
chk("cron reply finishes", waitf(has("CRON_CREATE_DONE"), 40))
Sys.sleep(10)
chk("CLI kept while a cron is scheduled (10 s > idle limit)", exits() == before)
send("CRON_DELETE")
chk("cron delete reply finishes", waitf(has("CRON_DELETE_DONE"), 40))
chk("after CronDelete the idle CLI is closed", wait_r(function() exits() == before + 1L, 30))
shot("03-unattended")

# 6) A CLI that ends by itself is reported with its exit code.
send("EXIT_AFTER")
chk("reply before the exit finishes", waitf(has("EXIT_AFTER_DONE"), 40))
chk("the conversation says the CLI ended by itself", waitf(has("ended by itself (exit code 3)"), 20))
chk("the app output names it", wait_r(function() any(grepl("ended by itself (exit code 3)",
  readLines(stderr, warn = FALSE), fixed = TRUE)), 10))
shot("04-exit-note")
chk("0 page exceptions", length(errs) == 0L)
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("IDLE_CLI_RECLAIM_DONE\n")

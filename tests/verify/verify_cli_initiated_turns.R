# Gate (0.5.8.9056): a turn the Claude CLI starts by itself (a Monitor /
# background-task notification, no user send) is never shown as "stopped
# unexpectedly" while the CLI is alive. Real installed package + ClaudeAgentSDK +
# headless Chromium against a local fake CLI
# (tests/verify/fixtures/claude_cli_initiated.py); temporary HOME and
# CLAUDE_CONFIG_DIR, no provider, nothing executed.
#   Rscript tests/verify/verify_cli_initiated_turns.R
#   AUI_SHOTS=/tmp/cli-turn-shots Rscript tests/verify/verify_cli_initiated_turns.R
# Checks: after the sent turn ends, the CLI-initiated turn's tool call appears;
# while that tool runs there is no interrupted-turn notice, also after a reload
# and reopening the thread; the turn's end replaces it; the CLI is never
# interrupted; a sub-agent notification turn that asks an AskUserQuestion shows
# the card without the notice and the answer reaches the CLI; 0 page exceptions.
# 0.5.9.9009: the CLI-initiated turn shows as running with Stop (also after a
# reload), the last message has no Refresh (regenerate) button meanwhile, a
# message queued during it (Queue button) reaches the CLI only after the turn ends,
# running ends at the turn's Result, and Stop interrupts the CLI.
# 0.5.9.9024: one divider ("Background update · HH:MM" for the Monitor event,
# "Background task finished · Agent "Helper" finished · HH:MM" for the sub-agent)
# precedes the CLI-initiated turn, live and after a reload; the raw notification
# text is never shown.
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
root <- tempfile("cli-turns-"); dir.create(root, mode = "0700")
sessions <- setNames(paste0(c("11111111", "22222222", "33333333"), "-1111-4111-8111-111111111111"),
                     c("Alpha", "Beta", "Gamma"))
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(project, root, port, sessions) {
  config <- file.path(root, "claude-config")
  Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config, AUI_CLI_ROOT = root,
             AUI_CLI_DELAY = "2", AUI_CLI_HOLD = "25", CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
             SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  options(shinyAssistantUI.claude_idle_start_delay = 0)
  stopifnot(file.copy(file.path(project, "tests/verify/fixtures/claude_cli_initiated.py"), file.path(root, "claude")))
  Sys.chmod(file.path(root, "claude"), "0755")
  Sys.setenv(PATH = paste(root, Sys.getenv("PATH"), sep = .Platform$path.sep))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI); library(ClaudeAgentSDK) })
  dir <- file.path(config, "projects", gsub("[^a-zA-Z0-9]", "-", root))
  dir.create(dir, recursive = TRUE)
  for (title in names(sessions)) {
    sid <- sessions[[title]]
    rec <- function(role, content, id, parent) as.character(jsonlite::toJSON(list(
      type = role, uuid = id, parentUuid = parent, sessionId = sid, cwd = root,
      timestamp = "2026-12-06T00:00:00Z", message = list(role = role, content = content)
    ), auto_unbox = TRUE, null = "null"))
    writeLines(c(rec("user", paste0("HELLO_", title), paste0(title, "-u"), NULL),
                 rec("assistant", list(list(type = "text", text = paste0("HISTORY_READY_", title))),
                     paste0(title, "-a"), paste0(title, "-u"))),
               file.path(dir, paste0(sid, ".jsonl")))
  }
  handler <- make_claude_handler(
    options = ClaudeAgentOptions(cwd = root, include_partial_messages = TRUE,
                                 permission_mode = "default", permission_prompt_tool_name = "stdio"),
    session_map_path = file.path(root, "session-map.rds"),
    cwd_provider = function(...) root   # as the addin does
  )
  onStop(attr(handler, "cleanup"))
  ui <- bslib::page_fluid(tags$head(tags$link(rel = "icon", href = "data:,")),
                          assistantUIOutput("chat", height = "94vh"))
  server <- function(input, output, session) {
    embedded <- grepl("embedded=1", isolate(session$clientData$url_search), fixed = TRUE)
    loader <- make_claude_session_loader(file.path(root, "session-map.rds"))
    api <- assistantUIServer(
      "chat", handler, persistence = "server", show_thread_list = TRUE, max_concurrent_runs = 2L,
      keep_runs_on_disconnect = !embedded,
      on_session_load = function(session_id, thread_id, send_thread, cursor = NULL, limit = 50L, project = NULL) {
        loader(session_id, thread_id, send_thread, cursor, limit, project)
      }
    )
    session$onFlushed(function() {
      api$send_sessions(list(sessions = lapply(names(sessions), function(title)
        list(id = sessions[[title]], title = title, project = root))))
    }, once = TRUE)
  }
  runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(project = project, root = root, port = port, sessions = sessions),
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
has <- function(text) sprintf("document.body.innerText.includes(%s)", toJSON(text, auto_unbox = TRUE))
shot <- function(name) if (nzchar(shots)) writeBin(base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
peer <- function() {
  path <- file.path(root, "peer-events.jsonl")
  if (!file.exists(path)) return(list())
  lapply(readLines(path, warn = FALSE), fromJSON)
}
peer_has <- function(kind, title) any(vapply(peer(), function(e) identical(e$kind, kind) && identical(e$session, sessions[[title]]), logical(1)))
open_page <- function(query = "") {
  b$Page$navigate(sprintf("http://127.0.0.1:%d/%s", port, query)); b$Page$loadEventFired()
  waitf("!!document.querySelector('[contenteditable=true]')", 40)
}
select <- function(title) {
  waitf(sprintf("(()=>{const row=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].find(x=>x.innerText.includes(%s));const btn=row?.querySelector('[data-slot=aui_thread-list-item-trigger]');if(!btn)return false;btn.click();return true})()",
                toJSON(title, auto_unbox = TRUE)), 20) &&
    waitf(has(paste0("HISTORY_READY_", title)), 20)
}
send <- function(text) {
  ev("document.querySelector('[contenteditable=true]').focus(); true"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
waitf_r <- function(pred, secs = 10) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(pred())) return(TRUE); Sys.sleep(0.3) }; FALSE }
reload_and_wait <- function(secs = 3) { b$Page$reload(); Sys.sleep(secs); waitf("!!document.querySelector('[contenteditable=true]')", 40) }

# 0.5.9.9024: a divider (whose text starts with `label`) sits inside an assistant
# row, after the sent turn's reply and before the row/text `after`; one divider,
# not a user bubble; with a local HH:MM time.
divider_before <- function(label, after) sprintf("(()=>{const ds=[...document.querySelectorAll('[data-slot=aui_cli_notice]')];if(ds.length!==1)return false;const d=ds[0];const t=d.textContent;if(!t.startsWith(%s)||!/\\d\\d:\\d\\d$/.test(t))return false;if(!d.closest('[data-role=assistant]')||d.closest('[data-role=user]'))return false;const w=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);let n,seen=false;while((n=w.nextNode())){if(d.contains(n)){seen=true;continue}if(n.textContent.includes(%s))return seen}return false})()",
  toJSON(label, auto_unbox = TRUE), toJSON(after, auto_unbox = TRUE))
banner <- "!!document.querySelector('[data-slot=aui_interrupted_turn]')"
no_banner_for <- function(secs) {
  t <- Sys.time() + secs; seen <- FALSE
  while (Sys.time() < t) { if (isTRUE(ev(banner))) seen <- TRUE; Sys.sleep(0.25) }
  !seen
}
running <- "!!document.querySelector('.aui-composer-cancel:not([disabled])')"
refresh <- "[...document.querySelectorAll('.aui-assistant-action-bar-root')].some(r=>r.textContent.includes('Refresh'))"
not_for <- function(js, secs) {
  t <- Sys.time() + secs
  while (Sys.time() < t) { if (isTRUE(ev(js))) return(FALSE); Sys.sleep(0.25) }
  TRUE
}
peer_at <- function(kind, title, command = NULL) {
  hits <- Filter(function(e) identical(e$kind, kind) && identical(e$session, sessions[[title]]) &&
                   (is.null(command) || identical(e$command, command)), peer())
  if (length(hits)) hits[[1L]]$at else NA_real_
}

chk("page opens", open_page())
chk("Alpha history opens", select("Alpha"))
send("START_MONITOR")
chk("the sent turn finishes", waitf(has("MONITOR_STARTED"), 30) &&
      waitf(sprintf("!(%s)", running), 15))
chk("an idle last reply offers Refresh", waitf(refresh, 5))
chk("the CLI starts a turn by itself", waitf_r(function() peer_has("cli_turn_started", "Alpha"), 15))
chk("its tool call appears on the page", waitf(has("CLI_TURN_TOOL"), 10))
chk("the CLI-initiated turn shows as running with Stop", waitf(running, 10))
chk("no Refresh on the last message while it runs", not_for(refresh, 2))
shot("01-cli-turn-tool")
chk("no interrupted-turn notice while its tool runs", no_banner_for(4))
chk("a divider precedes the CLI-initiated turn (live)", waitf(divider_before("Background update", "CLI_TURN_TOOL"), 10))
chk("page reloads during the CLI-initiated turn", reload_and_wait())
chk("Alpha reopens", select("Alpha"))
chk("the reopened history shows the tool call", waitf(has("CLI_TURN_TOOL"), 15))
shot("02-reopened-during-cli-turn")
chk("no interrupted-turn notice after reopening", no_banner_for(3))
chk("the divider is still there after the reload", waitf(divider_before("Background update", "CLI_TURN_TOOL"), 10))
chk("after the reload it still shows as running with Stop", waitf(running, 10))
chk("no Refresh on the last message after the reload", not_for(refresh, 1))
# While a reply runs, Enter does not send; the composer's Queue button queues
# the message (as during a turn the user sent).
ev("document.querySelector('[contenteditable=true]').focus(); true"); Sys.sleep(0.2)
b$Input$insertText(text = "QUEUED_MSG"); Sys.sleep(0.3)
queued_clicked <- isTRUE(ev("(()=>{const q=document.querySelector('.aui-composer-queue-btn');if(!q)return false;q.click();return true})()"))
Sys.sleep(2)
# 0.5.9.9011: the queued message is listed above the composer (not as a sent message).
queued_listed <- "[...document.querySelectorAll('[data-slot=aui_queued_message_text]')].some(e=>e.textContent.includes('QUEUED_MSG'))"
queued_sent <- "[...document.querySelectorAll('[data-slot=aui_message-group]')].some(e=>e.innerText.includes('QUEUED_MSG'))"
chk("a message queued during the turn waits", queued_clicked &&
      isTRUE(ev(queued_listed)) && !isTRUE(ev(queued_sent)) &&
      !peer_has("cli_turn_completed", "Alpha") && is.na(peer_at("user", "Alpha", "QUEUED_MSG")))
chk("the CLI-initiated turn's end is shown", waitf(has("CLI_TURN_DONE"), 30))
chk("still no interrupted-turn notice at the end", no_banner_for(2))
shot("03-cli-turn-done")
chk("the queued message reaches the CLI after the turn ends", waitf_r(function() {
  done_at <- peer_at("cli_turn_completed", "Alpha"); sent_at <- peer_at("user", "Alpha", "QUEUED_MSG")
  !is.na(done_at) && !is.na(sent_at) && sent_at > done_at
}, 15))
chk("its reply is shown and running ends", waitf(has("QUEUED_REPLY"), 20) &&
      waitf(sprintf("!(%s)", running), 15))
chk("the CLI was never interrupted",
    !peer_has("interrupt", "Alpha") && peer_has("cli_turn_completed", "Alpha"))

# 2) A sub-agent's completion notification wakes the CLI; the new turn asks an
# AskUserQuestion and waits for the answer (the 13:15 / 14:02 / 17:39 reports).
chk("Beta history opens", select("Beta"))
send("START_QUESTION")
chk("the sent turn finishes (sub-agent started)", waitf(has("SUBAGENT_STARTED"), 30) &&
      waitf(sprintf("!(%s)", running), 15))
chk("the notification starts a turn that asks", waitf_r(function() peer_has("question_asked", "Beta"), 15))
chk("the question card appears", waitf("!!document.querySelector('[data-slot=\"ask-user-question\"] [data-ask-option=OptA]')", 15))
chk("the sub-agent divider shows its summary", waitf(divider_before('Background task finished \u00b7 Agent "Helper" finished', "PICK_ONE?"), 10))
chk("the raw notification text is not shown", !isTRUE(ev(has("RAW_NOTICE_RESULT"))) &&
      !isTRUE(ev(has("task-notification"))))
chk("the question turn shows as running", waitf(running, 10))
shot("04-question-pending")
chk("no interrupted-turn notice while the question waits", no_banner_for(4))
jclick <- function(sel) ev(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return false;e.click();return true})()",
                                   toJSON(sel, auto_unbox = TRUE)))
jclick("[data-ask-option='OptA'] input"); Sys.sleep(0.3)
jclick("[data-ask-submit]")
chk("the answer reaches the CLI", waitf_r(function() any(vapply(peer(), function(e)
  identical(e$kind, "question_decided") && identical(e$session, sessions[["Beta"]]) && isTRUE(e$allowed), logical(1))), 15))
chk("the question turn's end is shown", waitf(has("QUESTION_TURN_DONE"), 30))
chk("no interrupted-turn notice after the question turn", no_banner_for(2))
chk("running ends at the question turn's Result", waitf(sprintf("!(%s)", running), 15))
chk("page reloads after the question turn", reload_and_wait())
chk("Beta reopens", select("Beta"))
chk("the summary divider is there after the reload", waitf(divider_before('Background task finished \u00b7 Agent "Helper" finished', "QUESTION_TURN_DONE"), 15) &&
      isTRUE(ev("document.querySelectorAll('[data-slot=aui_cli_notice]').length === 1")))
shot("05-question-done")
chk("the CLI was never interrupted (Beta)", !peer_has("interrupt", "Beta"))

# 3) Stop during a CLI-initiated turn interrupts the CLI.
chk("Gamma history opens", select("Gamma"))
send("START_MONITOR")
chk("the sent turn finishes (Gamma)", waitf(has("MONITOR_STARTED"), 30) &&
      waitf(sprintf("!(%s)", running), 15))
chk("the CLI starts a turn by itself (Gamma)", waitf_r(function() peer_has("cli_turn_started", "Gamma"), 15))
chk("it shows as running with Stop (Gamma)", waitf(running, 10))
jclick(".aui-composer-cancel")
chk("Stop interrupts the CLI", waitf_r(function() peer_has("interrupt", "Gamma"), 10))
chk("running ends after Stop", waitf(sprintf("!(%s)", running), 15) && not_for(running, 2))
shot("06-cli-turn-stopped")
chk("the stopped turn never finished", !peer_has("cli_turn_completed", "Gamma") &&
      !isTRUE(ev(has("CLI_TURN_DONE"))))

chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) {
  cat("peer events:\n")
  for (e in peer()) cat(" ", names(sessions)[match(e$session, sessions)] %||% e$session, e$kind,
                         paste(unlist(e[setdiff(names(e), c("kind", "session", "at"))]), collapse = " "), "\n")
  cat(tail(readLines(stderr, warn = FALSE), 40), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("CLI_INITIATED_TURNS_DONE\n")

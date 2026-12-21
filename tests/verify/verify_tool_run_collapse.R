# 0.5.8.9052 gate: closing a "Bash ×N" run hides every card in it while a later
# Bash keeps running, after the user opened one of the cards, and after the turn
# ends (history sync). Real installed package + ClaudeAgentSDK + headless Chromium
# against a local fake Claude CLI (tests/verify/fixtures/claude_tool_run_collapse.py)
# in a temporary HOME; no provider, no real tool runs, nothing opened in an IDE.
#   Rscript tests/verify/verify_tool_run_collapse.R
#   AUI_SHOTS=/tmp/aui-9052-shots AUI_TRC_HOLD=20 Rscript tests/verify/verify_tool_run_collapse.R
# Cases:
# * RUN_PAIR: Bash (failed), Bash (failed), text, Bash running 20 s. The two failed
#   cards form "Bash ×2 · 2 failed"; before 9052 they stayed visible when the run
#   was closed (shown next to the run header instead of inside it).
# * RUN_TRIPLE: Bash, Bash, Bash running 20 s, all in one "Bash ×3" run.
# Each case: open the run, open its first card, close the run, wait while the
# last Bash runs; every card of the run is hidden and its message row carries the
# run's id (each call is its own message row, so the row is the card's run
# container). Checked again after the turn ends, then open/close once more.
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
hold <- as.numeric(Sys.getenv("AUI_TRC_HOLD", "20"))
repo <- normalizePath(".")
root <- normalizePath(tempfile("tool-run-collapse-"), mustWork = FALSE); dir.create(root, mode = "0700")
root <- normalizePath(root)
project <- file.path(root, "projects", "demo_app")
dir.create(project, recursive = TRUE)
session_id <- "63333333-3333-4333-8333-333333333333"
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(repo, root, project, port, session_id, hold) {
  config <- file.path(root, "claude-config")
  Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config, AUI_TRC_PROJECT = project, AUI_TRC_HOLD = hold,
             CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
             SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  options(shinyAssistantUI.claude_idle_start_delay = 0)
  bin <- file.path(root, "bin"); dir.create(bin)
  stopifnot(file.copy(file.path(repo, "tests/verify/fixtures/claude_tool_run_collapse.py"), file.path(bin, "claude")))
  Sys.chmod(file.path(bin, "claude"), "0755")
  Sys.setenv(PATH = paste(bin, Sys.getenv("PATH"), sep = .Platform$path.sep))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI); library(ClaudeAgentSDK) })
  message("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=", packageVersion("shinyAssistantUI"),
          " SDK=", packageVersion("ClaudeAgentSDK"))
  dir <- file.path(config, "projects", gsub("[^a-zA-Z0-9]", "-", project))
  dir.create(dir, recursive = TRUE)
  rec <- function(role, content, id, parent) as.character(jsonlite::toJSON(list(
    type = role, uuid = id, parentUuid = parent, sessionId = session_id, cwd = project,
    timestamp = "2026-12-16T00:00:00Z", message = list(role = role, content = content)
  ), auto_unbox = TRUE, null = "null"))
  writeLines(c(rec("user", "HELLO_Runs", "runs-u", NULL),
               rec("assistant", list(list(type = "text", text = "HISTORY_READY_Runs")), "runs-a", "runs-u")),
             file.path(dir, paste0(session_id, ".jsonl")))
  testthat::local_mocked_bindings(
    navigateToFile = function(...) invisible(NULL),
    getSourceEditorContext = function(...) list(path = ""),
    .package = "rstudioapi"
  )
  handler <- make_claude_handler(
    options = ClaudeAgentOptions(cwd = project, include_partial_messages = TRUE,
                                 permission_mode = "bypassPermissions"),
    session_map_path = file.path(root, "session-map.rds"),
    cwd_provider = function(...) project
  )
  onStop(attr(handler, "cleanup"))
  ui <- bslib::page_fluid(tags$head(tags$link(rel = "icon", href = "data:,")),
                          assistantUIOutput("chat", height = "94vh"))
  server <- function(input, output, session) {
    loader <- make_claude_session_loader(file.path(root, "session-map.rds"))
    api <- assistantUIServer(
      "chat", handler, persistence = "server", show_thread_list = TRUE, working_dir = project,
      on_session_load = function(session_id, thread_id, send_thread, cursor = NULL, limit = 50L, project = NULL) {
        loader(session_id, thread_id, send_thread, cursor, limit, project)
      }
    )
    session$onFlushed(function() {
      api$send_sessions(list(sessions = list(list(id = session_id, title = "Runs", project = project))))
    }, once = TRUE)
  }
  runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(repo = repo, root = root, project = project, port = port, session_id = session_id, hold = hold),
supervise = TRUE, stderr = stderr, stdout = file.path(root, "app.out"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit({ cleanup(); unlink(root, recursive = TRUE) }, add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok); cat(sprintf("[%s] %-72s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
for (i in 1:300) {
  if (!app$is_alive() || (file.exists(stderr) && any(grepl("Listening on", readLines(stderr, warn = FALSE), fixed = TRUE)))) break
  Sys.sleep(0.1)
}
cat(grep("INSTALL=", readLines(stderr, warn = FALSE), value = TRUE), sep = "\n")
chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
b <- ChromoteSession$new(width = 1280, height = 960)
errs <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, m$exceptionDetails$text %||% "exception"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
q <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
has <- function(text) sprintf("document.body.innerText.includes(%s)", q(text))
shot <- function(name) if (nzchar(shots)) writeBin(base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
select <- function(title) {
  waitf(sprintf("(()=>{const row=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].find(x=>x.innerText.includes(%s));const btn=row?.querySelector('[data-slot=aui_thread-list-item-trigger]');if(!btn)return false;btn.click();return true})()", q(title)), 20)
}
send <- function(text) {
  ev("document.querySelector('[contenteditable=true]').focus(); true"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
# The card whose header names `marker` (aria-label holds the full command, also when hidden).
card_js <- function(marker) sprintf(
  "[...document.querySelectorAll('.aui-shiny-tool')].find(c=>c.querySelector('[data-slot=tool-fallback-trigger]')?.getAttribute('aria-label')?.includes(%s))",
  q(marker))
run_id <- function(marker) ev(sprintf("(()=>{const c=%s;return c?.closest('[data-tool-run]')?.dataset.toolRun??null})()", card_js(marker)))
trig_js <- function(id) sprintf("document.querySelector('[data-slot=aui_tool_run_trigger][data-tool-run-id=%s]')", q(id))
# Per card: rendered, the run id of its row; plus the run header.
state <- function(id, markers) {
  s <- ev(sprintf("(()=>{const t=%s;return {label:t?.getAttribute('aria-label')??null,text:t?.innerText??null,
    expanded:t?.getAttribute('aria-expanded')??null,cards:%s.map(m=>{const c=[...document.querySelectorAll('.aui-shiny-tool')].find(x=>x.querySelector('[data-slot=tool-fallback-trigger]')?.getAttribute('aria-label')?.includes(m));
      return {m,found:!!c,shown:!!c&&c.getClientRects().length>0,run:c?.closest('[data-tool-run]')?.dataset.toolRun??null,
        running:c?.querySelector('[data-slot=tool-fallback-trigger]')?.getAttribute('aria-label')?.startsWith('Running')??false}})}})()",
    trig_js(id), q(markers)))
  s
}
describe <- function(s) paste0(s$label %||% "-", " expanded=", s$expanded %||% "-", " | ",
  paste(vapply(s$cards, function(c) sprintf("%s:%s%s", c$m, if (isTRUE(c$shown)) "shown" else "hidden",
                                          if (isTRUE(c$running)) "(running)" else ""), ""), collapse = " "))
check_closed <- function(label, id, members, markers) {
  s <- state(id, markers)
  cards <- Filter(function(c) c$m %in% members, s$cards)
  chk(sprintf("%s: run header closed", label), identical(s$expanded, "false"), describe(s))
  chk(sprintf("%s: every card of the run is hidden", label),
      length(cards) == length(members) && all(vapply(cards, function(c) isTRUE(c$found) && !isTRUE(c$shown), TRUE)),
      describe(s))
  chk(sprintf("%s: each card's row belongs to the run", label),
      all(vapply(cards, function(c) identical(c$run, id), TRUE)),
      paste(vapply(cards, function(c) c$run %||% "none", ""), collapse = ","))
  s
}
check_open <- function(label, id, members, markers) {
  s <- state(id, markers)
  cards <- Filter(function(c) c$m %in% members, s$cards)
  chk(sprintf("%s: open run shows all %d cards", label, length(members)),
      identical(s$expanded, "true") && all(vapply(cards, function(c) isTRUE(c$shown), TRUE)), describe(s))
}
toggle <- function(id) ev(sprintf("(()=>{const t=%s;if(!t)return false;t.click();return true})()", trig_js(id)))

run_case <- function(prompt, count, members, slow, done) {
  markers <- unique(c(members, slow))
  send(prompt)
  chk(sprintf("%s: last Bash is running", prompt), waitf(sprintf(
    "(()=>{const c=%s;return !!c&&c.querySelector('[data-slot=tool-fallback-trigger]').getAttribute('aria-label').startsWith('Running')})()",
    card_js(slow)), 30))
  id <- run_id(members[[1]])
  chk(sprintf("%s: run header Bash ×%d", prompt, count),
      !is.null(id) && waitf(sprintf("%s?.getAttribute('aria-label')===%s", trig_js(id), q(sprintf("Bash ×%d", count))), 5),
      describe(state(id %||% "", markers)))
  if (is.null(id)) return(invisible())
  if (!identical(state(id, markers)$expanded, "true")) toggle(id)
  Sys.sleep(0.6)
  check_open(sprintf("%s running", prompt), id, members, markers)
  first <- card_js(members[[1]])
  ev(sprintf("(()=>{const c=%s;c.querySelector('[data-slot=tool-fallback-trigger]').click();return true})()", first))
  chk(sprintf("%s: first card opened", prompt),
      waitf(sprintf("!!(%s)?.querySelector('[data-slot=tool-fallback-content]')", first), 5))
  shot(paste0(tolower(prompt), "-01-open"))
  toggle(id)
  Sys.sleep(3)  # the last Bash keeps running (its elapsed time updates)
  s <- check_closed(sprintf("%s running, closed", prompt), id, members, markers)
  chk(sprintf("%s: still running while checked", prompt),
      any(vapply(s$cards, function(c) identical(c$m, slow) && isTRUE(c$running), TRUE)), describe(s))
  shot(paste0(tolower(prompt), "-02-closed-running"))
  Sys.sleep(min(5, hold / 4))
  check_closed(sprintf("%s running, later", prompt), id, members, markers)
  chk(sprintf("%s: turn finishes", prompt), waitf(has(done), hold + 40))
  Sys.sleep(3)  # history sync after the turn
  id2 <- run_id(members[[1]])
  chk(sprintf("%s: run id unchanged after the turn", prompt), identical(id2, id), id2 %||% "none")
  id <- id2 %||% id
  check_closed(sprintf("%s finished", prompt), id, members, markers)
  shot(paste0(tolower(prompt), "-03-closed-done"))
  toggle(id); Sys.sleep(0.6)
  check_open(sprintf("%s finished", prompt), id, members, markers)
  toggle(id); Sys.sleep(0.6)
  check_closed(sprintf("%s finished, closed again", prompt), id, members, markers)
}

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
chk("conversation opens", select("Runs") && waitf(has("HISTORY_READY_Runs"), 20))
run_case("RUN_PAIR", 2, c("PAIR_ONE", "PAIR_TWO"), "PAIR_SLOW", "RUN_PAIR_DONE")
run_case("RUN_TRIPLE", 3, c("TRIPLE_ONE", "TRIPLE_TWO", "TRIPLE_SLOW"), "TRIPLE_SLOW", "RUN_TRIPLE_DONE")

chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) {
  cat("DOM tail:", ev("document.body.innerText.slice(-2000)"), "\n")
  peer_log <- file.path(root, "peer-error.log")
  if (file.exists(peer_log)) cat("peer errors:", readLines(peer_log, warn = FALSE), sep = "\n")
  cat(tail(readLines(stderr, warn = FALSE), 30), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("TOOL_RUN_COLLAPSE_DONE\n")

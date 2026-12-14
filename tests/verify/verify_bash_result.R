# 0.5.8.9034 gate: Bash tool results read as command output, live and from history.
# Real installed package + ClaudeAgentSDK + headless Chromium against a local fake
# Claude CLI (tests/verify/fixtures/claude_bash_result.py) in a temporary HOME;
# no provider, no real tool runs, nothing opened in an IDE.
#   Rscript tests/verify/verify_bash_result.R
#   AUI_SHOTS=/tmp/aui-9034-shots Rscript tests/verify/verify_bash_result.R
# Checks (live turn, then the same turn reopened from the transcript):
# stdout and stderr in separate monospace blocks (stderr lighter), "(no output)",
# "exit 2" tag on the failed command, text-block array output, no JSON result
# view on any Bash/Read/Grep card, no "stdout" key text; 0 page exceptions.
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
repo <- normalizePath(".")
root <- normalizePath(tempfile("bash-result-"), mustWork = FALSE); dir.create(root, mode = "0700")
root <- normalizePath(root)
project <- file.path(root, "projects", "demo_app")
dir.create(file.path(project, "R"), recursive = TRUE)
writeLines(c("library(shiny)", "threshold <- 0.5"), file.path(project, "R", "app.R"))
sessions <- c(Live = "61111111-1111-4111-8111-111111111111",
              History = "62222222-2222-4222-8222-222222222222")
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(repo, root, project, port, sessions) {
  config <- file.path(root, "claude-config")
  Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config, AUI_BR_PROJECT = project,
             CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
             SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  options(shinyAssistantUI.claude_idle_start_delay = 0)
  bin <- file.path(root, "bin"); dir.create(bin)
  stopifnot(file.copy(file.path(repo, "tests/verify/fixtures/claude_bash_result.py"), file.path(bin, "claude")))
  Sys.chmod(file.path(bin, "claude"), "0755")
  Sys.setenv(PATH = paste(bin, Sys.getenv("PATH"), sep = .Platform$path.sep))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI); library(ClaudeAgentSDK) })
  message("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=", packageVersion("shinyAssistantUI"),
          " SDK=", packageVersion("ClaudeAgentSDK"))
  dir <- file.path(config, "projects", gsub("[^a-zA-Z0-9]", "-", project))
  dir.create(dir, recursive = TRUE)
  rec <- function(role, content, id, parent) as.character(jsonlite::toJSON(list(
    type = role, uuid = id, parentUuid = parent, sessionId = sessions[["Live"]], cwd = project,
    timestamp = "2026-12-14T00:00:00Z", message = list(role = role, content = content)
  ), auto_unbox = TRUE, null = "null"))
  writeLines(c(rec("user", "HELLO_Live", "live-u", NULL),
               rec("assistant", list(list(type = "text", text = "HISTORY_READY_Live")), "live-a", "live-u")),
             file.path(dir, paste0(sessions[["Live"]], ".jsonl")))
  stopifnot(system2(file.path(bin, "claude"), c("--seed-history", sessions[["History"]])) == 0L)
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
      api$send_sessions(list(sessions = lapply(names(sessions), function(title)
        list(id = sessions[[title]], title = title, project = project))))
    }, once = TRUE)
  }
  runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(repo = repo, root = root, project = project, port = port, sessions = sessions),
supervise = TRUE, stderr = stderr, stdout = file.path(root, "app.out"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit({ cleanup(); unlink(root, recursive = TRUE) }, add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok); cat(sprintf("[%s] %-70s %s\n", if (ok) "PASS" else "FAIL", name, detail))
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
# Expand runs, then cards, until nothing collapsed is left in the messages.
expand_tools <- function() {
  for (i in 1:6) {
    n <- ev("(()=>{let n=0;for(const e of document.querySelectorAll('[aria-expanded=false]')){if(e.closest('[data-slot=aui_inspector]')||e.closest('[data-slot=aui_thread-list]'))continue;if(e.closest('[data-slot=aui_message-slot]')){e.click();n++}}return n})()")
    Sys.sleep(0.4)
    if (!isTRUE(n > 0)) break
  }
}
# Result view of the card whose text contains `marker`.
card_js <- function(marker) sprintf(
  "[...document.querySelectorAll('.aui-shiny-tool')].find(c=>c.innerText.includes(%s))", q(marker))
card <- function(marker) ev(sprintf("(()=>{const c=%s;if(!c)return null;const r=c.querySelector('[data-result-view]');const out=c.querySelector('[data-stream=stdout]');const err=c.querySelector('[data-stream=stderr]');return {view:r?.dataset.resultView??null,stdout:out?.textContent??null,stdoutFont:out?getComputedStyle(out).fontFamily:null,stderr:err?.textContent??null,stderrColor:err?getComputedStyle(err).color:null,stdoutColor:out?getComputedStyle(out).color:null,noOutput:c.querySelector('[data-slot=aui_bash_no_output]')?.textContent??null,tags:[...c.querySelectorAll('[data-slot=aui_bash_tag]')].map(t=>t.textContent),text:c.innerText}})()", card_js(marker)))

check_cards <- function(label) {
  expand_tools()
  split <- card("BASH_SPLIT")
  chk(sprintf("%s: split card renders the bash view", label), identical(split$view, "bash"), split$view %||% "none")
  chk(sprintf("%s: stdout and stderr separate", label),
      identical(split$stdout, "check line 1\ncheck line 2") && identical(split$stderr, "Warning: STDERR_MARK"),
      sprintf("%s | %s", split$stdout %||% "-", split$stderr %||% "-"))
  chk(sprintf("%s: output is monospace", label), grepl("mono", split$stdoutFont %||% "", ignore.case = TRUE), split$stdoutFont %||% "")
  chk(sprintf("%s: stderr is a lighter colour than stdout", label),
      !is.null(split$stderrColor) && !identical(split$stderrColor, split$stdoutColor),
      sprintf("%s vs %s", split$stderrColor %||% "-", split$stdoutColor %||% "-"))
  chk(sprintf("%s: no JSON keys in the card", label), !grepl("\"stdout\"|bashEditDiff|noOutputExpected", split$text %||% ""))
  empty <- card("BASH_EMPTY")
  chk(sprintf("%s: empty command shows (no output)", label), identical(empty$noOutput, "(no output)"),
      empty$noOutput %||% empty$stdout %||% "none")
  failed <- card("BASH_FAIL")
  chk(sprintf("%s: failed command shows exit 2 tag and its output", label),
      "exit 2" %in% unlist(failed$tags) && grepl("cannot access", failed$stdout %||% ""),
      sprintf("tags=%s view=%s text=%s", paste(unlist(failed$tags), collapse = ","), failed$view %||% "-",
              substr(gsub("\n", " | ", failed$text %||% ""), 1, 160)))
  blocks <- card("BASH_BLOCKS")
  chk(sprintf("%s: text-block output", label), identical(blocks$stdout, "BLOCK_OUTPUT"), blocks$stdout %||% "none")
  json <- ev("[...document.querySelectorAll('.aui-shiny-tool')].filter(c=>c.querySelector('[data-result-view=json]')).map(c=>c.dataset.toolName)")
  chk(sprintf("%s: no Bash/Read/Grep card shows a JSON result", label), length(json) == 0L, paste(unlist(json), collapse = ","))
  read <- ev(sprintf("(()=>{const c=[...document.querySelectorAll('.aui-shiny-tool[data-tool-name=Read]')][0];return c?c.innerText:null})()"))
  chk(sprintf("%s: Read result is the numbered text", label), grepl("threshold <- 0.5", read %||% "") && !grepl("\"filePath\"", read %||% ""))
}

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
chk("Live conversation opens", select("Live") && waitf(has("HISTORY_READY_Live"), 20))
send("BASH_TURN")
chk("live turn finishes", waitf(has("BASH_TURN_DONE"), 60))
Sys.sleep(1)
check_cards("live")
shot("01-live")

chk("History conversation opens", select("History") && waitf(has("BASH_TURN_DONE"), 20))
Sys.sleep(1)
check_cards("history")
shot("02-history")

chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) {
  cat("DOM tail:", ev("document.body.innerText.slice(-2500)"), "\n")
  peer_log <- file.path(root, "peer-error.log")
  if (file.exists(peer_log)) cat("peer errors:", readLines(peer_log, warn = FALSE), sep = "\n")
  cat(tail(readLines(stderr, warn = FALSE), 40), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("BASH_RESULT_DONE\n")

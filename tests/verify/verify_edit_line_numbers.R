# 0.5.8.9059 gate: an Edit card whose tool_use_result has `originalFile: null`
# and a `structuredPatch` hunk (as current Claude Code sends it) shows the
# real file line numbers 40..47 from the hunk, live, after the turn's history
# sync and after a reload; the header "+N −M" equals the diff body's count.
# Real installed package + ClaudeAgentSDK + headless Chromium against a local
# fake Claude CLI (tests/verify/fixtures/claude_edit_patch.py) in a temporary
# HOME; no provider, no real tool runs, nothing opened in an IDE.
#   AUI_SHOTS=/tmp/aui-ep-shots Rscript tests/verify/verify_edit_line_numbers.R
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
root <- normalizePath(tempfile("editpatch-"), mustWork = FALSE); dir.create(root, mode = "0700")
root <- normalizePath(root)
project <- file.path(root, "projects", "demo_app")
dir.create(project, recursive = TRUE)
session_id <- "65555555-5555-4555-8555-555555555555"
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(repo, root, project, port, session_id) {
  config <- file.path(root, "claude-config")
  Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config, AUI_EP_PROJECT = project,
             CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
             SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  options(shinyAssistantUI.claude_idle_start_delay = 0)
  bin <- file.path(root, "bin"); dir.create(bin)
  stopifnot(file.copy(file.path(repo, "tests/verify/fixtures/claude_edit_patch.py"), file.path(bin, "claude")))
  Sys.chmod(file.path(bin, "claude"), "0755")
  Sys.setenv(PATH = paste(bin, Sys.getenv("PATH"), sep = .Platform$path.sep))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI); library(ClaudeAgentSDK) })
  message("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=", packageVersion("shinyAssistantUI"),
          " SDK=", packageVersion("ClaudeAgentSDK"))
  # The edit already ran (auto-accept): the file holds the new text, so the
  # old_string is not on disk and only the patch can give line numbers.
  body <- sprintf("v%02d <- %d", seq_len(60), seq_len(60))
  writeLines(body, file.path(project, "demo.R"))
  dir <- file.path(config, "projects", gsub("[^a-zA-Z0-9]", "-", project))
  dir.create(dir, recursive = TRUE)
  rec <- function(role, content, id, parent) as.character(jsonlite::toJSON(list(
    type = role, uuid = id, parentUuid = parent, sessionId = session_id, cwd = project,
    timestamp = "2026-12-16T00:00:00Z", message = list(role = role, content = content)
  ), auto_unbox = TRUE, null = "null"))
  writeLines(c(rec("user", "HELLO_Patch", "ep-u", NULL),
               rec("assistant", list(list(type = "text", text = "HISTORY_READY_Patch")), "ep-a", "ep-u")),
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
      api$send_sessions(list(sessions = list(list(id = session_id, title = "Patch", project = project))))
    }, once = TRUE)
  }
  runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(repo = repo, root = root, project = project, port = port, session_id = session_id),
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
card_js <- "[...document.querySelectorAll('.aui-shiny-tool')].find(c=>(c.querySelector('[data-slot=tool-fallback-trigger]')?.getAttribute('aria-label')??'').includes('Edit'))"
card_state <- function() ev(sprintf("(()=>{const c=%s;if(!c)return null;const t=c.querySelector('[data-slot=tool-fallback-trigger]');
  const d=c.querySelector('[data-arg-view=diff]');
  return {status:t?.dataset.status??null,summary:c.querySelector('[data-slot=tool-fallback-summary]')?.innerText??null,
          source:d?.dataset.diffSource??null,
          numbers:[...(d?.querySelectorAll('[data-slot=diff-viewer-line-number]')??[])].map(n=>n.textContent.trim()),
          adds:d?.querySelectorAll('[data-slot=diff-viewer-line][data-type=add]').length??null,
          dels:d?.querySelectorAll('[data-slot=diff-viewer-line][data-type=del]').length??null,
          stats:d?.querySelector('[data-slot=diff-viewer-stats]')?.innerText??null}})()", card_js))
open_card <- function() {
  ev(sprintf("(()=>{const c=%s;if(!c)return false;if(c.querySelector('[data-arg-view=diff]'))return true;c.querySelector('[data-slot=tool-fallback-trigger]').click();return true})()", card_js))
  waitf(sprintf("!!(%s)?.querySelector('[data-arg-view=diff] [data-slot=diff-viewer-line]')", card_js), 10)
}
check <- function(label) {
  chk(sprintf("%s: Edit card present and opens to its diff", label), open_card())
  s <- card_state()
  if (is.null(s)) return(invisible())
  chk(sprintf("%s: not running", label), !identical(s$status %||% "running", "running"), s$status %||% "-")
  chk(sprintf("%s: diff built from the patch", label), identical(s$source, "patch"), s$source %||% "-")
  nums <- unlist(s$numbers)
  chk(sprintf("%s: real line numbers 40..47", label), identical(nums, as.character(40:47)),
      paste(nums, collapse = ","))
  chk(sprintf("%s: body +2 -0", label), identical(c(s$adds, s$dels), c(2L, 0L)),
      sprintf("adds=%s dels=%s", s$adds %||% "-", s$dels %||% "-"))
  chk(sprintf("%s: header summary equals body", label),
      identical(gsub("\\s", "", s$summary %||% ""), "+2\u22120"), s$summary %||% "-")
  chk(sprintf("%s: diff file header stats equal body", label),
      identical(gsub("\\s", "", s$stats %||% ""), "+2-0"), s$stats %||% "-")
}

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
chk("conversation opens", select("Patch") && waitf(has("HISTORY_READY_Patch"), 20))
send("EDITPATCH")
chk("live: Edit card gets its result",
    waitf(sprintf("(()=>{const c=%s;const t=c?.querySelector('[data-slot=tool-fallback-trigger]');return !!t&&t.dataset.status!=='running'})()", card_js), 20))
Sys.sleep(0.5)
check("live")
Sys.sleep(0.8); shot("00-live")
chk("turn finishes", waitf(has("EDITPATCH_DONE"), 40))
Sys.sleep(3)  # history sync after the turn
check("after the turn")
Sys.sleep(0.8); shot("01-after-turn")

b$Page$reload(); b$Page$loadEventFired()
chk("page reopens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
chk("conversation reopens", select("Patch") && waitf(has("EDITPATCH_DONE"), 20))
Sys.sleep(1)
check("after reload (history)")
Sys.sleep(0.8); shot("02-after-reload")

chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) {
  cat("DOM tail:", ev("document.body.innerText.slice(-2000)"), "\n")
  peer_log <- file.path(root, "peer-error.log")
  if (file.exists(peer_log)) cat("peer errors:", readLines(peer_log, warn = FALSE), sep = "\n")
  cat(tail(readLines(stderr, warn = FALSE), 30), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("EDIT_LINE_NUMBERS_DONE\n")

# Gate: a background sub-agent's permission request reaches the page.
# Real installed package + ClaudeAgentSDK + headless Chromium against a local
# fake Claude CLI (tests/verify/fixtures/claude_bg_subagent_approval.py) that
# replays the frame order of a real CLI 2.1.346 run: the main turn launches an
# Agent with run_in_background and ends; afterwards the sub-agent's
# can_use_tool request arrives (agent_id = task id). Temporary HOME, no
# provider, nothing executed.
#   Rscript tests/verify/verify_bg_subagent_approval.R
#   AUI_SHOTS=/tmp/aui-bga-shots Rscript tests/verify/verify_bg_subagent_approval.R
# Checks: the approval card is shown and visible without extra clicks, Approve
# sends allow to the CLI, the sub-agent's task ends, 0 page exceptions.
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
root <- normalizePath(tempfile("bg-approval-"), mustWork = FALSE); dir.create(root, mode = "0700")
root <- normalizePath(root)
project <- file.path(root, "projects", "demo"); dir.create(project, recursive = TRUE)
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(repo, root, project, port) {
  config <- file.path(root, "claude-config")
  Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config, CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
             SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"),
             AUI_BGA_DELAY = Sys.getenv("AUI_BGA_DELAY", "2"))
  options(shinyAssistantUI.claude_idle_start_delay = 0)
  bin <- file.path(root, "bin"); dir.create(bin)
  stopifnot(file.copy(file.path(repo, "tests/verify/fixtures/claude_bg_subagent_approval.py"), file.path(bin, "claude")))
  Sys.chmod(file.path(bin, "claude"), "0755")
  Sys.setenv(PATH = paste(bin, Sys.getenv("PATH"), sep = .Platform$path.sep))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI); library(ClaudeAgentSDK) })
  message("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=", packageVersion("shinyAssistantUI"))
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
    assistantUIServer("chat", handler, persistence = "server", show_thread_list = TRUE,
                      working_dir = project)
  }
  runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(repo = repo, root = root, project = project, port = port),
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
b <- ChromoteSession$new(width = 1440, height = 960)
errs <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, m$exceptionDetails$text %||% "exception"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
q <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
has <- function(text) sprintf("document.body.innerText.includes(%s)", q(text))
shot <- function(name) if (nzchar(shots)) writeBin(base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
send <- function(text) {
  ev("document.querySelector('[contenteditable=true]').focus(); true"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
decisions <- function() {
  f <- file.path(root, "decisions.jsonl")
  if (!file.exists(f)) return(list())
  lapply(readLines(f, warn = FALSE), fromJSON, simplifyVector = FALSE)
}
# The Approve button of the pending card, visible = rendered with a size and not
# inside a hidden/collapsed ancestor (the user can see it without clicking).
approve_js <- "[...document.querySelectorAll('button')].find(b=>/^\\s*Approve\\s*$/.test(b.innerText))"
visible_js <- sprintf("(()=>{const b=%s;if(!b)return false;const r=b.getBoundingClientRect();if(!(r.width>0&&r.height>0))return false;for(let e=b;e;e=e.parentElement){const s=getComputedStyle(e);if(s.display==='none'||s.visibility==='hidden')return false}return true})()", approve_js)
where_js <- sprintf("(()=>{const b=%s;if(!b)return 'no Approve button in DOM';const r=b.getBoundingClientRect();const p=[];for(let e=b;e&&p.length<8;e=e.parentElement){if(e.dataset&&e.dataset.slot)p.push(e.dataset.slot)}return JSON.stringify({w:r.width,h:r.height,slots:p})})()", approve_js)

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
send("BG_APPROVAL")
chk("main turn ends after launching the background agent", waitf(has("LAUNCHED"), 30) &&
      waitf("!document.querySelector('.aui-composer-cancel:not([disabled])')", 15))
chk("the CLI sent the sub-agent's can_use_tool request",
    waitf("true", 0.1) && {
      t <- Sys.time() + 20
      while (Sys.time() < t && !any(vapply(decisions(), function(d) identical(d$kind, "request_sent"), logical(1)))) Sys.sleep(0.2)
      any(vapply(decisions(), function(d) identical(d$kind, "request_sent"), logical(1)))
    })
in_dom <- waitf(sprintf("!!%s", approve_js), 20)
chk("approval card is in the page", in_dom, ev(where_js) %||% "")
chk("approval card is visible without extra clicks", waitf(visible_js, 5), ev(where_js) %||% "")
shot("01-bg-approval")
if (!in_dom) cat("DOM tail:", ev("document.body.innerText.slice(-2500)"), "\n")
clicked <- isTRUE(ev(sprintf("(()=>{const b=%s;if(!b)return false;b.scrollIntoView({block:'center'});b.click();return true})()", approve_js)))
chk("Approve clicked", clicked)
t <- Sys.time() + 20
while (Sys.time() < t && !any(vapply(decisions(), function(d) identical(d$kind, "decision"), logical(1)))) Sys.sleep(0.2)
got <- Filter(function(d) identical(d$kind, "decision"), decisions())
chk("CLI received allow", length(got) == 1L && identical(got[[1]]$behavior, "allow"),
    if (length(got)) got[[1]]$behavior %||% "?" else "no decision")
# The follow-up main turn is read from the transcript (the peer writes none), so
# check the sub-agent's own end instead: its task leaves the running list.
chk("sub-agent finishes after approval",
    waitf("!document.body.innerText.includes('agent running')&&!document.body.innerText.includes('waiting for approval')", 30))
shot("02-after-approval")
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) {
  peer_log <- file.path(root, "peer-error.log")
  if (file.exists(peer_log)) cat("peer errors:", readLines(peer_log, warn = FALSE), sep = "\n")
  cat(tail(readLines(stderr, warn = FALSE), 40), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("BG_APPROVAL_DONE\n")

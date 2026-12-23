# Gate (0.5.9.9008): the approval dock above the composer.
# Real installed package + ClaudeAgentSDK + headless Chromium against a local
# fake Claude CLI (tests/verify/fixtures/claude_approval_dock.py): the main turn
# launches three background agents and ends; all three ask for permission at
# once, and the main conversation writes a transcript line between the requests,
# so a history snapshot reaches the page after every answer. Temporary HOME, no
# provider, nothing executed.
#   AUI_VERIFY_LIB=<temp lib> Rscript tests/verify/verify_approval_dock.R
#   AUI_SHOTS=/tmp/aui-dock-shots Rscript tests/verify/verify_approval_dock.R
# Checks: the dock shows "1 / 3" with the agent's name; the list keeps a one-line
# row per waiting request; Approve sends allow and the dock shows "2 / 3"; after
# the snapshot that follows, the answered card is still in the list at the same
# height and no list row disappeared; all three answered; 0 page exceptions.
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
lib <- Sys.getenv("AUI_VERIFY_LIB", "")
root <- normalizePath(tempfile("approval-dock-"), mustWork = FALSE); dir.create(root, mode = "0700")
root <- normalizePath(root)
project <- file.path(root, "projects", "demo"); dir.create(project, recursive = TRUE)
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(repo, root, project, port, lib) {
  if (nzchar(lib)) .libPaths(c(lib, .libPaths()))
  config <- file.path(root, "claude-config")
  Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config, CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
             SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"),
             AUI_DOCK_DELAY = "2", AUI_DOCK_HOLD = "20")
  options(shinyAssistantUI.claude_idle_start_delay = 0)
  bin <- file.path(root, "bin"); dir.create(bin)
  stopifnot(file.copy(file.path(repo, "tests/verify/fixtures/claude_approval_dock.py"), file.path(bin, "claude")))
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
}, args = list(repo = repo, root = root, project = project, port = port, lib = lib),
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
decisions <- function(kind) {
  f <- file.path(root, "decisions.jsonl")
  if (!file.exists(f)) return(list())
  Filter(function(d) identical(d$kind, kind), lapply(readLines(f, warn = FALSE), fromJSON, simplifyVector = FALSE))
}
wait_decisions <- function(n, secs = 20) {
  t <- Sys.time() + secs
  while (Sys.time() < t && length(decisions("decision")) < n) Sys.sleep(0.2)
  length(decisions("decision"))
}
count_js <- "(document.querySelector('[data-slot=aui_approval_dock] [data-approval-count]')?.textContent ?? '')"
agent_js <- "(document.querySelector('[data-slot=aui_approval_dock] [data-approval-agent]')?.textContent ?? '')"
# Every tool card in the message list: message id -> the card's rendered height
# (0 = hidden). The card, not its row: a turn's last row also holds the footer.
rows_js <- "JSON.stringify(Object.fromEntries([...document.querySelectorAll('[data-slot=aui_message-group] [data-message-id]')].filter(r=>r.querySelector('.aui-shiny-tool')).map(r=>[r.dataset.messageId, Math.round(r.querySelector('.aui-shiny-tool').getBoundingClientRect().height)])))"
# Every dock header the page showed, in order (diagnostics on failure).
dock_log_js <- "(()=>{window.__dockLog=[];let last='';new MutationObserver(()=>{const d=document.querySelector('[data-slot=aui_approval_dock] [data-slot=aui_approval_dock_header]');const t=d?d.textContent:'(none)';if(t!==last){last=t;window.__dockLog.push(t)}}).observe(document.body,{subtree:true,childList:true,characterData:true});return true})()"
rows <- function() fromJSON(ev(rows_js) %||% "{}", simplifyVector = FALSE)
approve_in_dock <- "(()=>{const b=[...document.querySelectorAll('[data-slot=aui_approval_dock] button')].find(b=>/^\\s*Approve\\s*$/.test(b.innerText));if(!b)return false;b.click();return true})()"

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
ev(dock_log_js)
send("DOCK_APPROVAL")
chk("main turn ends after launching three background agents", waitf(has("LAUNCHED"), 30) &&
      waitf("!document.querySelector('.aui-composer-cancel:not([disabled])')", 15))
t <- Sys.time() + 20
while (Sys.time() < t && length(decisions("request_sent")) < 3L) Sys.sleep(0.2)
chk("the CLI sent three permission requests", length(decisions("request_sent")) == 3L)
chk("the dock shows 1 / 3", waitf(sprintf("%s === '1 / 3'", count_js), 20), ev(count_js) %||% "")
chk("the dock names the first agent", identical(ev(agent_js), "Review the tests"), ev(agent_js) %||% "")
chk("the list keeps a one-line row for the waiting request",
    waitf("!!document.querySelector('[data-slot=aui_message-group] [data-approval-docked]')", 5))
chk("the list row has no approval buttons",
    isTRUE(ev("![...document.querySelectorAll('[data-slot=aui_message-group] .aui-shiny-approval')].length")))
chk("the composer keeps focus while the dock shows a request",
    isTRUE(ev("(()=>{const e=document.querySelector('[contenteditable=true]');e.focus();return document.activeElement===e})()")))
shot("01-dock-1-of-3")
before <- rows()

chk("Approve clicked in the dock (1)", isTRUE(ev(approve_in_dock)))
chk("CLI received allow (1)", wait_decisions(1L) == 1L &&
      identical(decisions("decision")[[1]]$behavior, "allow"))
chk("the dock shows 2 / 3", waitf(sprintf("%s === '2 / 3'", count_js), 20), ev(count_js) %||% "")
chk("the dock names the second agent", identical(ev(agent_js), "Update the docs"), ev(agent_js) %||% "")
chk("the snapshot after the answer reached the page", waitf(has("TICK1"), 30))
Sys.sleep(1)
after <- rows()
missing <- setdiff(names(before), names(after))
chk("no list row disappeared after the snapshot", !length(missing), paste(missing, collapse = ","))
changed <- Filter(function(id) !is.null(after[[id]]) && abs(after[[id]] - before[[id]]) > 2, names(before))
chk("existing list rows keep their height", !length(changed),
    paste(vapply(changed, function(id) sprintf("%s:%s->%s", id, before[[id]], after[[id]]), ""), collapse = ","))
chk("the answered background card stays in the list",
    isTRUE(ev("[...document.querySelectorAll('[data-slot=aui_message-group] .aui-shiny-tool')].some(c=>c.querySelector('[data-approval-result=approved]'))")))
shot("02-dock-2-of-3")

chk("Approve clicked in the dock (2)", isTRUE(ev(approve_in_dock)))
chk("the dock shows 3 / 3", waitf(sprintf("%s === '3 / 3'", count_js), 20), ev(count_js) %||% "")
chk("Approve clicked in the dock (3)", isTRUE(ev(approve_in_dock)))
chk("CLI received allow for all three", wait_decisions(3L) == 3L &&
      all(vapply(decisions("decision"), function(d) identical(d$behavior, "allow"), logical(1))))
chk("the dock closes", waitf("!document.querySelector('[data-slot=aui_approval_dock]')", 15))
chk("the snapshot after the last answer reached the page", waitf(has("TICK3"), 30))
Sys.sleep(1)
final <- rows()
missing <- setdiff(names(before), names(final))
chk("all answered cards are still in the list", !length(missing), paste(missing, collapse = ","))
shot("03-dock-done")
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) {
  cat("dock headers:", ev("JSON.stringify(window.__dockLog)") %||% "", "\n")
  peer_log <- file.path(root, "peer-error.log")
  if (file.exists(peer_log)) cat("peer errors:", readLines(peer_log, warn = FALSE), sep = "\n")
  cat(tail(readLines(stderr, warn = FALSE), 40), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("APPROVAL_DOCK_DONE\n")

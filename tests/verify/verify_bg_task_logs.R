# Gate (LOCAL-018): live logs of background shells and agents in the activity
# popover and the inspector's Activity tab.
# Real installed package + ClaudeAgentSDK + headless Chromium against a local
# fake Claude CLI (tests/verify/fixtures/claude_bg_task_logs.py) that replays
# the frame order of a real CLI 2.1.346 run: one turn starts a background Bash
# (output file named in tool_use_result) and a background Agent (tool calls
# arrive with parent_tool_use_id). Temporary HOME, no provider, nothing executed.
#   Rscript tests/verify/verify_bg_task_logs.R
#   AUI_SHOTS=/tmp/aui-tl-shots Rscript tests/verify/verify_bg_task_logs.R
# Checks: a shell row shows its output and it grows while open; ANSI codes are
# stripped; closing the row stops the requests; an agent row shows its tool
# calls with ok / failed and its text; the drawer shows the same; the finished
# shell shows its final line; forged requests (agent transcript symlink,
# unknown task, a page-supplied path) read nothing; 0 page exceptions.
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x) || !length(x) || is.na(x[1])) y else x
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
repo <- normalizePath(".")
root <- normalizePath(tempfile("bg-task-logs-"), mustWork = FALSE); dir.create(root, mode = "0700")
root <- normalizePath(root)
project <- file.path(root, "projects", "demo"); dir.create(project, recursive = TRUE)
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(repo, root, project, port) {
  config <- file.path(root, "claude-config")
  Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config, CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
             SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"),
             AUI_TL_STEP = Sys.getenv("AUI_TL_STEP", "1.5"))
  options(shinyAssistantUI.claude_idle_start_delay = 0)
  bin <- file.path(root, "bin"); dir.create(bin)
  stopifnot(file.copy(file.path(repo, "tests/verify/fixtures/claude_bg_task_logs.py"), file.path(bin, "claude")))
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
panel <- "document.querySelector('[data-slot=aui_background_panel]')"
drawer <- "document.querySelector('[data-slot=aui_inspector]')"
in_panel <- function(sel) sprintf("%s?.querySelector(%s)", panel, q(sel))
shell_text <- function(scope = panel) ev(sprintf("%s?.querySelector('[data-slot=aui_task_shell_output]')?.textContent ?? ''", scope)) %||% ""
shell_lines <- function(scope = panel) length(regmatches(shell_text(scope), gregexpr("shell-line-\\d+", shell_text(scope)))[[1]])
requests <- function() ev("window.__auiTaskOutputRequests.length") %||% -1

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
# Count the page's task-output requests (they stay page-driven).
ev("(()=>{window.__auiTaskOutputRequests=[];const s=Shiny.setInputValue.bind(Shiny);Shiny.setInputValue=(id,v,o)=>{if(/_task_output$/.test(id))window.__auiTaskOutputRequests.push({t:Date.now(),v});return s(id,v,o)};return true})()")
send("TASK_LOGS")
chk("main turn ends after launching both tasks", waitf(has("LAUNCHED"), 30))
chk("activity bar shows both tasks", waitf("(document.querySelector('[data-slot=aui_background_activity]')?.innerText||'').includes('1 agent')", 15))
ev("document.querySelector('[data-slot=aui_background_activity]').click()")
chk("popover opens", waitf(sprintf("!!%s", panel), 5))
chk("the agent row is labelled agent, the shell row shell",
    waitf(sprintf("(()=>{const a=%s?.querySelector('[data-slot=aui_task_card][data-task-id=a576ed8760ccfbe22]')?.innerText||'';const s=%s?.querySelector('[data-slot=aui_task_card][data-task-id=bsvjfvwcn]')?.innerText||'';return /\\bagent · running/.test(a)&&/\\bshell · running/.test(s)})()", panel, panel), 5),
    ev(sprintf("[...(%s?.querySelectorAll('[data-slot=aui_task_card]')||[])].map(e=>e.innerText.replace(/\\n/g,' / ')).join(' ## ')", panel)) %||% "")
chk("no requests before a row is opened", identical(requests(), 0L), as.character(requests()))

# ── shell ────────────────────────────────────────────────────────────────────
chk("shell row has an expand button", waitf(sprintf("!!%s", in_panel("[data-slot=aui_task_expand][data-task-id=bsvjfvwcn]")), 5))
ev(sprintf("%s.click()", in_panel("[data-slot=aui_task_expand][data-task-id=bsvjfvwcn]")))
chk("shell output appears", waitf(sprintf("(%s?.textContent||'').includes('shell-line-1')", in_panel("[data-slot=aui_task_shell_output]")), 10),
    shell_text())
first_count <- shell_lines()
chk("ANSI colour codes are stripped", !grepl("\033|\\[32m", shell_text()))
chk("output grows while the row stays open",
    waitf(sprintf("((%s?.textContent||'').match(/shell-line-\\d+/g)||[]).length > %d", in_panel("[data-slot=aui_task_shell_output]"), first_count), 10),
    sprintf("%d -> %d lines", first_count, shell_lines()))
shot("01-shell-output")
waitf("window.__auiTaskOutputRequests.length >= 3", 10)
rate <- ev("(()=>{const r=window.__auiTaskOutputRequests;if(r.length<3)return 0;const d=(r[r.length-1].t-r[0].t)/(r.length-1);return d})()") %||% 0
chk("requests about every 1.5 s, not faster", rate >= 1200, sprintf("%.0f ms average gap", rate))
chk("requests carry only thread, task and the known size",
    isTRUE(ev("window.__auiTaskOutputRequests.every(r=>Object.keys(r.v).every(k=>['version','requestId','threadId','taskId','knownSize','knownMtime'].includes(k)))")))
ev(sprintf("%s.click()", in_panel("[data-slot=aui_task_expand][data-task-id=bsvjfvwcn]")))
n_closed <- requests(); Sys.sleep(4)
chk("closing the row stops the requests", requests() - n_closed <= 1L, sprintf("%d more", requests() - n_closed))

# ── agent ────────────────────────────────────────────────────────────────────
agent_toggle <- in_panel("[data-slot=aui_task_expand][data-task-id=a576ed8760ccfbe22]")
chk("agent row has an expand button", waitf(sprintf("!!%s", agent_toggle), 5))
ev(sprintf("%s.click()", agent_toggle))
entries_js <- sprintf("[...(%s?.querySelectorAll('[data-slot=aui_task_log_entry]')||[])]", panel)
ok <- waitf(sprintf("%s.some(e=>e.dataset.entryStatus==='ok'&&e.textContent.includes('echo agent-probe'))", entries_js), 20)
chk("agent log lists echo agent-probe as ok", ok,
    ev(sprintf("%s.map(e=>e.dataset.entryStatus+':'+e.textContent).join(' | ')", entries_js)) %||% "")
if (!ok) cat("AGENT ROWS:", ev(sprintf("[...(%s?.querySelectorAll('[data-task-id=a576ed8760ccfbe22]')||[])].map(e=>e.dataset.slot+'|'+e.dataset.taskOpen+'|'+e.innerText.replace(/\\n/g,' / ')).join(' ## ')", panel)) %||% "", "\n")
chk("agent log marks the failed ls with its error",
    waitf(sprintf("%s.some(e=>e.dataset.entryStatus==='failed'&&e.textContent.includes('ls /nonexistent_dir_x')&&e.textContent.includes('No such file'))", entries_js), 20))
chk("agent log shows the sub-agent's text", waitf(sprintf("%s.some(e=>e.dataset.entryType==='text'&&e.textContent.includes('SUBAGENT_DONE'))", entries_js), 20))
# The popover sits inside the thread viewport; only the messages count.
chk("sub-agent tool calls never enter the chat",
    isTRUE(ev("![...document.querySelectorAll('[data-slot=aui_thread-viewport] *')].some(x=>x.children.length===0&&x.textContent.includes('echo agent-probe')&&!x.closest('[data-slot=aui_background_panel],[data-slot=aui_inspector]'))")))
shot("02-agent-log")

# ── drawer ───────────────────────────────────────────────────────────────────
ev("document.querySelector('[data-slot=aui_background_open_panel]')?.click()")
chk("drawer opens the Activity tab", waitf(sprintf("!!%s?.querySelector('[data-slot=aui_activity_tab]')", drawer), 10))
drawer_toggle <- sprintf("%s?.querySelector('[data-slot=aui_task_expand][data-task-id=a576ed8760ccfbe22]')", drawer)
if (isTRUE(ev(sprintf("!!%s", drawer_toggle)))) ev(sprintf("%s.click()", drawer_toggle))
chk("drawer shows the agent log too",
    waitf(sprintf("[...(%s?.querySelectorAll('[data-slot=aui_task_log_entry]')||[])].some(e=>e.textContent.includes('echo agent-probe'))", drawer), 10))

# ── finished shell ───────────────────────────────────────────────────────────
chk("shell finishes", waitf(sprintf("!!%s?.querySelector('[data-slot=aui_task_recent][data-task-id=bsvjfvwcn]')", drawer), 30))
recent_toggle <- sprintf("%s?.querySelector('[data-slot=aui_task_recent][data-task-id=bsvjfvwcn] [data-slot=aui_task_expand]')", drawer)
ev(sprintf("%s.click()", recent_toggle))
chk("finished shell shows its full output and exit line",
    waitf(sprintf("(()=>{const t=%s?.querySelector('[data-slot=aui_task_recent][data-task-id=bsvjfvwcn] [data-slot=aui_task_shell_output]')?.textContent||'';return t.includes('shell-line-8')&&t.includes('[exited with code 0]')})()", drawer), 10))
n_done <- requests(); Sys.sleep(4)
chk("a finished shell is read once", requests() - n_done <= 0L, sprintf("%d more", requests() - n_done))
shot("03-finished")

# ── forged requests ──────────────────────────────────────────────────────────
ev("(()=>{window.__auiForged={};Shiny.addCustomMessageHandler('chat_input:task-output',d=>{window.__auiForged[d.requestId]=d});return true})()")
thread_id <- ev("window.__auiTaskOutputRequests[0].v.threadId")
forge <- function(id, task, extra = list()) {
  ev(sprintf("Shiny.setInputValue('chat_input_task_output', %s, {priority:'event'})",
             q(c(list(version = 1L, requestId = id, threadId = thread_id, taskId = task), extra))))
}
forge("forged-agent", "a576ed8760ccfbe22")
forge("forged-unknown", "nosuchtask")
forge("forged-path", "nosuchtask2", list(path = file.path(root, "app.err")))
forge("forged-other-thread", "bsvjfvwcn")
ev("Shiny.setInputValue('chat_input_task_output', {version:1, requestId:'forged-thread', threadId:'other-thread', taskId:'bsvjfvwcn'}, {priority:'event'})")
chk("forged replies arrive", waitf("['forged-agent','forged-unknown','forged-path','forged-thread'].every(k=>window.__auiForged[k])", 10))
forged <- ev("JSON.stringify(window.__auiForged)") %||% "{}"
got <- fromJSON(forged, simplifyVector = FALSE)
chk("the agent transcript symlink is not read", identical(got[["forged-agent"]]$error, "not_a_file") && is.null(got[["forged-agent"]]$text),
    got[["forged-agent"]]$error %||% "?")
chk("an unknown task reads nothing", identical(got[["forged-unknown"]]$error, "unknown_task"))
chk("a page-supplied path is ignored", identical(got[["forged-path"]]$error, "unknown_task") && is.null(got[["forged-path"]]$text))
chk("another thread's id reads nothing", identical(got[["forged-thread"]]$error, "unknown_task"))
chk("the same thread still reads the shell", isTRUE(got[["forged-other-thread"]]$ok))
chk("no transcript content reached the page", !grepl("TRANSCRIPT_SECRET_MARKER", forged, fixed = TRUE) &&
      isTRUE(ev("!document.body.innerText.includes('TRANSCRIPT_SECRET_MARKER')")))

chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) {
  peer_log <- file.path(root, "peer-error.log")
  if (file.exists(peer_log)) cat("peer errors:", readLines(peer_log, warn = FALSE), sep = "\n")
  cat(tail(readLines(stderr, warn = FALSE), 40), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("BG_TASK_LOGS_DONE\n")

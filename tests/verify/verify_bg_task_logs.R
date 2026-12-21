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
# shell shows its final line; 0.5.8.9017: one-line popover rows (a multi-line
# heredoc command shows its first line), at most 3 shells per agent and
# "+N more", Recently finished folded and capped at 5, the popover under 60 % of
# the window, the drawer shows the full command; forged requests (agent transcript symlink,
# unknown task, a page-supplied path) read nothing; 0 page exceptions.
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
    waitf(sprintf("(()=>{const a=%s?.querySelector('[data-slot=aui_task_card][data-task-id=a576ed8760ccfbe22]')?.innerText||'';const s=%s?.querySelector('[data-slot=aui_task_card][data-task-id=bsvjfvwcn]');return /\\bagent · running/.test(a)&&!!s&&s.dataset.taskCompact==='true'&&!!s.querySelector('[data-slot=aui_task_title]')&&/^running · \\d/.test(s.querySelector('[data-slot=aui_task_status]')?.innerText||'')})()", panel, panel), 5),
    ev(sprintf("[...(%s?.querySelectorAll('[data-slot=aui_task_card]')||[])].map(e=>e.innerText.replace(/\\n/g,' / ')).join(' ## ')", panel)) %||% "")
chk("no requests before a row is opened", identical(requests(), 0L), as.character(requests()))

# ── compact popover (0.5.8.9017) ─────────────────────────────────────────────
# Lines of each closed popover row: compact rows must be 1, the agent row 2–3.
row_lines_js <- sprintf(paste0("[...(%s?.querySelectorAll('[data-slot=aui_task_card],[data-slot=aui_task_recent],[data-slot=aui_task_children_more_row],[data-slot=aui_task_recent_toggle]')||[])]",
  ".filter(r=>r.dataset.taskOpen!=='true').map(r=>{const parts=r.dataset.taskCompact==='true'?[r.querySelector('[data-slot=aui_task_line]')]:",
  "r.dataset.slot==='aui_task_card'?[...r.querySelectorAll('[data-slot=aui_task_title],[data-slot=aui_task_status],[data-slot=aui_task_latest]')]:[r];",
  "let n=0;for(const p of parts){if(!p)continue;const t=p.querySelector('[data-slot=aui_task_title]')||p;const lh=parseFloat(getComputedStyle(t).lineHeight)||16;",
  "const cs=getComputedStyle(p);n+=Math.max(1,Math.round((p.getBoundingClientRect().height-parseFloat(cs.paddingTop)-parseFloat(cs.paddingBottom))/lh))}",
  "return {id:r.dataset.taskId||r.dataset.slot,slot:r.dataset.slot,compact:r.dataset.taskCompact==='true',lines:n}})"), panel)
rows_ok <- function(rl) length(rl) > 0 && all(vapply(rl, function(x) {
  if (identical(x$slot, "aui_task_card") && !isTRUE(x$compact)) x$lines >= 2 && x$lines <= 3 else x$lines == 1
}, logical(1)))
rows_detail <- function(rl) paste(vapply(rl, function(x) sprintf("%s=%d", x$id, as.integer(x$lines)), ""), collapse = ",")
height_ok <- function() ev(sprintf("(()=>{const p=%s;return !!p&&p.getBoundingClientRect().height<=innerHeight*0.6})()", panel))
child_sel <- "[data-slot=aui_task_card][data-task-depth='1']"
chk("agent lists 3 of its 5 shells and +2 more",
    waitf(sprintf("(%s?.querySelectorAll(%s).length===3)&&(%s?.querySelector('[data-slot=aui_task_children_more]')?.textContent==='+2 more')", panel, q(child_sel), panel), 10),
    ev(sprintf("%s?.querySelectorAll(%s).length", panel, q(child_sel))) %||% "")
heredoc_title <- ev(sprintf("(()=>{const t=%s?.querySelector('[data-task-id=bchild1] [data-slot=aui_task_title]');return t?[t.textContent,t.getAttribute('title')]:null})()", panel))
chk("a heredoc shell shows its first line, the whole command in its tooltip",
    identical(heredoc_title[[1]], "python3 - <<'EOF' \u2026") && grepl("print(json.dumps", heredoc_title[[2]] %||% "", fixed = TRUE),
    paste(unlist(heredoc_title), collapse = " | "))
chk("child rows carry status, time and a Stop icon on one line",
    isTRUE(ev(sprintf("[...%s.querySelectorAll(%s)].every(r=>{const l=r.querySelector('[data-slot=aui_task_line]');return l&&l.querySelector('[data-slot=aui_task_status]')&&l.querySelector('[data-slot=aui_task_stop] svg')})", panel, q(child_sel)))))
pw0 <- 0
fit_popover0 <- function(target = 430) {
  w <- 520
  for (i in 1:4) {
    b$Emulation$setDeviceMetricsOverride(width = w, height = 900, deviceScaleFactor = 1, mobile = FALSE); Sys.sleep(0.6)
    pw <- ev(sprintf("Math.round(%s?.getBoundingClientRect().width||0)", panel)) %||% 0
    if (!pw || abs(pw - target) <= 12) break
    w <- max(380, w + (target - pw))
  }
  ev(sprintf("Math.round(%s?.getBoundingClientRect().width||0)", panel)) %||% 0
}
pw0 <- fit_popover0()
rl <- ev(row_lines_js)
chk("430 px popover: every row is one line, the agent row 2-3", rows_ok(rl), sprintf("%d px; %s", pw0, rows_detail(rl)))
chk("430 px popover stays under 60 % of the window", isTRUE(height_ok()),
    sprintf("%s / %s px", ev(sprintf("Math.round(%s.getBoundingClientRect().height)", panel)), ev("innerHeight")))
chk("no command text past its first line in the popover",
    isTRUE(ev(sprintf("!(%s.innerText.includes('import json')||%s.innerText.includes('print(json'))", panel, panel))))
shot("00-popover-compact-430")
b$Emulation$setDeviceMetricsOverride(width = 1440, height = 960, deviceScaleFactor = 1, mobile = FALSE); Sys.sleep(0.6)
chk("no requests from the compact rows", identical(requests(), 0L), as.character(requests()))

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
# The popover sits inside the thread viewport; only the messages count.
chk("sub-agent tool calls never enter the chat",
    isTRUE(ev("![...document.querySelectorAll('[data-slot=aui_thread-viewport] *')].some(x=>x.children.length===0&&x.textContent.includes('echo agent-probe')&&!x.closest('[data-slot=aui_background_panel],[data-slot=aui_inspector]'))")))
shot("02-agent-log")

# ── popover layout (LOCAL-019) ──────────────────────────────────────────────
# Resize so the popover is about as wide as in the report (~430 px).
fit_popover <- function(target = 430) {
  w <- 520
  for (i in 1:4) {
    b$Emulation$setDeviceMetricsOverride(width = w, height = 900, deviceScaleFactor = 1, mobile = FALSE); Sys.sleep(0.6)
    pw <- ev(sprintf("Math.round(%s?.getBoundingClientRect().width||0)", panel)) %||% 0
    if (!pw || abs(pw - target) <= 12) break
    w <- max(380, w + (target - pw))
  }
  ev(sprintf("Math.round(%s?.getBoundingClientRect().width||0)", panel)) %||% 0
}
chk("agent log shows the sub-agent's text after more than 5 calls",
    waitf(sprintf("%s.some(e=>e.dataset.entryType==='text'&&e.textContent.includes('SUBAGENT_DONE'))", entries_js), 40))
pw <- fit_popover()
chk("popover is about 430 px wide", abs(pw - 430) <= 40, sprintf("%d px", pw))
agent_scope <- sprintf("(%s?.querySelector('[data-slot=aui_task_log][data-task-id=a576ed8760ccfbe22]'))", panel)
chk("popover has no inner scroll container (only its list scrolls)",
    isTRUE(ev(sprintf("(()=>{const list=%s.querySelector('[data-slot=aui_background_panel_list]');return [...list.querySelectorAll('*')].every(e=>{const o=getComputedStyle(e).overflowY;return !(o==='auto'||o==='scroll')})})()", panel))))
n_pop <- ev(sprintf("%s?.querySelectorAll('[data-slot=aui_task_log_entry]').length ?? -1", agent_scope)) %||% -1
chk("popover shows at most 5 log entries", n_pop >= 1 && n_pop <= 5, sprintf("%d entries", n_pop))
chk("the newest entry is last", isTRUE(ev(sprintf("(()=>{const e=[...%s.querySelectorAll('[data-slot=aui_task_log_entry]')];return e[e.length-1].textContent.includes('SUBAGENT_DONE')&&e[e.length-2].textContent.includes('long probe command')})()", agent_scope))))
chk("popover offers Open in panel under the log",
    isTRUE(ev(sprintf("!!%s?.querySelector('[data-slot=aui_task_open_panel][data-task-id=a576ed8760ccfbe22]')", panel))))
# Each entry: no single-line ellipsis, at most 2 lines; the long ones wrap.
entry_lines <- function(scope) ev(sprintf("[...%s.querySelectorAll('[data-slot=aui_task_log_entry][data-entry-type=tool]')].map(e=>{const t=e.querySelector('.aui-task-log-entry')||e;const lh=parseFloat(getComputedStyle(t).lineHeight)||20;return {lines:Math.round(t.getBoundingClientRect().height/lh),ws:getComputedStyle(t).whiteSpace,clip:t.scrollHeight>t.clientHeight+1,expanded:e.dataset.entryExpanded||''}})", scope))
el <- entry_lines(agent_scope)
chk("popover entries wrap within 2 lines",
    length(el) > 0 && all(vapply(el, function(x) x$lines <= 2 && x$ws != "nowrap", logical(1))) &&
      any(vapply(el, function(x) x$lines == 2, logical(1))),
    paste(vapply(el, function(x) sprintf("%d%s", x$lines, if (isTRUE(x$clip)) "c" else ""), ""), collapse = ","))
title_lines <- ev(sprintf("(()=>{const t=%s.querySelector('[data-task-id=a576ed8760ccfbe22] [data-slot=aui_task_title]');const lh=parseFloat(getComputedStyle(t).lineHeight)||20;return [Math.round(t.getBoundingClientRect().height/lh), t.getAttribute('title').includes('message spacing checks')]})()", panel))
chk("row title stays on one line with the full title in its tooltip (0.5.8.9017)",
    identical(as.integer(title_lines[[1]]), 1L) && isTRUE(title_lines[[2]]), paste(unlist(title_lines), collapse = ","))
heights <- integer()
for (i in 1:4) { heights <- c(heights, ev(sprintf("Math.round(%s.getBoundingClientRect().height)", panel)) %||% 0L); Sys.sleep(1.1) }
chk("popover height stays put while the clock ticks", diff(range(heights)) <= 2, paste(heights, collapse = ","))
shot("02b-popover-430")

# Shell tail in the popover: last 8 lines, no scroll, link. The shell may have
# finished already: unfold Recently finished (0.5.8.9017) so its row is there.
ev(sprintf("(()=>{const t=%s?.querySelector('[data-slot=aui_task_recent_toggle]');if(t&&t.getAttribute('aria-expanded')==='false')t.click();return true})()", panel)); Sys.sleep(0.3)
shell_toggle <- in_panel("[data-slot=aui_task_expand][data-task-id=bsvjfvwcn]")
ev(sprintf("%s.click()", shell_toggle))
chk("popover shell tail reaches line 10",
    waitf(sprintf("(%s?.textContent||'').includes('shell-line-1')&&/shell-line-(9|1[0-9])/.test(%s?.textContent||'')", in_panel("[data-slot=aui_task_shell_output]"), in_panel("[data-slot=aui_task_shell_output]")), 1) ||
      waitf(sprintf("/shell-line-1[0-9]/.test(%s?.textContent||'')", in_panel("[data-slot=aui_task_shell_output]")), 20), shell_text())
st <- shell_text()
nl <- length(strsplit(sub("\n+$", "", st), "
")[[1]])
chk("popover shell shows at most 8 lines", nl >= 1 && nl <= 8 && !grepl("shell-line-1
", st, fixed = TRUE), sprintf("%d lines", nl))
chk("popover shell has no scroll box and links to the panel",
    isTRUE(ev(sprintf("(()=>{const p=%s;const o=getComputedStyle(p).overflowY;return o!=='auto'&&o!=='scroll'})()", in_panel("[data-slot=aui_task_shell_output]")))) &&
      isTRUE(ev(sprintf("!!%s", in_panel("[data-slot=aui_task_open_panel][data-task-id=bsvjfvwcn]")))))
shot("02c-popover-shell")
ev(sprintf("%s.click()", shell_toggle))

# ── drawer ───────────────────────────────────────────────────────────────────
b$Emulation$setDeviceMetricsOverride(width = 1440, height = 960, deviceScaleFactor = 1, mobile = FALSE); Sys.sleep(0.6)
ev(sprintf("%s.click()", in_panel("[data-slot=aui_task_open_panel][data-task-id=a576ed8760ccfbe22]")))
chk("Open in panel opens the drawer's Activity tab", waitf(sprintf("!!%s?.querySelector('[data-slot=aui_activity_tab]')", drawer), 10))
chk("the popover closes", waitf(sprintf("!%s", panel), 5))
chk("the task is expanded in the drawer",
    waitf(sprintf("[...(%s?.querySelectorAll('[data-task-id=a576ed8760ccfbe22]')||[])].some(e=>(e.dataset.slot==='aui_task_card'||e.dataset.slot==='aui_task_recent')&&e.dataset.taskOpen==='true')", drawer), 5))
drawer_log <- sprintf("(%s?.querySelector('[data-slot=aui_task_log][data-task-id=a576ed8760ccfbe22]'))", drawer)
chk("drawer shows the agent log too",
    waitf(sprintf("[...(%s?.querySelectorAll('[data-slot=aui_task_log_entry]')||[])].some(e=>e.textContent.includes('echo agent-probe'))", drawer), 10))
n_full <- ev(sprintf("%s?.querySelectorAll('[data-slot=aui_task_log_entry]').length ?? -1", drawer_log)) %||% -1
chk("drawer shows the full log", n_full >= 7, sprintf("%d entries", n_full))
chk("drawer entries carry the tool kind tile",
    isTRUE(ev(sprintf("[...%s.querySelectorAll('[data-entry-type=tool]')].every(e=>e.querySelector('[data-slot=aui_tool_tile][data-tool-kind=terminal]'))", drawer_log))))
chk("drawer failed entry in the error colour",
    isTRUE(ev(sprintf("(()=>{const l=%s;const f=l.querySelector('[data-entry-status=failed]');const e=f&&f.querySelector('[data-slot=aui_task_log_error]');const o=l.querySelector('[data-entry-status=ok]');if(!f||!e||!o)return false;const c=getComputedStyle(f).color;return c===getComputedStyle(e).color&&c!==getComputedStyle(o).color})()", drawer_log))))
chk("drawer text entry is rendered as Markdown",
    waitf(sprintf("(()=>{const t=%s?.querySelector('[data-entry-type=text]');return !!t&&t.textContent.includes('SUBAGENT_DONE')&&!!t.querySelector('strong')&&!t.textContent.includes('**')})()", drawer_log), 10))
dl <- entry_lines(drawer_log)
chk("drawer entries wrap within 2 lines", length(dl) > 0 && all(vapply(dl, function(x) x$lines <= 2 && x$ws != "nowrap", logical(1))),
    paste(vapply(dl, function(x) sprintf("%d%s", x$lines, if (isTRUE(x$clip)) "c" else ""), ""), collapse = ","))
long_sel <- sprintf("[...%s.querySelectorAll('[data-entry-type=tool]')].find(e=>e.textContent.includes('LONG_PROBE_END'))", drawer_log)
h0 <- ev(sprintf("%s.getBoundingClientRect().height", long_sel)) %||% 0
ev(sprintf("%s.click()", long_sel)); Sys.sleep(0.4)
h1 <- ev(sprintf("%s.getBoundingClientRect().height", long_sel)) %||% 0
chk("clicking an entry shows it in full",
    isTRUE(ev(sprintf("%s.dataset.entryExpanded==='true'&&!%s.querySelector('.aui-task-log-entry').className.includes('line-clamp')", long_sel, long_sel))) && h1 >= h0,
    sprintf("%.0f -> %.0f px", h0, h1))
shot("02d-drawer-wide")

# ── finished shell ───────────────────────────────────────────────────────────
chk("shell finishes", waitf(sprintf("!!%s?.querySelector('[data-slot=aui_task_recent][data-task-id=bsvjfvwcn]')", drawer), 30))
recent_toggle <- sprintf("%s?.querySelector('[data-slot=aui_task_recent][data-task-id=bsvjfvwcn] [data-slot=aui_task_expand]')", drawer)
ev(sprintf("%s.click()", recent_toggle))
chk("finished shell shows its full output and exit line",
    waitf(sprintf("(()=>{const t=%s?.querySelector('[data-slot=aui_task_recent][data-task-id=bsvjfvwcn] [data-slot=aui_task_shell_output]')?.textContent||'';return t.includes('shell-line-1\\n')&&t.includes('shell-line-12')&&t.includes('[exited with code 0]')})()", drawer), 10))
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

# ── everything finished (0.5.8.9017) ─────────────────────────────────────────
chk("all 7 tasks finish", waitf("document.querySelector('[data-slot=aui_background_activity]')?.dataset.running==='false'", 40),
    ev("document.querySelector('[data-slot=aui_background_activity]')?.innerText") %||% "")
ev(sprintf("(()=>{const x=%s?.querySelector('[data-slot=aui_inspector_close],[aria-label=\"Close inspector\"]');if(x)x.click();return true})()", drawer)); Sys.sleep(0.4)
b$Emulation$setDeviceMetricsOverride(width = 1440, height = 960, deviceScaleFactor = 1, mobile = FALSE); Sys.sleep(0.4)
ev("(()=>{const b=document.querySelector('[data-slot=aui_background_activity]');if(b.getAttribute('aria-expanded')==='false')b.click();return true})()")
chk("popover reopens", waitf(sprintf("!!%s", panel), 5))
pw1 <- fit_popover0()
recent_toggle_text <- ev(sprintf("%s?.querySelector('[data-slot=aui_task_recent_toggle]')?.innerText", panel)) %||% ""
chk("Recently finished is one folded line", grepl("^7 finished · Show$", trimws(recent_toggle_text)) &&
      isTRUE(ev(sprintf("!%s.querySelector('[data-slot=aui_task_recent]')", panel))), recent_toggle_text)
shot("04a-popover-finished-folded-430")
ev(sprintf("%s.querySelector('[data-slot=aui_task_recent_toggle]').click()", panel)); Sys.sleep(0.4)
n_recent <- ev(sprintf("%s.querySelectorAll('[data-slot=aui_task_recent]').length", panel)) %||% -1
chk("unfolded: at most 5 rows and Open in panel", identical(as.integer(n_recent), 5L) &&
      isTRUE(ev(sprintf("!!%s.querySelector('[data-slot=aui_task_recent_open_panel]')", panel))), as.character(n_recent))
rl <- ev(row_lines_js)
chk("unfolded rows are one line each", rows_ok(rl), rows_detail(rl))
chk("finished popover stays under 60 % of the window", isTRUE(height_ok()))
chk("no multi-line command text in the finished popover",
    isTRUE(ev(sprintf("!%s.innerText.includes('import json')", panel))))
shot("04b-popover-finished-open-430")
b$Emulation$setDeviceMetricsOverride(width = 1440, height = 960, deviceScaleFactor = 1, mobile = FALSE); Sys.sleep(0.4)
ev(sprintf("%s.querySelector('[data-slot=aui_task_recent_open_panel]').click()", panel))
chk("Open in panel from Recently finished opens the drawer", waitf(sprintf("!!%s?.querySelector('[data-slot=aui_activity_tab]')", drawer), 10))
hd_row <- sprintf("%s?.querySelector('[data-slot=aui_task_recent][data-task-id=bchild1]')", drawer)
chk("the drawer lists the finished heredoc shell", waitf(sprintf("!!%s", hd_row), 5),
    ev(sprintf("[...(%s?.querySelectorAll('[data-slot=aui_task_recent]')||[])].map(e=>e.dataset.taskId).join(',')", drawer)) %||% "")
ev(sprintf("(()=>{const r=%s;if(r&&r.dataset.taskOpen!=='true')r.querySelector('[data-slot=aui_task_expand]')?.click();return true})()", hd_row))
chk("the drawer shows the whole heredoc in a code block",
    waitf(sprintf("(()=>{const c=%s?.querySelector('[data-slot=aui_task_command]');return !!c&&c.textContent.includes('import json, time')&&c.textContent.includes('print(json.dumps')&&/\\nEOF$/.test(c.textContent)})()", hd_row), 5))
shot("04c-drawer-full-command")

chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) {
  peer_log <- file.path(root, "peer-error.log")
  if (file.exists(peer_log)) cat("peer errors:", readLines(peer_log, warn = FALSE), sep = "\n")
  cat(tail(readLines(stderr, warn = FALSE), 40), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("BG_TASK_LOGS_DONE\n")

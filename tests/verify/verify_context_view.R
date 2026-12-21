# 0.5.8.9021 gate: the Context view from the approved prototype
# (.claude/artifacts/context-prototype.html). Real installed package + ClaudeAgentSDK +
# headless Chromium against a local fake Claude CLI (tests/verify/fixtures/claude_context_view.py);
# temporary HOME, no provider, nothing executed.
#   Rscript tests/verify/verify_context_view.R
#   AUI_SHOTS=/tmp/aui-9021-shots Rscript tests/verify/verify_context_view.R
# Checks: one context entry, in the composer (no ring in the status line, which keeps
# MCP and cost/tokens); the ring opens the quick popover above the composer; "Open in
# panel →" opens the drawer's Context tab (window bar with free space, hatched buffer and
# threshold marker; category table; Messages / Memory files / MCP tools lists with per-tool
# rows; cost card with cache chips; per-turn history); Normal / Warning / Critical from
# used ÷ auto-compact threshold with "Nk left" labels; the popover's Compact button runs
# the existing /compact action; 1280 px and 420 px screenshots; the status line under the
# composer has no overlapping entries at 1280 / 520 / 420 / 360 px (0.5.8.9022).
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
root <- normalizePath(tempfile("context-view-"), mustWork = FALSE); dir.create(root, mode = "0700")
root <- normalizePath(root)
project <- file.path(root, "projects", "demo_app"); dir.create(project, recursive = TRUE)
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(repo, root, project, port) {
  config <- file.path(root, "claude-config")
  Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config, CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
             SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  dir.create(config)
  options(shinyAssistantUI.claude_idle_start_delay = 0)
  bin <- file.path(root, "bin"); dir.create(bin)
  stopifnot(file.copy(file.path(repo, "tests/verify/fixtures/claude_context_view.py"), file.path(bin, "claude")))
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
    assistantUIServer(
      "chat", handler, persistence = "server", show_thread_list = FALSE, working_dir = project,
      show_usage = TRUE, context_window = 200000L,
      action_items = shinyAssistantUI:::.claude_action_items()
    )
  }
  runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(repo = repo, root = root, project = project, port = port),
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
b <- ChromoteSession$new(width = 1280, height = 900)
errs <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, m$exceptionDetails$text %||% "exception"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
q <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
shot <- function(name) if (nzchar(shots)) writeBin(base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
click_sel <- function(sel) isTRUE(ev(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return false;e.click();return true})()", q(sel))))
observed <- function() {
  path <- file.path(root, "peer-observed.jsonl")
  if (!file.exists(path)) return(list())
  lapply(readLines(path, warn = FALSE), fromJSON, simplifyVector = FALSE)
}
send <- function(text) {
  ev("document.querySelector('[contenteditable=true]').focus(); true"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
viewport_has <- function(text) sprintf("document.querySelector('[data-slot=aui_thread-viewport]')?.innerText.includes(%s)", q(text))
idle <- "!document.querySelector('.aui-composer-cancel:not([disabled])')"
entry <- "document.querySelector('.aui-composer-action-wrapper [data-context-entry]')"
label_is <- function(text) sprintf("%s?.querySelector('[data-slot=aui_context_entry_label]')?.textContent===%s", entry, q(text))
panel <- "document.querySelector('[data-slot=aui_context_panel]')"
drawer <- "document.querySelector('[data-slot=aui_inspector]')"
open_popover <- function() {
  if (!isTRUE(ev(paste0("!!", panel)))) ev(paste0(entry, "?.click(); true"))
  waitf(paste0("!!", panel), 5)
}
close_popover <- function() {
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Escape", code = "Escape", windowsVirtualKeyCode = 27L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Escape", code = "Escape", windowsVirtualKeyCode = 27L)
  waitf(paste0("!", panel), 3)
}
turn <- function(prompt) {
  send(prompt)
  waitf(viewport_has(paste0(prompt, "_DONE")), 40) && waitf(idle, 15)
}

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
chk("before any reply the entry is grey and reads Context", waitf(label_is("Context"), 10) &&
      isTRUE(ev(paste0(entry, "?.querySelector('[data-empty=true]')!==null"))))

# Normal
chk("CTX_NORMAL reply finishes", turn("CTX_NORMAL"))
chk("one context entry, in the composer action row", waitf(label_is("31%"), 20) &&
      isTRUE(ev("document.querySelectorAll('[data-context-entry]').length===1")),
    ev(paste0(entry, "?.textContent")) %||% "")
chk("no context ring in the status line", isTRUE(ev(
  "(()=>{const f=document.querySelector('[data-slot=aui_composer_meta_footer]');return !!f&&!f.querySelector('[data-slot=aui_context_status],[data-slot=aui_context_ring],[data-context-entry]')})()")))
chk("the status line keeps cost and tokens", waitf(
  "(document.querySelector('[data-slot=aui_composer_meta_status]')?.innerText||'').includes('$0.0344')", 10),
  ev("document.querySelector('[data-slot=aui_composer_meta_status]')?.innerText") %||% "")
chk("entry state is Normal", isTRUE(ev(paste0(entry, "?.dataset.status==='normal'"))))
chk("the ring opens the quick popover", open_popover())
chk("popover: Normal chip, used / window, tokens to go", waitf(paste0(
  "(()=>{const p=", panel, ";const t=p?.innerText||'';return t.includes('Normal')&&t.includes('62.4k')&&t.includes('/ 200k tokens · 31%')&&t.includes('92.6k to go')})()"), 10),
  gsub("\n", " | ", ev(paste0(panel, "?.innerText")) %||% ""))
chk("popover: three largest categories", isTRUE(ev(paste0(panel, ".querySelectorAll('.aui-ctx-toprow').length===3"))))
chk("popover: no Compact button in Normal", isTRUE(ev(paste0("!", panel, ".querySelector('[data-slot=aui_context_compact]')"))))
chk("popover sits above the composer", isTRUE(ev(paste0(
  "(()=>{const p=", panel, ".getBoundingClientRect(),s=document.querySelector('[data-slot=aui_composer-shell]').getBoundingClientRect();return p.bottom<=s.top+1&&p.top>=0})()"))))
shot("01-popover-normal-1280")

# Drawer
chk("Open in panel opens the Context tab", click_sel("[data-slot=aui_context_open_panel]") &&
      waitf(paste0(drawer, "?.dataset.tab==='context'&&!!document.querySelector('[data-slot=aui_context_tab]')"), 10))
tab <- "document.querySelector('[data-slot=aui_context_tab]')"
chk("drawer: window bar with free space, hatched buffer and threshold", waitf(paste0(
  "(()=>{const t=", tab, ";return !!t?.querySelector('[data-slot=aui_context_bar] [data-name=\"Free space\"]')&&",
  "t.querySelector('[data-slot=aui_context_bar] [data-name=\"Autocompact buffer\"]')?.getAttribute('fill')==='url(#aui-ctx-hatch)'&&",
  "!!t.querySelector('[data-slot=aui_context_threshold]')})()"), 10))
rows <- ev(paste0("[...", tab, ".querySelectorAll('[data-slot=aui_context_category]')].map(r=>r.dataset.name)"))
chk("drawer: category table", identical(unlist(rows), c("System prompt", "System tools", "MCP tools", "Custom agents",
                                                       "Memory files", "Messages", "Free space", "Autocompact buffer")),
    paste(unlist(rows), collapse = ","))
chk("drawer: Used row 62.4k", isTRUE(ev(paste0(tab, ".querySelector('[data-total=true]')?.innerText.includes('62.4k')"))))
chk("drawer: Messages and Memory files lists open", isTRUE(ev(paste0(
  tab, ".querySelector('[data-slot=aui_context_breakdown]')?.open&&", tab, ".querySelectorAll('[data-slot=aui_context_memory_row]').length===3"))))
chk("drawer: memory files by base name", isTRUE(ev(paste0(
  "(()=>{const t=", tab, ".querySelector('[data-slot=aui_context_memory]').innerText;return t.includes('CLAUDE.md')&&!t.includes(", q(root), ")})()"))))
chk("drawer: MCP tools folded with count", isTRUE(ev(paste0(
  "(()=>{const d=", tab, ".querySelector('[data-slot=aui_context_mcp]');return !!d&&!d.open&&d.querySelector('summary').innerText.includes('14 tools · 9.8k')})()"))))
ev(paste0(tab, ".querySelector('[data-slot=aui_context_mcp] summary').click(); true"))
chk("drawer: MCP tools list has per-tool rows", waitf(paste0(
  tab, ".querySelectorAll('[data-slot=aui_context_mcp_row]').length===14&&", tab,
  ".querySelector('[data-slot=aui_context_mcp_row]').innerText.includes('codegraph_explore')"), 5))
chk("drawer: cache chips (read / write / uncached / hit)", waitf(paste0(
  "(()=>{const c=", tab, ".querySelector('[data-slot=aui_context_cache]')?.textContent||'';return c.includes('Cache read 58.1k')&&c.includes('Cache write 4.3k')&&c.includes('Uncached input 1.6k')&&c.includes('Hit 91%')})()"), 10),
  gsub("\n", " ", ev(paste0(tab, ".querySelector('[data-slot=aui_context_cache]')?.innerText")) %||% ""))
chk("drawer: cost card", isTRUE(ev(paste0(tab, ".querySelector('[data-slot=aui_context_cost]')?.innerText.includes('$0.0344')"))))
chk("drawer: Normal chip and /compact button", isTRUE(ev(paste0(
  tab, ".querySelector('[data-slot=aui_context_tab_state]')?.innerText==='Normal'&&!!", tab, ".querySelector('[data-slot=aui_context_tab_compact]')"))))
shot("02-drawer-normal-1280")

# Warning
chk("CTX_WARN reply finishes", turn("CTX_WARN"))
chk("Warning: ring label 27k left with icon", waitf(label_is("27k left"), 20) &&
      isTRUE(ev(paste0(entry, ".dataset.status==='warning'&&!!", entry, ".querySelector('.aui-ctx-st svg')"))),
    ev(paste0(entry, "?.textContent")) %||% "")
chk("Warning: amber entry background", isTRUE(ev(paste0("getComputedStyle(", entry, ").backgroundColor==='rgb(253, 240, 213)'"))),
    ev(paste0("getComputedStyle(", entry, ").backgroundColor")) %||% "")
chk("drawer: per-turn history has 2 points", waitf(paste0(
  "document.querySelector('[data-slot=aui_context_history]')?.dataset.points==='2'"), 10))
open_popover()
chk("Warning popover: chip and Compact button", waitf(paste0(
  panel, "?.innerText.includes('Warning')&&!!", panel, ".querySelector('[data-slot=aui_context_compact]')"), 10))
shot("03-popover-warning-1280")
close_popover()

# Critical
chk("CTX_CRIT reply finishes", turn("CTX_CRIT"))
chk("Critical: ring label 5.5k left", waitf(label_is("5.5k left"), 20) &&
      isTRUE(ev(paste0(entry, ".dataset.status==='critical'"))))
chk("Critical: red entry background", isTRUE(ev(paste0("getComputedStyle(", entry, ").backgroundColor==='rgb(253, 231, 231)'"))))
open_popover()
chk("Critical popover: primary Compact button", waitf(paste0(
  panel, "?.innerText.includes('Critical')&&", panel, ".querySelector('[data-slot=aui_context_compact]')?.className.includes('aui-ctx-btn-primary')"), 10))
chk("Critical popover: footer buttons fit inside the popover", isTRUE(ev(paste0(
  "(()=>{const p=", panel, ".getBoundingClientRect();return [...", panel, ".querySelectorAll('[data-slot=aui_context_foot] button')].every(b=>{const r=b.getBoundingClientRect();return r.left>=p.left-1&&r.right<=p.right+1})})()"))))
shot("04-popover-critical-1280")

# Compact through the existing /compact action
chk("Compact closes the popover and runs /compact", click_sel("[data-slot=aui_context_compact]") &&
      waitf(paste0("!", panel), 3) && {
        t <- Sys.time() + 20; seen <- FALSE
        while (Sys.time() < t && !seen) {
          seen <- any(vapply(observed(), function(o) identical(o$kind, "user") && identical(o$text, "/compact"), logical(1)))
          Sys.sleep(0.3)
        }
        seen
      })
chk("compact completes", {
  t <- Sys.time() + 20; done <- FALSE
  while (Sys.time() < t && !done) {
    done <- any(vapply(observed(), function(o) identical(o$kind, "compact_completed"), logical(1)))
    Sys.sleep(0.3)
  }
  done
})
chk("after compact the entry is back to Normal", waitf(paste0(entry, "?.dataset.status==='normal'"), 30),
    ev(paste0(entry, "?.textContent")) %||% "")

# 420 px (RStudio Viewer width)
b$Emulation$setDeviceMetricsOverride(width = 420L, height = 860L, deviceScaleFactor = 1, mobile = FALSE)
Sys.sleep(1)
ev("document.querySelector('[data-slot=aui_inspector_close]')?.click(); true"); Sys.sleep(0.5)
chk("420 px: entry visible in the composer", isTRUE(ev(paste0("(()=>{const r=", entry, ".getBoundingClientRect();return r.width>0&&r.right<=420})()"))))
open_popover()
chk("420 px: popover fits the width", isTRUE(ev(paste0("(()=>{const r=", panel, ".getBoundingClientRect();return r.left>=0&&r.right<=421})()"))),
    as.character(toJSON(ev(paste0("(()=>{const r=", panel, ".getBoundingClientRect();return [r.left,r.right]})()")))))
shot("05-popover-420")
click_sel("[data-slot=aui_context_open_panel]")
chk("420 px: drawer Context tab opens", waitf(paste0(drawer, "?.dataset.tab==='context'"), 10))
chk("420 px: drawer has no sideways scrolling", isTRUE(ev(paste0(
  "(()=>{const t=document.querySelector('[data-slot=aui_context_tab]');return !!t&&t.scrollWidth<=t.clientWidth+1})()"))))
shot("06-drawer-420")

# 0.5.8.9022: the status line under the composer never overlaps. The project path
# truncates; MCP and cost/tokens keep their place and wrap below ~360 px.
ev("document.querySelector('[data-slot=aui_inspector_close]')?.click(); true"); Sys.sleep(0.5)
status_line_js <- paste0(
  "(()=>{const f=document.querySelector('[data-slot=aui_composer_meta_footer]');if(!f)return null;",
  "const els=[...f.querySelectorAll('[data-slot=aui_project_path_text],[data-slot=aui_git_branch],[data-slot=aui_service_status]'),",
  "...(f.querySelector('[data-slot=aui_composer_meta_status]')?.children||[])];",
  "const fr=f.getBoundingClientRect();",
  "const rs=els.map(e=>{const r=e.getBoundingClientRect();return {slot:e.dataset.slot||e.className.split(' ')[0],l:r.left,r:r.right,t:r.top,b:r.bottom,w:r.width}}).filter(r=>r.w>0);",
  "const hit=[];for(let i=0;i<rs.length;i++)for(let j=i+1;j<rs.length;j++){const a=rs[i],c=rs[j];",
  "if(a.l<c.r-0.5&&c.l<a.r-0.5&&a.t<c.b-0.5&&c.t<a.b-0.5)hit.push(a.slot+'/'+c.slot)}",
  "const out=rs.filter(r=>r.l<fr.left-0.5||r.r>fr.right+0.5).map(r=>r.slot);",
  "const p=f.querySelector('[data-slot=aui_project_path]')?.getBoundingClientRect();",
  "const pt=f.querySelector('[data-slot=aui_project_path_text]')?.getBoundingClientRect();",
  "const spill=!!(p&&pt&&pt.right>p.right+0.5);",
  "const cs=rs.map(r=>(r.t+r.b)/2).sort((x,y)=>x-y);let lines=cs.length?1:0;for(let i=1;i<cs.length;i++)if(cs[i]-cs[i-1]>8)lines++;",
  "const nm=f.querySelector('[data-slot=aui_project_path_text]')?.lastElementChild?.getBoundingClientRect().width||0;",
  "return {n:rs.length,name:Math.round(nm),hit,out,spill,lines,mcp:!!f.querySelector('[data-slot=aui_mcp_status],.aui-status-entry')}})()")
for (w in c(1280L, 520L, 420L, 360L)) {
  b$Emulation$setDeviceMetricsOverride(width = w, height = 860L, deviceScaleFactor = 1, mobile = FALSE)
  Sys.sleep(0.8)
  r <- ev(status_line_js)
  detail <- as.character(toJSON(r, auto_unbox = TRUE))
  chk(sprintf("%d px: status line entries never overlap", w),
      is.list(r) && r$n >= 3 && isTRUE(r$mcp) && !length(r$hit) && !length(r$out) && !isTRUE(r$spill), detail)
  if (w >= 420L) chk(sprintf("%d px: status line stays on one line", w), is.list(r) && identical(as.integer(r$lines), 1L), detail)
  chk(sprintf("%d px: folder name keeps at least 60 px", w), is.list(r) && isTRUE(r$name >= 60), detail)
  shot(sprintf("07-status-line-%d", w))
}

chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) {
  cat("DOM tail:", ev("document.body.innerText.slice(-2500)"), "\n")
  peer_log <- file.path(root, "peer-error.log")
  if (file.exists(peer_log)) cat("peer errors:", readLines(peer_log, warn = FALSE), sep = "\n")
  cat(tail(readLines(stderr, warn = FALSE), 40), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("CONTEXT_VIEW_DONE\n")

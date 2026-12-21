# 0.5.8.9003 gate (LOCAL-016): the inspector's Files tab and the end-of-turn
# "Files changed in this turn" card. Real installed package + ClaudeAgentSDK + headless Chromium
# against a local fake Claude CLI (tests/verify/fixtures/claude_file_preview.py)
# that replays Read / Edit / Write calls; temporary HOME, synthetic project
# ~/projects/demo_app, no provider, nothing executed, nothing opened in an IDE
# (rstudioapi::navigateToFile is replaced by a recorder).
#   Rscript tests/verify/verify_file_preview.R
#   AUI_SHOTS=/tmp/aui-9003-shots Rscript tests/verify/verify_file_preview.R
# 0.5.8.9030: views are Rendered / Source / Changes (was Full file / Changes / Rendered);
# verify_file_preview_render.R covers rendering by type.
# Checks: the card is hidden while the reply runs and lists the turn's files after
# it (top 3 by lines changed, the rest behind "Show N more" since 0.5.8.9020); the eye on a tool card opens the Files tab with numbered,
# highlighted lines; "Preview ↗" shows the red/green diff; the file name still goes
# through on_open_file; an outside-project file gets an eye and is previewed (0.5.8.9007), a
# credentials file (.Renviron) is never read, and the read is
# refused; the HTML render view runs no script; recent chips; the card shows
# again when the conversation is reopened from history; wide and narrow layouts.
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
root <- normalizePath(tempfile("file-preview-"), mustWork = FALSE); dir.create(root, mode = "0700")
root <- normalizePath(root)
project <- file.path(root, "projects", "demo_app")
outside <- file.path(root, "outside", "notes.txt")
for (d in c(file.path(project, c("R", "www")), dirname(outside))) dir.create(d, recursive = TRUE)
writeLines(c("library(shiny)", "", "threshold <- 0.7", "min_n <- 30", "",
             "server <- function(input, output, session) {",
             "  output$n <- renderText(sum(rnorm(100) > threshold))", "}"),
           file.path(project, "R", "app.R"))
writeLines(c("fmt_pct <- function(x) {", "  sprintf(\"%.1f%%\", 100 * x)", "}"),
           file.path(project, "R", "helpers.R"))
writeLines(c("<!doctype html>", "<html><body>", "<h1 id=\"title\">Demo app</h1>",
             "<script>parent.postMessage('AUI_SANDBOX_SCRIPT_RAN', '*')</script>",
             "</body></html>"), file.path(project, "www", "index.html"))
for (m in c("a", "b", "c")) writeLines(sprintf("mod_%s <- function() \"%s\"", m, m),
                                       file.path(project, "R", sprintf("mod_%s.R", m)))
writeLines(c("# CLAUDE.md", "", "## CRITICAL: 无头浏览器测试 `teal.transform` 的正确方法", "",
             "**问题**：`data_extract_spec` 等用 **selectize**，表格不渲染。",
             "- 拦截 `inputMessage`，提取 `choices` 里的值，用 `Shiny.setInputValue` 直接注入",
             # 0.5.8.9009: a Markdown table (Prism `token table` spans) and a long line.
             "", "| # | 修复 | 错误模式 | 正确模式 |", "|---|------|----------|----------|",
             "| 1 | 选择 | 不渲染 | `注入` |", "| 2 | 等待 | `sleep` | 轮询 |", "",
             paste(rep("A long line that must wrap inside the drawer instead of scrolling sideways.", 8), collapse = " ")),
           file.path(project, "README.md"))
writeLines(c("outside the project", "PRIVATE_NOTE"), outside)
writeLines("TOKEN=not-a-real-token", file.path(dirname(outside), ".Renviron"))
sessions <- c(Live = "51111111-1111-4111-8111-111111111111",
              History = "52222222-2222-4222-8222-222222222222")
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(repo, root, project, outside, port, sessions) {
  `%||%` <- function(x, y) if (is.null(x) || !length(x) || (length(x) == 1L && is.na(x))) y else x
  fixture_project <- project
  config <- file.path(root, "claude-config")
  Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config, AUI_FP_PROJECT = project,
             AUI_FP_OUTSIDE = outside, AUI_FP_PAUSE = "3", CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
             SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  options(shinyAssistantUI.claude_idle_start_delay = 0)
  bin <- file.path(root, "bin"); dir.create(bin)
  stopifnot(file.copy(file.path(repo, "tests/verify/fixtures/claude_file_preview.py"), file.path(bin, "claude")))
  Sys.chmod(file.path(bin, "claude"), "0755")
  Sys.setenv(PATH = paste(bin, Sys.getenv("PATH"), sep = .Platform$path.sep))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI); library(ClaudeAgentSDK) })
  message("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=", packageVersion("shinyAssistantUI"))
  # Live: a short finished conversation the gate continues; History: a finished FILE_TURN.
  dir <- file.path(config, "projects", gsub("[^a-zA-Z0-9]", "-", project))
  dir.create(dir, recursive = TRUE)
  rec <- function(role, content, id, parent) as.character(jsonlite::toJSON(list(
    type = role, uuid = id, parentUuid = parent, sessionId = sessions[["Live"]], cwd = project,
    timestamp = "2026-12-12T00:00:00Z", message = list(role = role, content = content)
  ), auto_unbox = TRUE, null = "null"))
  writeLines(c(rec("user", "HELLO_Live", "live-u", NULL),
               rec("assistant", list(list(type = "text", text = "HISTORY_READY_Live")), "live-a", "live-u")),
             file.path(dir, paste0(sessions[["Live"]], ".jsonl")))
  stopifnot(system2(file.path(bin, "claude"), c("--seed-history", sessions[["History"]])) == 0L)
  # IDE seam: record navigation; nothing opens.
  opened <- list(); reads <- list()
  testthat::local_mocked_bindings(
    navigateToFile = function(file, line = -1L, ...) { opened[[length(opened) + 1L]] <<- list(path = file, line = line); invisible(NULL) },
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
                          assistantUIOutput("chat", height = "94vh"),
                          div(style = "display:none", textOutput("probe")))
  server <- function(input, output, session) {
    tick <- reactiveVal(0L)
    output$probe <- renderText({ tick(); as.character(jsonlite::toJSON(list(opened = opened, reads = reads), auto_unbox = TRUE, null = "null")) })
    outputOptions(output, "probe", suspendWhenHidden = FALSE)
    loader <- make_claude_session_loader(file.path(root, "session-map.rds"))
    # The same callbacks the addin passes (R/addin.R), with the IDE call recorded.
    api <- assistantUIServer(
      "chat", handler, persistence = "server", show_thread_list = TRUE, working_dir = project,
      on_open_file = function(path, line = NULL, ...) {
        result <- shinyAssistantUI:::.addin_open_file(path, line, project)
        tick(isolate(tick()) + 1L)
        result
      },
      file_reference_resolver = function(path, thread_id = NULL, project = NULL) {
        shinyAssistantUI:::.addin_resolve_file_path(path, project %||% fixture_project)
      },
      file_preview_reader = function(path, thread_id = NULL, project = NULL) {
        result <- shinyAssistantUI:::.file_preview_read(path, project %||% fixture_project)
        reads[[length(reads) + 1L]] <<- list(path = path, project = project, ok = result$ok,
                                            error = result$error %||% NA, kind = result$kind %||% NA)
        tick(isolate(tick()) + 1L)
        result
      },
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
}, args = list(repo = repo, root = root, project = project, outside = outside, port = port, sessions = sessions),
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
probe <- function() tryCatch(fromJSON(ev("document.getElementById('probe').textContent"), simplifyVector = FALSE), error = function(e) list())
click_sel <- function(sel) isTRUE(ev(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return false;e.scrollIntoView({block:'center'});e.click();return true})()", q(sel))))
select <- function(title) {
  waitf(sprintf("(()=>{const row=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].find(x=>x.innerText.includes(%s));const btn=row?.querySelector('[data-slot=aui_thread-list-item-trigger]');if(!btn)return false;btn.click();return true})()", q(title)), 20)
}
send <- function(text) {
  ev("document.querySelector('[contenteditable=true]').focus(); true"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
app_r <- file.path(project, "R", "app.R")
eye <- function(path) sprintf("[data-slot=aui_file_preview_button][aria-label=%s]", q(paste("Preview", path)))
files_tab_on <- "document.querySelector('[data-slot=aui_inspector]')?.dataset.tab==='files'&&!!document.querySelector('[data-slot=aui_files_tab]')"
# Tool cards inside a collapsed run or group are expanded so their title rows render.
expand_tools <- function() ev("(()=>{let n=0;for(const e of document.querySelectorAll('[aria-expanded=false]')){if(e.closest('[data-slot=aui_inspector]')||e.closest('[data-slot=aui_thread-list]'))continue;if(e.closest('[data-slot=aui_message-slot]')){e.click();n++}}return n})()")

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
chk("Live conversation opens", select("Live") && waitf(has("HISTORY_READY_Live"), 20))
send("FILE_TURN")
t_send <- Sys.time()
chk("the outside Read arrives while the reply runs", waitf(sprintf("document.querySelector('[data-slot=aui_thread-viewport]')?.innerText.includes(%s)", q("notes.txt")), 60),
    sprintf("%.1f s", as.numeric(difftime(Sys.time(), t_send, units = "secs"))))
chk("no end-of-turn card while the reply runs",
    isTRUE(ev("!document.querySelector('[data-slot=aui_turn_files]')&&!!document.querySelector('.aui-composer-cancel:not([disabled])')")))
chk("the reply finishes", waitf("document.querySelector('[data-slot=aui_thread-viewport]')?.innerText.includes('FILE_TURN_DONE')", 30) &&
      waitf("!document.querySelector('.aui-composer-cancel:not([disabled])')", 15))

# End-of-turn card: 6 files, the top 3 by lines changed shown (0.5.8.9020), fold row, counts.
chk("end-of-turn card appears", waitf("!!document.querySelector('[data-slot=aui_turn_files]')", 10))
if (length(fail)) {
  cat("LIVE DOM:", ev("document.querySelector('[data-slot=aui_thread-viewport]')?.innerText.slice(-3000)"), "\n")
  cat(tail(readLines(stderr, warn = FALSE), 30), sep = "\n")
  shot("00-live-failure")
}
rows <- function() ev("[...document.querySelectorAll('[data-slot=aui_turn_file]')].map(r=>r.dataset.path)")
chk("3 files shown before the fold", length(rows()) == 3L, paste(basename(as.character(unlist(rows()))), collapse = ","))
chk("the 3 largest come first", identical(basename(as.character(unlist(rows()))), c("index.html", "app.R", "helpers.R")))
chk("fold row says Show 3 more", isTRUE(ev(has("Show 3 more"))))
app_row <- ev(sprintf("document.querySelector('[data-slot=aui_turn_file][data-path=%s]')?.innerText", q(app_r)))
chk("app.R row shows +2 −1", grepl("+2", app_row %||% "", fixed = TRUE) && grepl("−1", app_row %||% "", fixed = TRUE), gsub("\n", " | ", app_row %||% ""))
helpers_row <- ev(sprintf("document.querySelector('[data-slot=aui_turn_file][data-path=%s]')?.innerText", q(file.path(project, "R", "helpers.R"))))
chk("helpers.R row shows new +3", grepl("new", helpers_row %||% "") && grepl("+3", helpers_row %||% "", fixed = TRUE), gsub("\n", " | ", helpers_row %||% ""))
chk("no outside file in the card", !any(grepl("notes.txt", unlist(rows()), fixed = TRUE)))
ev("document.querySelector('[data-slot=aui_turn_files_more]')?.click(); true")
chk("fold opens to all 6 files", waitf("document.querySelectorAll('[data-slot=aui_turn_file]').length===6", 5))
shot("01-wide-turn-card")

# Eye on the Read card opens the Files tab with numbered lines and highlighted edits.
expand_tools(); Sys.sleep(0.5); expand_tools(); Sys.sleep(0.5)
chk("the eye shows for app.R", waitf(sprintf("!!document.querySelector(%s)", q(eye(app_r))), 15))
# 0.5.8.9043: the eye and Open in RStudio sit in the tool card's title row.
chk("the eye and Open share the card's title row", isTRUE(ev(sprintf("(()=>{const e=document.querySelector(%s);const r=e?.closest('[data-slot=tool-fallback-header-row]');return !!r&&!!r.querySelector('[data-open-file]')&&!document.querySelector('.aui-tool-file-path')})()", q(eye(app_r))))))
chk("eye for the outside-project file (Workspace)", isTRUE(ev(sprintf("!!document.querySelector(%s)", q(eye(outside))))))
chk("click the eye", click_sel(eye(app_r)))
chk("Files tab opens", waitf(files_tab_on, 10))
chk("full content with line numbers", waitf("document.querySelectorAll('[data-slot=aui_files_tab] [data-slot=aui_file_line]').length===8", 10))
line_texts <- unlist(ev("[...document.querySelectorAll('[data-slot=aui_files_tab] [data-slot=aui_file_line]')].map(e=>e.dataset.line+'='+e.textContent)"))
chk("line 3 is threshold <- 0.7", any(grepl("^3=.*threshold <- 0\\.7", line_texts)), paste(head(line_texts, 4), collapse = " ; "))
chk("opened from the Read card: no change marks", isTRUE(ev("!document.querySelector('[data-slot=aui_files_tab] [data-changed=true]')")))
# 0.5.8.9056: the path line is a breadcrumb (segments split by "/"), so check its title.
chk("Files tab header shows the full path", isTRUE(ev(sprintf("document.querySelector('[data-slot=aui_files_tab] [data-slot=aui_files_path]')?.title===%s", q(app_r)))))
reads <- probe()$reads
chk("R read app.R inside the project", any(vapply(reads, function(r) identical(r$path, app_r) && isTRUE(r$ok), logical(1))))
shot("02-wide-files-full")

# "Preview ↗" opens the diff view.
chk("click Preview ↗ for app.R", click_sel(sprintf("[data-slot=aui_turn_file][data-path=%s] [data-slot=aui_turn_file_preview]", q(app_r))))
chk("diff view shows", waitf("document.querySelector('[data-slot=aui_files_tab] button[aria-pressed=true]')?.innerText==='Changes'", 10))
waitf("document.querySelectorAll('[data-slot=aui_files_tab] [data-diff]').length>0", 10)
diff <- ev("[...document.querySelectorAll('[data-slot=aui_files_tab] [data-diff]')].map(e=>e.dataset.diff+':'+(e.lastElementChild?.textContent||'').trim())")
chk("diff removes threshold <- 0.5", "del:threshold <- 0.5" %in% unlist(diff), paste(unlist(diff), collapse = " ; "))
chk("diff adds threshold <- 0.7 and min_n <- 30", all(c("add:threshold <- 0.7", "add:min_n <- 30") %in% unlist(diff)))
chk("diff lists the removed line first", identical(head(unlist(diff), 1L), "del:threshold <- 0.5"))
shot("03-wide-files-diff")
ev("[...document.querySelectorAll('[data-slot=aui_files_tab] [role=group] button')].find(x=>x.innerText==='Source').click();true")
waitf("!!document.querySelector('[data-slot=aui_files_tab] [data-slot=aui_file_line]')", 10)
changed_lines <- unlist(ev("[...document.querySelectorAll('[data-slot=aui_files_tab] [data-changed=true]')].map(e=>+e.dataset.line)"))
chk("full content after Preview: edited lines 3-4 highlighted", identical(as.integer(changed_lines), c(3L, 4L)), paste(changed_lines, collapse = ","))
ev("[...document.querySelectorAll('[data-slot=aui_files_tab] [role=group] button')].find(x=>x.innerText==='Changes').click();true")
waitf("document.querySelectorAll('[data-slot=aui_files_tab] [data-diff]').length>0", 10)

# The file name still opens in RStudio (on_open_file -> navigateToFile recorder).
before <- length(probe()$opened)
chk("click the app.R file name", click_sel(sprintf("[data-slot=aui_turn_file][data-path=%s] [data-open-file]", q(app_r))))
chk("file name went through on_open_file", waitf(sprintf("(()=>{const p=JSON.parse(document.getElementById('probe').textContent);return p.opened.length>%d&&p.opened.at(-1).path===%s})()", before, q(app_r)), 10))
chk("file name did not change the Files view", isTRUE(ev("document.querySelector('[data-slot=aui_files_tab] button[aria-pressed=true]')?.innerText==='Changes'")))
chk("Open in RStudio ↗ also goes through on_open_file", click_sel("[data-slot=aui_files_tab] [data-slot=aui_file_open_rstudio]") &&
      waitf(sprintf("JSON.parse(document.getElementById('probe').textContent).opened.length>%d", before + 1L), 10))

# HTML: Source shows the markup, Rendered is a sandboxed iframe without scripts.
ev("window.__auiSandboxMsgs=[];window.addEventListener('message',e=>window.__auiSandboxMsgs.push(String(e.data)));true")
html <- file.path(project, "www", "index.html")
chk("open index.html preview", click_sel(sprintf("[data-slot=aui_turn_file][data-path=%s] [data-slot=aui_turn_file_preview]", q(html))))
chk("index.html offers Rendered", waitf("[...document.querySelectorAll('[data-slot=aui_files_tab] [role=group] button')].some(x=>x.innerText==='Rendered')", 10))
ev("[...document.querySelectorAll('[data-slot=aui_files_tab] [role=group] button')].find(x=>x.innerText==='Source').click();true")
chk("Source shows the HTML source", waitf("!!document.querySelector('[data-slot=aui_files_tab] [data-slot=aui_file_line]')", 10))
ev("[...document.querySelectorAll('[data-slot=aui_files_tab] [role=group] button')].find(x=>x.innerText==='Rendered').click();true")
chk("render view is a sandboxed iframe", waitf("(()=>{const f=document.querySelector('[data-slot=aui_files_tab] iframe');return !!f&&f.getAttribute('sandbox')===''})()", 10))
Sys.sleep(1.5)
chk("the HTML script did not run", identical(length(unlist(ev("window.__auiSandboxMsgs"))), 0L))
shot("04-wide-html-render")

# Recent chips (at most 4) switch the file.
for (m in c("mod_a", "mod_b", "mod_c")) click_sel(sprintf("[data-slot=aui_turn_file][data-path=%s] [data-slot=aui_turn_file_preview]", q(file.path(project, "R", paste0(m, ".R")))))
Sys.sleep(1)
recent <- ev("[...document.querySelectorAll('[data-slot=aui_file_recent]')].map(e=>e.innerText)")
chk("recent list keeps at most 4", length(recent) == 4L, paste(unlist(recent), collapse = ","))
chk("a recent chip switches the file", isTRUE(ev("(()=>{const c=[...document.querySelectorAll('[data-slot=aui_file_recent]')].find(e=>e.innerText==='index.html');if(!c)return false;c.click();return true})()")) &&
      waitf("document.querySelector('[data-slot=aui_files_tab] b')?.innerText==='index.html'", 10))

# Outside-project read is refused by R.
ev(sprintf("Shiny.setInputValue('chat_input_file_preview',{version:1,requestId:'gate-outside',threadId:'gate',path:%s,project:%s},{priority:'event'});true", q(outside), q(project)))
chk("outside-project file is read (Workspace)", waitf(sprintf("JSON.parse(document.getElementById('probe').textContent).reads.some(r=>r.path===%s&&r.ok===true)", q(outside)), 10))
ev(sprintf("Shiny.setInputValue('chat_input_file_preview',{version:1,requestId:'gate-renviron',threadId:'gate',path:%s,project:%s},{priority:'event'});true", q(file.path(dirname(outside), ".Renviron")), q(project)))
chk(".Renviron is refused as sensitive", waitf(sprintf("JSON.parse(document.getElementById('probe').textContent).reads.some(r=>r.path===%s&&r.ok===false&&r.error==='sensitive')", q(file.path(dirname(outside), ".Renviron"))), 10))

# Narrow layout (< 520 px: the drawer covers the conversation).
b$Emulation$setDeviceMetricsOverride(width = 480L, height = 900L, deviceScaleFactor = 1, mobile = FALSE)
Sys.sleep(1)
click_sel(sprintf("[data-slot=aui_turn_file][data-path=%s] [data-slot=aui_turn_file_preview]", q(app_r)))
chk("narrow: Files tab still open", waitf(files_tab_on, 10))
narrow <- ev("(()=>{const r=document.querySelector('[data-slot=aui_inspector]').getBoundingClientRect(),root=document.querySelector('.aui-root').getBoundingClientRect();return {w:r.width,vw:root.width,overflow:document.documentElement.scrollWidth>innerWidth+1}})()")
chk("narrow: drawer fills the width, no page overflow", isTRUE(narrow$w >= narrow$vw - 2) && !isTRUE(narrow$overflow), sprintf("%s/%s", narrow$w, narrow$vw))
shot("05-narrow-files-diff")
b$Emulation$clearDeviceMetricsOverride(); Sys.sleep(0.5)

# History reopen: the card shows for a finished conversation loaded from disk.
chk("History conversation opens", select("History") && waitf(has("FILE_TURN_DONE"), 20))
chk("history: end-of-turn card shows", waitf("!!document.querySelector('[data-slot=aui_turn_files]')", 15))
chk("history: the card lists 6 files", waitf("(()=>{const c=document.querySelector('[data-slot=aui_turn_files]');return !!c&&c.querySelectorAll('[data-slot=aui_turn_file]').length===3&&c.innerText.includes('Show 3 more')})()", 5))
shot("06-wide-history-card")

# 0.5.8.9008: a highlighted Markdown line is one line (tokens must not become grid cells).
readme <- file.path(project, "README.md")
ev(sprintf("(()=>{const b=document.querySelector(%s);if(b){b.scrollIntoView({block:'center'});b.click()}return !!b})()", q(eye(readme))))
# 0.5.8.9030: Markdown opens Rendered; these checks are about the highlighted Source.
waitf("document.querySelector('[data-slot=aui_files_tab]')?.innerText.includes('README.md')&&!!document.querySelector('[data-slot=aui_files_tab] [data-view=source]')", 15)
ev("document.querySelector('[data-slot=aui_files_tab] [data-view=source]')?.click();true")
chk("README.md preview opens", waitf("document.querySelector('[data-slot=aui_files_tab]')?.innerText.includes('README.md')&&document.querySelectorAll('[data-slot=aui_files_tab] [data-slot=aui_file_line]').length>=13", 15))
md <- ev("(()=>{const rows=[...document.querySelectorAll('[data-slot=aui_files_tab] [data-slot=aui_file_line]')];const lh=parseFloat(getComputedStyle(rows[0]).lineHeight)||20;return rows.map(r=>{const t=r.getBoundingClientRect();const num=r.querySelector('.linenumber,.react-syntax-highlighter-line-number');const n=num?num.getBoundingClientRect():null;return {line:Number(r.dataset.line),h:t.height,lh:lh,numTop:n?Math.round(n.top-t.top):null,numLeft:n?Math.round(n.left-t.left):null,text:r.innerText.slice(0,40)}})})()")
heights <- vapply(md, function(r) r$h / r$lh, numeric(1))
chk("README.md: short lines are one line high", all(heights[c(1, 2, 4)] < 1.6), paste(round(heights, 2), collapse = ","))
chk("README.md: line numbers sit at the top-left of their line",
    all(vapply(md, function(r) isTRUE(r$numTop <= 2) && isTRUE(r$numLeft <= 4), logical(1))),
    as.character(toJSON(lapply(md[1:3], function(r) r[c("line", "numTop", "numLeft")]), auto_unbox = TRUE)))
# 0.5.8.9009: table rows are `token table` spans; utility classes named `table` must not
# turn them into table boxes (each cell on its own line). Long lines wrap, never scroll.
chk("README.md: the table rows are highlighted as Prism table tokens",
    isTRUE(ev("document.querySelectorAll('[data-slot=aui_files_tab] [data-slot=aui_file_line] .token.table').length>=4")))
chk("README.md: every highlighted token is inline",
    isTRUE(ev("[...document.querySelectorAll('[data-slot=aui_files_tab] .token')].every(t=>getComputedStyle(t).display==='inline')")),
    paste(unique(unlist(ev("[...document.querySelectorAll('[data-slot=aui_files_tab] .token')].map(t=>getComputedStyle(t).display)"))), collapse = ","))
chk("README.md: each short table row is one line high", length(heights) >= 13 && all(heights[8:11] < 1.6),
    paste(round(heights, 2), collapse = ","))
chk("README.md: the long line wraps onto several lines", length(heights) >= 13 && heights[13] >= 2,
    if (length(heights) >= 13) round(heights[13], 2) else "missing")
chk("README.md: no sideways scrolling", isTRUE(ev("(()=>{const rows=[...document.querySelectorAll('[data-slot=aui_files_tab] [data-slot=aui_file_line]')];return rows.length>0&&rows.every(r=>r.scrollWidth<=r.clientWidth+1)})()")))
shot("07-readme-markdown")

chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) {
  cat("probe:", ev("document.getElementById('probe').textContent"), "\n")
  cat("DOM tail:", ev("document.body.innerText.slice(-2500)"), "\n")
  peer_log <- file.path(root, "peer-error.log")
  if (file.exists(peer_log)) cat("peer errors:", readLines(peer_log, warn = FALSE), sep = "\n")
  cat(tail(readLines(stderr, warn = FALSE), 40), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("FILE_PREVIEW_DONE\n")

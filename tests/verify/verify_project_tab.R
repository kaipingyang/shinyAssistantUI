# 0.5.8.9011 gate: the inspector's Project tab (file tree of the conversation's project).
# Real installed package + ClaudeAgentSDK + headless Chromium against the local fake
# Claude CLI of the file-preview gate (tests/verify/fixtures/claude_file_preview.py,
# Read / Edit / Write replay; nothing executed, no provider); temporary HOME and a
# synthetic git project with > 5000 files, one 3000-entry folder, a heavy
# node_modules, an ignored log, a credentials file and a symlink pointing outside.
# rstudioapi::navigateToFile is replaced by a recorder.
#   Rscript tests/verify/verify_project_tab.R
#   AUI_SHOTS=/tmp/aui-9011-shots Rscript tests/verify/verify_project_tab.R
# Checks: tab order (Project before Files) and wide width; one level per request,
# dirs first; heavy / ignored / dot entries hidden with a note; the 3000-entry
# folder renders only visible rows and pages with Show more; clicking a file
# previews it in Files; expansion survives tab switches; the credentials file and
# the outside link are never read; Open in RStudio; the name filter; Show hidden &
# ignored; R refuses paths outside the project; no polling while idle; a finished
# turn reloads only the folders of its changed files; Refresh; narrow layout.
# 0.5.8.9046: inline folder references in a reply: a project folder and a folder
# outside the project both become links (a credentials folder and prose do not);
# the project one opens the Project tab unfolded at it, the outside one goes to the
# Files pane (the Files pane navigation is replaced by a recorder).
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
root <- normalizePath(tempfile("project-tab-"), mustWork = FALSE); dir.create(root, mode = "0700")
root <- normalizePath(root)
project <- file.path(root, "projects", "demo_app")
outside <- file.path(root, "outside", "notes.txt")
for (d in c(file.path(project, c("R", "www", "big", "node_modules/pkg")), dirname(outside))) dir.create(d, recursive = TRUE)
writeLines(c("library(shiny)", "", "threshold <- 0.7", "min_n <- 30", "",
             "server <- function(input, output, session) {",
             "  output$n <- renderText(sum(rnorm(100) > threshold))", "}"),
           file.path(project, "R", "app.R"))
writeLines(c("<!doctype html>", "<html><body><h1>Demo app</h1></body></html>"), file.path(project, "www", "index.html"))
for (m in c("a", "b", "c")) writeLines(sprintf("mod_%s <- function() \"%s\"", m, m), file.path(project, "R", sprintf("mod_%s.R", m)))
writeLines(c("# Demo app", "", "PROJECT_README_TEXT"), file.path(project, "README.md"))
writeLines(c("*.log", "build/"), file.path(project, ".gitignore"))
writeLines("x", file.path(project, "debug.log"))
writeLines("TOKEN=not-a-real-token", file.path(project, ".Renviron"))
writeLines("module.exports = 1", file.path(project, "node_modules", "pkg", "index.js"))
stopifnot(all(file.create(file.path(project, "big", sprintf("f%04d.txt", 0:2999)))))
for (i in 0:24) {
  d <- file.path(project, "data", sprintf("d%02d", i)); dir.create(d, recursive = TRUE)
  stopifnot(all(file.create(file.path(d, sprintf("row%03d.csv", 0:99)))))
}
writeLines(c("outside the project", "PRIVATE_NOTE"), outside)
stopifnot(file.symlink(dirname(outside), file.path(project, "ext")))
dir.create(file.path(root, ".ssh"), mode = "0700")
stopifnot(system2("git", c("-C", shQuote(project), "init", "-q")) == 0L)
n_files <- length(list.files(project, recursive = TRUE, all.files = TRUE))
sessions <- c(Live = "51111111-1111-4111-8111-111111111111",
              History = "52222222-2222-4222-8222-222222222222")
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(repo, root, project, outside, port, sessions) {
  `%||%` <- function(x, y) if (is.null(x) || !length(x) || (length(x) == 1L && is.na(x))) y else x
  fixture_project <- project
  config <- file.path(root, "claude-config")
  Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config, AUI_FP_PROJECT = project,
             AUI_FP_OUTSIDE = outside, AUI_FP_PAUSE = "1", CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
             SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  options(shinyAssistantUI.claude_idle_start_delay = 0)
  bin <- file.path(root, "bin"); dir.create(bin)
  stopifnot(file.copy(file.path(repo, "tests/verify/fixtures/claude_file_preview.py"), file.path(bin, "claude")))
  Sys.chmod(file.path(bin, "claude"), "0755")
  Sys.setenv(PATH = paste(bin, Sys.getenv("PATH"), sep = .Platform$path.sep))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI); library(ClaudeAgentSDK) })
  message("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=", packageVersion("shinyAssistantUI"))
  dir <- file.path(config, "projects", gsub("[^a-zA-Z0-9]", "-", project))
  dir.create(dir, recursive = TRUE)
  rec <- function(role, content, id, parent) as.character(jsonlite::toJSON(list(
    type = role, uuid = id, parentUuid = parent, sessionId = sessions[["Live"]], cwd = project,
    timestamp = "2026-12-12T00:00:00Z", message = list(role = role, content = content)
  ), auto_unbox = TRUE, null = "null"))
  writeLines(c(rec("user", "HELLO_Live", "live-u", NULL),
               rec("assistant", list(list(type = "text", text = paste0(
                 "HISTORY_READY_Live folders: `data/d07/`, `", dirname(outside), "/`, `~/.ssh/`, `and/or`."))),
                 "live-a", "live-u")),
             file.path(dir, paste0(sessions[["Live"]], ".jsonl")))
  opened <- list(); reads <- list(); lists <- list(); panes <- list()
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
  searcher <- shinyAssistantUI:::.make_addin_workspace_search_provider(project, file.path(root, "ws-cache.rds"))
  ui <- bslib::page_fluid(tags$head(tags$link(rel = "icon", href = "data:,")),
                          assistantUIOutput("chat", height = "94vh"),
                          div(style = "display:none", textOutput("probe")))
  server <- function(input, output, session) {
    tick <- reactiveVal(0L)
    output$probe <- renderText({ tick(); as.character(jsonlite::toJSON(list(opened = opened, reads = reads, lists = lists, panes = panes), auto_unbox = TRUE, null = "null")) })
    outputOptions(output, "probe", suspendWhenHidden = FALSE)
    loader <- make_claude_session_loader(file.path(root, "session-map.rds"))
    # The same callbacks the addin passes (R/addin.R, Chat mode), with IDE calls recorded.
    api <- assistantUIServer(
      "chat", handler, persistence = "server", show_thread_list = TRUE, working_dir = project,
      on_open_file = function(path, line = NULL, ...) {
        result <- shinyAssistantUI:::.addin_open_file(path, line, project)
        tick(isolate(tick()) + 1L)
        result
      },
      file_reference_resolver = function(path, thread_id = NULL, project = NULL) {
        shinyAssistantUI:::.addin_resolve_reference(path, project %||% fixture_project)
      },
      on_reveal_file = function(path, thread_id = NULL, project = NULL) {
        # The IDE seam: record where the Files pane would go.
        result <- shinyAssistantUI:::.addin_reveal_file(path, project %||% fixture_project,
          navigate = function(dir) { panes[[length(panes) + 1L]] <<- dir; TRUE })
        tick(isolate(tick()) + 1L)
        result
      },
      file_preview_reader = function(path, thread_id = NULL, project = NULL) {
        result <- shinyAssistantUI:::.file_preview_read(path, project %||% fixture_project)
        reads[[length(reads) + 1L]] <<- list(path = path, ok = result$ok, error = result$error %||% NA)
        tick(isolate(tick()) + 1L)
        result
      },
      project_tree_reader = function(op, path = "", cursor = NULL, show_hidden = FALSE,
                                     query = NULL, thread_id = NULL, project = NULL) {
        started <- Sys.time()
        result <- if (identical(op, "search")) {
          shinyAssistantUI:::.project_tree_search(fixture_project, query %||% "", searcher,
                                                  attr(searcher, "peek_index"), show_hidden = show_hidden)
        } else {
          shinyAssistantUI:::.project_tree_list(fixture_project, path, cursor = cursor, show_hidden = show_hidden)
        }
        lists[[length(lists) + 1L]] <<- list(op = op, path = path, cursor = cursor %||% NA, query = query %||% NA,
                                             hidden = show_hidden, ok = result$ok, error = result$error %||% NA,
                                             ms = round(as.numeric(difftime(Sys.time(), started, units = "secs")) * 1000))
        tick(isolate(tick()) + 1L)
        result
      },
      on_session_load = function(session_id, thread_id, send_thread, cursor = NULL, limit = 50L, project = NULL) {
        loader(session_id, thread_id, send_thread, cursor, limit, project)
      }
    )
    session$onFlushed(function() {
      api$send_sessions(list(sessions = list(list(id = sessions[["Live"]], title = "Live", project = project))))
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
cat(sprintf("synthetic project: %d files\n", n_files))
chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
b <- ChromoteSession$new(width = 1440, height = 960)
errs <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, m$exceptionDetails$text %||% "exception"))
ev <- function(js) invisible(tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL))
waitf <- function(js, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.1) }; FALSE }
q <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
has <- function(text) sprintf("document.body.innerText.includes(%s)", q(text))
shot <- function(name) if (nzchar(shots)) writeBin(base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
probe <- function() tryCatch(fromJSON(ev("document.getElementById('probe').textContent"), simplifyVector = FALSE), error = function(e) list())
n_lists <- function() length(probe()$lists)
click_sel <- function(sel) invisible(isTRUE(ev(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return false;e.click();return true})()", q(sel)))))
row <- function(path) sprintf("[data-slot=aui_project_row][data-path=%s]", q(path))
# Rows are windowed: scroll the tree until the row is rendered (the reader stays at that place).
reveal <- function(path) {
  if (isTRUE(ev(has_row(path)))) return(TRUE)
  for (i in 0:80) {
    ev(sprintf("(()=>{const b=document.querySelector('[data-slot=aui_project_body]');b.scrollTop=%d*Math.max(100,b.clientHeight*0.8);return true})()", i))
    Sys.sleep(0.15)
    if (isTRUE(ev(has_row(path)))) return(TRUE)
    if (isTRUE(ev("(()=>{const b=document.querySelector('[data-slot=aui_project_body]');return b.scrollTop+b.clientHeight>=b.scrollHeight-2})()")) && i > 0) break
  }
  FALSE
}
waitrow <- function(path, secs = 10) {
  t <- Sys.time() + secs
  repeat { if (reveal(path)) return(TRUE); if (Sys.time() > t) return(FALSE); Sys.sleep(0.3) }
}
click_row <- function(path) reveal(path) && click_sel(row(path))
has_row <- function(path) sprintf("!!document.querySelector(%s)", q(row(path)))
tab_on <- function(tab) sprintf("document.querySelector('[data-slot=aui_inspector]')?.dataset.tab===%s", q(tab))
send <- function(text) {
  ev("document.querySelector('[contenteditable=true]').focus(); true"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
open_project_tab <- function() {
  if (!isTRUE(ev("!!document.querySelector('[data-slot=aui_inspector]')"))) click_sel("[data-slot=aui_inspector_toggle]")
  waitf("!!document.querySelector('[data-slot=aui_inspector_tab][data-tab=project]')", 10) &&
    click_sel("[data-slot=aui_inspector_tab][data-tab=project]") && waitf(tab_on("project"), 5)
}
root_names <- function() unlist(ev("[...document.querySelectorAll('[data-slot=aui_project_row]')].filter(r=>r.getAttribute('aria-level')==='1').map(r=>r.dataset.path)"))

invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d/", port))); invisible(b$Page$loadEventFired())
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
chk("Live conversation opens", waitf("(()=>{const r=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].find(x=>x.innerText.includes('Live'));const b=r?.querySelector('[data-slot=aui_thread-list-item-trigger]');if(!b)return false;b.click();return true})()", 20) &&
      waitf(has("HISTORY_READY_Live"), 20))
chk("no listing before the tab opens", n_lists() == 0L, n_lists())
chk("Project tab opens", open_project_tab())
chk("root level listed", waitrow("README.md", 15))
# 0.5.8.9051: the Project tab has its own default width (about 320 px), not the wide one.
chk("the Project tab uses its own default width", isTRUE(ev("document.querySelector('[data-slot=aui_inspector]').dataset.width==='normal'")))
names <- root_names()
chk("dirs first, then names case-insensitively", identical(names[1:5], c("big", "data", "ext", "R", "www")) || identical(names[1:4], c("big", "data", "R", "www")),
    paste(names, collapse = ","))
chk("node_modules, debug.log and .git hidden", !any(c("node_modules", "debug.log", ".git") %in% names))
chk("hidden-items note shown", isTRUE(ev("!!document.querySelector('[data-slot=aui_project_hidden_note]')")))
chk(".Renviron listed and marked sensitive", isTRUE(ev(sprintf("document.querySelector(%s)?.dataset.sensitive==='true'", q(row(".Renviron"))))))
chk("ext link marked outside", isTRUE(ev(sprintf("document.querySelector(%s)?.dataset.outside==='true'", q(row("ext"))))))
lists <- probe()$lists
chk("one request for the root only", length(lists) == 1L && identical(lists[[1]]$path, ""), length(lists))
shot("01-root")

# The 3000-entry folder: windowed rows and Show more.
t0 <- Sys.time()
click_row("big")
chk("big expands", waitrow("big/f0000.txt", 15))
ms_big <- round(as.numeric(difftime(Sys.time(), t0, units = "secs")) * 1000)
big_list <- Filter(function(x) identical(x$path, "big"), probe()$lists)
chk("expanding big renders in < 3 s", ms_big < 3000, sprintf("%d ms in the page, R lister %s ms", ms_big, big_list[[1]]$ms %||% NA))
dom_rows <- ev("document.querySelectorAll('[data-slot=aui_project_row]').length")
data_rows <- ev("+document.querySelector('[data-slot=aui_project_tree]').dataset.rows")
chk("only visible rows are in the DOM", isTRUE(dom_rows < 100) && isTRUE(data_rows > 2000), sprintf("%s DOM rows of %s", dom_rows, data_rows))
ev("(()=>{const b=document.querySelector('[data-slot=aui_project_body]');b.scrollTop=b.scrollHeight;return true})()")
chk("Show more shows 1,000 left", waitf("document.querySelector('[data-slot=aui_project_more]')?.innerText.includes('1,000 left')", 5),
    ev("document.querySelector('[data-slot=aui_project_more]')?.innerText") %||% "")
click_sel("[data-slot=aui_project_more]")
chk("second page loaded", waitf("!document.querySelector('[data-slot=aui_project_more]')&&+document.querySelector('[data-slot=aui_project_tree]').dataset.rows>3000", 10))
# Scroll to the bottom on every poll: the second page's rows can grow the tree after a single
# scroll, and reveal() steps from the top and cannot reach the end of a 3000-row folder.
chk("scrolled to the end: f2999 rendered",
    waitf(sprintf("(()=>{const b=document.querySelector('[data-slot=aui_project_body]');b.scrollTop=b.scrollHeight;return !!document.querySelector(%s)})()",
                  q(row("big/f2999.txt"))), 10))
chk("still windowed after paging", isTRUE(ev("document.querySelectorAll('[data-slot=aui_project_row]').length<100")))
more_req <- Filter(function(x) identical(x$path, "big") && identical(x$cursor, 2000L), probe()$lists)
chk("Show more asks with cursor 2000", length(more_req) == 1L)
shot("02-big-folder")
ev("document.querySelector('[data-slot=aui_project_body]').scrollTop=0;true")
chk("collapse big", click_row("big") && waitf(sprintf("!(%s)", has_row("big/f0000.txt")), 5))

# Nested folders load one level per click.
click_row("data")
chk("data expands", waitrow("data/d00", 10))
click_row("data/d03")
chk("data/d03 expands", waitrow("data/d03/row000.csv", 10))
click_row("R")
chk("R expands", waitrow("R/app.R", 10))

# Clicking a file previews it in the Files tab; Project sits before Files.
before_reads <- length(probe()$reads)
click_row("R/app.R")
chk("Files tab opens with app.R", waitf(tab_on("files"), 10) &&
      waitf("document.querySelectorAll('[data-slot=aui_files_tab] [data-slot=aui_file_line]').length===8", 10))
tabs <- unlist(ev("[...document.querySelectorAll('[data-slot=aui_inspector_tab]')].map(t=>t.dataset.tab)"))
chk("Project tab sits just before Files", identical(match("files", tabs) - match("project", tabs), 1L), paste(tabs, collapse = ","))
chk("the preview read went to R once", length(probe()$reads) == before_reads + 1L)
chk("back to the Project tab", click_sel("[data-slot=aui_inspector_tab][data-tab=project]") && waitf(tab_on("project"), 5))
chk("expansion kept across tab switches", waitrow("R/app.R", 5) && reveal("data/d03/row000.csv"))

# Credentials and outside links are never read.
before_reads <- length(probe()$reads)
click_row(".Renviron"); click_row("ext"); Sys.sleep(1)
chk(".Renviron and ext are not read", length(probe()$reads) == before_reads && isTRUE(ev(tab_on("project"))))
chk("ext is not expandable (no request)", !any(vapply(probe()$lists, function(x) identical(x$path, "ext"), logical(1))))

# Open in RStudio from a row.
before_open <- length(probe()$opened)
reveal("R/mod_a.R")
ev(sprintf("document.querySelector(%s+' [data-slot=aui_project_open_rstudio]').click();true", q(row("R/mod_a.R"))))
chk("Open in RStudio goes through on_open_file", waitf(sprintf("JSON.parse(document.getElementById('probe').textContent).opened.length>%d", before_open), 10))
chk("the open path is absolute in the project", identical(probe()$opened[[before_open + 1L]]$path, file.path(project, "R", "mod_a.R")),
    probe()$opened[[before_open + 1L]]$path %||% "")

# Name filter (workspace index).
ev("(()=>{const i=document.querySelector('[data-slot=aui_project_filter]');i.focus();return true})()")
b$Input$insertText(text = "mod_")
chk("filter lists mod_a/b/c", waitf("document.querySelectorAll('[data-slot=aui_project_search_row]').length===3", 10),
    ev("document.querySelectorAll('[data-slot=aui_project_search_row]').length"))
chk("results show the folder hint", isTRUE(ev("document.querySelector('[data-slot=aui_project_search_row]')?.innerText.includes('R')")))
click_sel("[data-slot=aui_project_search_row][data-path='R/mod_b.R']")
chk("a result previews in Files", waitf(tab_on("files"), 5) && waitf("document.querySelector('[data-slot=aui_files_tab] b')?.innerText==='mod_b.R'", 10))
click_sel("[data-slot=aui_inspector_tab][data-tab=project]")
chk("filter text survives the tab switch", waitf("document.querySelector('[data-slot=aui_project_filter]')?.value==='mod_'", 5))
ev("(()=>{const i=document.querySelector('[data-slot=aui_project_filter]');i.focus();return true})()")
b$Input$dispatchKeyEvent(type = "keyDown", key = "Escape", code = "Escape", windowsVirtualKeyCode = 27L)
b$Input$dispatchKeyEvent(type = "keyUp", key = "Escape", code = "Escape", windowsVirtualKeyCode = 27L)
chk("Escape clears the filter and shows the tree", waitf("document.querySelector('[data-slot=aui_project_filter]')?.value===''", 5) && waitrow("R/app.R", 5))
chk("the inspector stays open after Escape in the filter", isTRUE(ev("!!document.querySelector('[data-slot=aui_inspector]')")))
ev("(()=>{const i=document.querySelector('[data-slot=aui_project_filter]');i.focus();return true})()")
b$Input$insertText(text = "f0")
chk("a broad filter says the list is cut", waitf("!!document.querySelector('[data-slot=aui_project_search_note]')", 10))
ev("(()=>{const i=document.querySelector('[data-slot=aui_project_filter]');i.focus();i.select();return true})()")
b$Input$dispatchKeyEvent(type = "keyDown", key = "Escape", code = "Escape", windowsVirtualKeyCode = 27L)
b$Input$dispatchKeyEvent(type = "keyUp", key = "Escape", code = "Escape", windowsVirtualKeyCode = 27L)
waitrow("R/app.R", 5)

# Show hidden & ignored.
click_sel("[data-slot=aui_project_show_hidden]")
chk("hidden entries appear", waitrow("node_modules", 10) && waitrow("debug.log", 5) && waitrow(".git", 5))
chk("debug.log is marked ignored", isTRUE(ev(sprintf("document.querySelector(%s)?.dataset.ignored==='true'", q(row("debug.log"))))))
chk("open folders reload with the flag", waitrow("R/app.R", 10))
shot("03-show-hidden")
click_sel("[data-slot=aui_project_show_hidden]")
ev("document.querySelector('[data-slot=aui_project_body]').scrollTop=0;true")
chk("hidden entries go away again", waitf(sprintf("!(%s)", has_row("node_modules")), 10) && waitrow("README.md", 5))

# R refuses paths outside the project.
for (bad in c("../", "ext", "/etc")) {
  ev(sprintf("Shiny.setInputValue('chat_input_project_tree',{version:1,requestId:'gate-%s',threadId:'gate',op:'list',path:%s,project:%s},{priority:'event'});true",
             gsub("[^a-z]", "", bad), q(bad), q(project)))
}
Sys.sleep(1.5)
errors <- vapply(Filter(function(x) x$path %in% c("../", "ext", "/etc"), probe()$lists), function(x) as.character(x$error), character(1))
chk("outside paths are refused", identical(sort(errors), sort(c("invalid_path", "outside_project", "invalid_path"))), paste(errors, collapse = ","))

# No polling while idle.
idle_before <- n_lists(); Sys.sleep(5)
chk("no listing requests while idle (5 s)", n_lists() == idle_before, n_lists() - idle_before)

# A finished turn reloads only the folders of its changed files.
writeLines(c("fmt_pct <- function(x) {", "  sprintf(\"%.1f%%\", 100 * x)", "}"), file.path(project, "R", "helpers.R"))
chk("helpers.R is not shown before the turn", reveal("R/app.R") && !isTRUE(ev(has_row("R/helpers.R"))))
turn_before <- n_lists()
send("FILE_TURN")
chk("the turn finishes", waitf("document.querySelector('[data-slot=aui_thread-viewport]')?.innerText.includes('FILE_TURN_DONE')", 60) &&
      waitf("!document.querySelector('.aui-composer-cancel:not([disabled])')", 15))
chk("helpers.R shows without Refresh", waitrow("R/helpers.R", 10))
# The page sends one request per changed folder; helpers.R can show (R reloaded) before R has
# answered the root request. Wait for both, then settle so that an extra folder would still show.
turn_paths_now <- function() unique(vapply(probe()$lists[-seq_len(turn_before)], function(x) as.character(x$path), character(1)))
waitf_r <- function(f, secs = 10) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(f())) return(TRUE); Sys.sleep(0.2) }; FALSE }
waitf_r(function() all(c("R", "") %in% turn_paths_now()), 10); Sys.sleep(1)
turn_lists <- probe()$lists[-seq_len(turn_before)]
turn_paths <- unique(vapply(turn_lists, function(x) as.character(x$path), character(1)))
chk("only the changed folders reloaded (R, and root for www)", setequal(turn_paths, c("R", "")), paste(turn_paths, collapse = ","))
shot("04-after-turn")

# Refresh picks up files changed outside a turn.
writeLines("x", file.path(project, "NEW_AT_ROOT.md"))
click_sel("[data-slot=aui_project_refresh]")
chk("Refresh shows a new root file", waitrow("NEW_AT_ROOT.md", 10))

# 0.5.8.9046: folder references in the Live reply.
outside_dir <- dirname(outside)
dir_code <- function(path) sprintf("document.querySelector('code[data-dir-ref=%s]')", gsub("'", "\\'", q(path)))
chk("project folder reference is a link (Project tab)", waitf(sprintf(
  "(()=>{const c=%s;return !!c&&c.getAttribute('role')==='button'&&c.dataset.dirRefAction==='project'&&c.className.includes('bg-blue-500/10')&&!!c.querySelector('[data-slot=aui_dir_ref_icon]')})()",
  dir_code("data/d07/")), 15))
chk("outside folder reference is a link (Files tab)", waitf(sprintf(
  "(()=>{const c=%s;return !!c&&c.getAttribute('role')==='button'&&c.dataset.dirRefAction==='files-tab'&&c.className.includes('bg-blue-500/10')})()",
  dir_code(paste0(outside_dir, "/"))), 15))
chk("~/.ssh/ stays gray, and/or stays plain", isTRUE(ev(
  "(()=>{const cs=[...document.querySelectorAll('[data-slot=aui_thread-viewport] code')];const s=cs.find(c=>c.textContent==='~/.ssh/');const p=cs.find(c=>c.textContent==='and/or');return !!s&&s.getAttribute('role')===null&&s.dataset.dirRefCandidate==='~/.ssh/'&&!!p&&!p.hasAttribute('data-dir-ref-candidate')&&!p.hasAttribute('data-dir-ref')})()")))
click_sel("[data-slot=aui_inspector_tab][data-tab=activity]")
waitf(tab_on("activity"), 5)
ev(sprintf("%s.click(); true", dir_code("data/d07/")))
chk("clicking the project folder opens the Project tab", waitf(tab_on("project"), 10))
chk("the tree is unfolded and scrolled to data/d07", waitf(sprintf(
  "(()=>{const r=document.querySelector(%s);const b=document.querySelector('[data-slot=aui_project_body]');if(!r||!b)return false;const a=r.getBoundingClientRect(),c=b.getBoundingClientRect();return r.dataset.revealed==='true'&&a.top>=c.top&&a.bottom<=c.bottom})()",
  q(row("data/d07"))), 15))
chk("data/d07 children listed", waitrow("data/d07/row000.csv", 10))
chk("the project folder did not go to the Files pane", length(probe()$panes) == 0L)
shot("05-dir-ref-project")
# 0.5.8.9050: the outside folder's name lists it in the Files tab; RStudio's Files pane
# moves only from the hover card's "Show in Files pane".
ev(sprintf("%s.click(); true", dir_code(paste0(outside_dir, "/"))))
chk("clicking the outside folder lists it in the Files tab", waitf(tab_on("files"), 10) &&
      waitf("!!document.querySelector('[data-slot=aui_dir_list_row][data-name=\"notes.txt\"]')", 10))
chk("clicking the outside folder name did not move the Files pane", length(probe()$panes) == 0L,
    paste(unlist(probe()$panes), collapse = ","))
ev(sprintf("%s.focus(); true", dir_code(paste0(outside_dir, "/"))))
chk("the hover card offers Show in Files pane", waitf(
  "document.querySelector('[data-slot=aui_dir_ref_card_go]')?.textContent==='Show in Files pane'", 5))
click_sel("[data-slot=aui_dir_ref_card_go]")
chk("Show in Files pane goes to the Files pane",
    waitf(sprintf("JSON.parse(document.getElementById('probe').textContent).panes?.[0]===%s", q(normalizePath(outside_dir))), 10),
    paste(unlist(probe()$panes), collapse = ","))
click_sel("[data-slot=aui_inspector_tab][data-tab=project]")
chk("back on the Project tab", waitf(tab_on("project"), 5))
chk("nothing opened in the editor for folders", !any(vapply(probe()$opened, function(x) grepl("d07|outside", x$path), logical(1))))

# Narrow layout (< 520 px: the drawer covers the conversation).
b$Emulation$setDeviceMetricsOverride(width = 480L, height = 900L, deviceScaleFactor = 1, mobile = FALSE)
Sys.sleep(1)
narrow <- ev("(()=>{const r=document.querySelector('[data-slot=aui_inspector]').getBoundingClientRect(),root=document.querySelector('.aui-root').getBoundingClientRect();return {w:r.width,vw:root.width,overflow:document.documentElement.scrollWidth>innerWidth+1,rows:document.querySelectorAll('[data-slot=aui_project_row]').length}})()")
chk("narrow: drawer fills the width, rows shown, no page overflow",
    isTRUE(narrow$w >= narrow$vw - 2) && isTRUE(narrow$rows > 0) && !isTRUE(narrow$overflow), sprintf("%s/%s rows=%s", narrow$w, narrow$vw, narrow$rows))
shot("06-narrow")
b$Emulation$clearDeviceMetricsOverride(); Sys.sleep(0.5)

ms <- vapply(Filter(function(x) identical(x$op, "list"), probe()$lists), function(x) as.numeric(x$ms %||% NA), numeric(1))
cat(sprintf("R lister: %d list requests, median %.0f ms, max %.0f ms\n", length(ms), stats::median(ms, na.rm = TRUE), max(ms, na.rm = TRUE)))
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) {
  cat("probe:", substr(ev("document.getElementById('probe').textContent"), 1, 4000), "\n")
  cat("DOM tail:", ev("document.body.innerText.slice(-2500)"), "\n")
  cat(tail(readLines(stderr, warn = FALSE), 40), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("PROJECT_TAB_DONE\n")

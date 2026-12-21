# Front matter gate: a Markdown file that starts with a YAML block shows it as a muted
# YAML block in the Write tool card Preview and in the Files tab Rendered view; the body
# renders normally (no <h2>/<hr> from the --- lines); Source still has the raw text.
# Installed package + headless Chromium; synthetic project in a temporary HOME; no CLI.
#   AUI_SHOTS=~/pwb_runs/frontmatter Rscript tests/verify/verify_front_matter.R
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x) || !length(x) || is.na(x[1])) y else x
shots <- path.expand(Sys.getenv("AUI_SHOTS", ""))
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
root <- normalizePath(tempfile("front-matter-"), mustWork = FALSE); dir.create(root, mode = "0700")
root <- normalizePath(root)
project <- file.path(root, "demo"); dir.create(file.path(project, "memory"), recursive = TRUE)
note <- file.path(project, "memory", "short-answers.md")
doc <- paste0("---\nname: short-answers\ndescription: Give the conclusion first\nmetadata:\n  node_type: memory\n",
              "  type: feedback\n  modified: 2026-12-13T03:25:19.701Z\n---\n\n# Short answers\n\n",
              "Lead with one or two sentences.\n\n---\n\nDetails only when asked.\n")
writeBin(charToRaw(doc), note)
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(root, project, note, doc, port) {
  `%||%` <- function(x, y) if (is.null(x) || !length(x) || (length(x) == 1L && is.na(x))) y else x
  fixture_project <- project
  Sys.setenv(HOME = root, SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
  message("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=", packageVersion("shinyAssistantUI"))
  ui <- bslib::page_fluid(tags$head(tags$link(rel = "icon", href = "data:,")), assistantUIOutput("chat", height = "94vh"))
  server <- function(input, output, session) {
    assistantUIServer(
      "chat", working_dir = project, show_thread_list = TRUE,
      handler = function(message, on_chunk, on_done, on_tool_call, on_tool_result, ...) {
        on_tool_call("w1", "Write", args = list(file_path = note, content = doc))
        on_tool_result("w1", "File written")
        on_chunk("Saved. FM_READY")
        on_done()
      },
      file_preview_reader = function(path, thread_id = NULL, project = NULL, cursor = NULL) {
        shinyAssistantUI:::.file_preview_read(path, project %||% fixture_project, cursor = cursor)
      },
      project_tree_reader = function(op, path = "", cursor = NULL, show_hidden = FALSE, query = NULL,
                                     thread_id = NULL, project = NULL) {
        shinyAssistantUI:::.project_tree_list(project %||% fixture_project,
                                              path, cursor = cursor, show_hidden = show_hidden)
      }
    )
  }
  runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, project = project, note = note, doc = doc, port = port), supervise = TRUE,
stderr = stderr, stdout = file.path(root, "app.out"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit({ cleanup(); unlink(root, recursive = TRUE) }, add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok); cat(sprintf("[%s] %-64s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
for (i in 1:300) {
  if (!app$is_alive() || (file.exists(stderr) && any(grepl("Listening on", readLines(stderr, warn = FALSE), fixed = TRUE)))) break
  Sys.sleep(0.1)
}
cat(grep("INSTALL=", readLines(stderr, warn = FALSE), value = TRUE), sep = "\n")
if (!app$is_alive()) { cat(readLines(stderr, warn = FALSE), sep = "\n"); stop("app did not start") }
chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
b <- ChromoteSession$new(width = 1300, height = 900)
errs <- character()
invisible(b$Runtime$enable())
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, m$exceptionDetails$text %||% "exception"))
b$Runtime$consoleAPICalled(callback_ = function(m) if (identical(m$type, "error")) errs <<- c(errs, "console.error"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
q <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
shot <- function(name) if (nzchar(shots)) writeBin(base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
click_sel <- function(sel) isTRUE(ev(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return false;e.scrollIntoView({block:'center'});e.click();return true})()", q(sel))))
# Front matter block present, body heading present, no <h2>/<hr> made from the block.
fm_ok <- function(scope) sprintf(paste0(
  "(()=>{const a=document.querySelector(%s);if(!a)return false;const f=a.querySelector('[data-slot=aui_front_matter]');",
  "return !!f&&f.innerText.includes('type: feedback')&&a.querySelector('h1')?.textContent==='Short answers'&&",
  "!a.querySelector('h2')&&a.querySelectorAll('hr').length===1})()"), q(scope))

invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d/", port), timeout_ = 60)); invisible(b$Page$loadEventFired(timeout_ = 60))
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
invisible(click_sel(".aui-lexical-input[contenteditable='true']")); Sys.sleep(0.3)
invisible(b$Input$insertText(text = "go")); Sys.sleep(0.2)
invisible(b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L))
invisible(b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L))
chk("reply arrives", waitf("document.body.innerText.includes('FM_READY')", 20))
chk("Write card Preview: YAML block, body h1, no h2, only the body's hr", waitf(fm_ok("[data-markdown-preview=true]"), 10))
chk("front matter uses the YAML highlighter", isTRUE(ev("!!document.querySelector('[data-markdown-preview] [data-slot=aui_front_matter] [data-syntax-highlighter=prism]')")))
invisible(ev("document.querySelector('[data-markdown-preview]')?.scrollIntoView({block:'center'});true")); Sys.sleep(0.4)
shot("01-write-card-preview")
chk("Write card Source keeps the raw --- lines", isTRUE(ev(paste0(
  "(()=>{const r=document.querySelector('[data-arg-view=markdown]');const s=[...r.querySelectorAll('button')].find(x=>x.innerText.trim()==='Source');",
  "s.click();return true})()"))) &&
    waitf("(()=>{const s=document.querySelector('[data-markdown-source]');return !!s&&s.innerText.startsWith('---')&&!s.querySelector('[data-slot=aui_front_matter]')})()", 5))

# Files tab: open the note from the Project tab.
if (!isTRUE(ev("!!document.querySelector('[data-slot=aui_inspector]')"))) invisible(click_sel("[data-slot=aui_inspector_toggle]"))
row <- function(p) sprintf("[data-slot=aui_project_row][data-path=%s]", q(p))
opened <- waitf("!!document.querySelector('[data-slot=aui_inspector_tab][data-tab=project]')", 10) &&
  click_sel("[data-slot=aui_inspector_tab][data-tab=project]") &&
  waitf(sprintf("!!document.querySelector(%s)", q(row("memory"))), 10) && click_sel(row("memory")) &&
  waitf(sprintf("!!document.querySelector(%s)", q(row("memory/short-answers.md"))), 10) &&
  click_sel(row("memory/short-answers.md")) &&
  waitf("document.querySelector('[data-slot=aui_inspector]')?.dataset.tab==='files'", 10)
chk("open the note in the Files tab", opened, if (!opened) paste(ev(paste0(
  "JSON.stringify({toggle:!!document.querySelector('[data-slot=aui_inspector_toggle]'),",
  "tabs:[...document.querySelectorAll('[data-slot=aui_inspector_tab]')].map(t=>t.dataset.tab),",
  "rows:[...document.querySelectorAll('[data-slot=aui_project_row]')].map(r=>r.dataset.path)})")), collapse = "") else "")
chk("Files tab Rendered: YAML block, body h1, no h2, only the body's hr", waitf(fm_ok("[data-slot=aui_files_markdown]"), 15))
Sys.sleep(0.4); shot("02-files-tab-rendered")
chk("no page errors", !length(errs), paste(unique(errs), collapse = " | "))
if (length(fail)) { cat("FAILED:", paste(fail, collapse = "; "), "\n"); quit(status = 1) }
cat("ALL PASS\n")

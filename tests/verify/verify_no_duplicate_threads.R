# Plan 208 gate: a chat started in the page and the catalog entry for the same
# conversation show as ONE sidebar row, even after the catalog is pushed again
# while the page stays open (the duplicate showed the start of the first message
# and the AI title side by side). Plan 209: blank "New chat" rows do not pile up
# across project switches, pushes and "New chat" clicks.
# Real installed addin (Workspace mode) + ClaudeAgentSDK + headless Chromium
# against a local fake Claude CLI (tests/verify/fixtures/claude_plan208.py);
# temporary HOME and CLAUDE_CONFIG_DIR, no provider, nothing executed.
#   Rscript tests/verify/verify_no_duplicate_threads.R
#   AUI_SHOTS=/tmp/plan208-shots Rscript tests/verify/verify_no_duplicate_threads.R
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
project <- normalizePath(".")
root <- normalizePath(tempfile("plan208-"), mustWork = FALSE); dir.create(root, mode = "0700")
proj_a <- file.path(root, "project-a"); proj_b <- file.path(root, "project-b")
dir.create(proj_a); dir.create(proj_b)
config <- file.path(root, "claude-config")
existing <- "11111111-1111-4111-8111-111111111111"
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
python_bin <- dirname(path.expand("~/claude_code/bin/python"))
app <- callr::r_bg(function(project, root, proj_a, proj_b, config, existing, port, python_bin) {
  Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config, AUI_P208_ROOT = root,
             CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
             SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  stopifnot(file.copy(file.path(project, "tests/verify/fixtures/claude_plan208.py"), file.path(root, "claude")))
  Sys.chmod(file.path(root, "claude"), "0755")
  Sys.setenv(PATH = paste(root, python_bin, Sys.getenv("PATH"), sep = .Platform$path.sep))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI); library(ClaudeAgentSDK) })
  dir <- file.path(config, "projects", gsub("[^a-zA-Z0-9]", "-", proj_a))
  dir.create(dir, recursive = TRUE)
  rec <- function(role, content, id, parent) as.character(jsonlite::toJSON(list(
    type = role, uuid = id, parentUuid = parent, sessionId = existing, cwd = proj_a,
    timestamp = "2026-12-01T00:00:00Z", message = list(role = role, content = content)
  ), auto_unbox = TRUE, null = "null"))
  writeLines(c(rec("user", "EXISTING_QUESTION", "e-u", NULL),
               rec("assistant", list(list(type = "text", text = "EXISTING_REPLY")), "e-a", "e-u")),
             file.path(dir, paste0(existing, ".jsonl")))
  # The fake CLI is wired directly: select the proxy-free backend (as other addin gates do).
  stopifnot(shinyAssistantUI:::.write_addin_backend("copilot"))
  shinyAssistantUI:::.write_addin_settings(list(autoStartCopilotApi = FALSE))
  app <- shinyAssistantUI:::.claude_chat_app(
    project = proj_a, workspace = TRUE, workspace_projects = c(proj_a, proj_b), prewarm = FALSE,
    options = ClaudeAgentOptions(
      cli_path = file.path(root, "claude"), permission_mode = "default",
      permission_prompt_tool_name = "stdio", include_partial_messages = TRUE
    )
  )
  runApp(app, host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(project = project, root = root, proj_a = proj_a, proj_b = proj_b, config = config,
               existing = existing, port = port, python_bin = python_bin),
supervise = TRUE, stderr = stderr, stdout = file.path(root, "app.out"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit({ cleanup(); unlink(root, recursive = TRUE) }, add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok); cat(sprintf("[%s] %-66s %s\n", if (ok) "PASS" else "FAIL", name, paste(detail, collapse = " ")))
  if (!ok) fail <<- c(fail, name)
}
for (i in 1:600) {
  if (!app$is_alive() || (file.exists(stderr) && any(grepl("Listening on", readLines(stderr, warn = FALSE), fixed = TRUE)))) break
  Sys.sleep(0.1)
}
if (!app$is_alive()) stop(paste(readLines(stderr, warn = FALSE), collapse = "\n"))
b <- ChromoteSession$new(width = 1300, height = 900)
errs <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, m$exceptionDetails$exception$description %||% m$exceptionDetails$text))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
js <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
has <- function(text) sprintf("document.body.innerText.includes(%s)", js(text))
shot <- function(name) if (nzchar(shots)) writeBin(base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
# Rows (active + archived) for the new conversation, by title.
rows_js <- "(()=>[...document.querySelectorAll('[data-slot=aui_thread-list-item],[data-slot=aui_thread-list-archived-item]')].map(e=>(e.querySelector('[data-slot=aui_thread-list-item-title]')?.textContent||e.textContent).trim()).filter(t=>t.includes('FIRST_QUESTION')||t.includes('AI Summary Title')))()"
rows <- function() unlist(ev(rows_js)) %||% character()
active_rows <- function() unlist(ev("(()=>[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].map(e=>e.querySelector('[data-slot=aui_thread-list-item-title]')?.textContent.trim()).filter(t=>t&&(t.includes('FIRST_QUESTION')||t.includes('AI Summary Title'))))()")) %||% character()
archived_has <- function(title) isTRUE(ev(sprintf("!!document.querySelector('[data-slot=aui_thread-list-archived]')?.textContent.includes(%s)", js(title))))
expand_archived <- function() ev("(()=>{const h=document.querySelector('[data-slot=aui_thread-list-archived] [data-slot=aui_workspace-project-header][aria-expanded=false]');if(h)h.click();return true})()")
archived_rows <- function() unlist(ev("(()=>[...document.querySelectorAll('[data-slot=aui_thread-list-archived-item]')].map(e=>e.textContent.trim()).filter(t=>t.includes('FIRST_QUESTION')||t.includes('AI Summary Title')))()")) %||% character()
click <- function(expression, secs = 10) {
  if (!waitf(sprintf("(()=>{const e=%s;if(!e)return false;const r=e.getBoundingClientRect();return r.width>0&&r.height>0})()", expression), secs)) return(FALSE)
  p <- fromJSON(ev(sprintf("(()=>{const e=%s;e.scrollIntoView({block:'center'});const r=e.getBoundingClientRect();return JSON.stringify({x:r.left+r.width/2,y:r.top+r.height/2})})()", expression)))
  b$Input$dispatchMouseEvent(type = "mouseMoved", x = p$x, y = p$y)
  for (type in c("mousePressed", "mouseReleased"))
    b$Input$dispatchMouseEvent(type = type, x = p$x, y = p$y, button = "left", clickCount = 1L)
  TRUE
}
item <- function(title) sprintf("[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].find(e=>e.querySelector('[data-slot=aui_thread-list-item-title]')?.textContent.trim()===%s)", js(title))
menu <- function(title, label) {
  click(sprintf("(%s)?.querySelector('[data-slot=aui_thread-list-item-more]')", item(title))) &&
    click(sprintf("[...document.querySelectorAll('[data-slot=aui_thread-list-item-more-item]')].find(e=>e.textContent.trim()===%s)", js(label)))
}
send <- function(text) {
  ev("document.querySelector('.aui-lexical-input[contenteditable=true]').focus(); true"); Sys.sleep(0.3)
  b$Input$insertText(text = text); Sys.sleep(0.3)
  for (type in c("keyDown", "keyUp"))
    b$Input$dispatchKeyEvent(type = type, key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
set_dir <- function(path) ev(sprintf("Shiny.setInputValue('chat_input_set_working_dir',{path:%s,ts:Date.now()},{priority:'event'});true", js(path)))
push_again <- function() {
  # Switching project and back pushes the catalog twice while the page stays open.
  set_dir(proj_b); Sys.sleep(2.5); set_dir(proj_a); Sys.sleep(3)
}
peer <- function() {
  path <- file.path(root, "peer-events.jsonl")
  if (!file.exists(path)) return(list())
  lapply(readLines(path, warn = FALSE), fromJSON)
}
transcripts <- function() list.files(file.path(config, "projects", gsub("[^a-zA-Z0-9]", "-", proj_a)), pattern = "\\.jsonl$")
open_page <- function() {
  b$Page$navigate(sprintf("http://127.0.0.1:%d/", port), wait_ = FALSE)
  tryCatch(b$Page$loadEventFired(timeout_ = 90), error = function(e) NULL)
  waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 60) &&
    waitf(has("EXISTING_QUESTION"), 30)
}

# 0) Plan 209: blank "New chat" rows never pile up. The page opens on one blank
#    chat; project switches, catalog pushes and "New chat" on a blank chat add
#    no rows, and leaving a blank chat drops it.
blank_rows <- function() as.integer(ev("[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].filter(e=>e.querySelector('[data-slot=aui_thread-list-item-title]')?.textContent.trim()==='New chat').length") %||% -1L)
new_in <- function(name) click(sprintf("[...document.querySelectorAll('[data-slot=aui_workspace-project-new]')].find(e=>e.getAttribute('aria-label')==='New chat in %s')", name))
chk("addin opens with the existing session listed", open_page())
chk("the page opens on one blank chat", blank_rows() == 1L, blank_rows())
for (i in 1:3) push_again()
chk("switching project and back 3 times adds no blank row", blank_rows() == 1L, blank_rows())
chk("New chat in project-a on a blank chat", new_in("project-a")); Sys.sleep(1)
chk("New chat on a blank chat in the same project adds no row", blank_rows() == 1L, blank_rows())
chk("New chat in project-b", new_in("project-b")); Sys.sleep(1.5)
chk("the blank chat left in project-a is dropped", blank_rows() == 1L, blank_rows())
chk("open the existing chat", click(item("EXISTING_QUESTION"))); Sys.sleep(1.5)
chk("leaving the blank chat drops it", blank_rows() == 0L, blank_rows())
push_again()
chk("no blank row comes back after another push", blank_rows() == 0L, blank_rows())
shot("00-no-blank-rows")

# 1) A new chat gets its first reply.
chk("New chat", click("[...document.querySelectorAll('[data-slot=aui_workspace-project-new]')].find(e=>e.getAttribute('aria-label')==='New chat in project-a')"))
Sys.sleep(1)
send("FIRST_QUESTION about one row")
chk("first reply arrives", waitf(has("REPLY_1"), 60))
Sys.sleep(1.5)
chk("one row before the catalog is pushed again", length(rows()) == 1L, rows())
shot("01-before-push")

# 2) The catalog is pushed again while the page is open: still one row, AI title.
push_again()
r <- rows()
chk("one row after the catalog is pushed again", length(r) == 1L, r)
chk("the row shows the session title", identical(r, "AI Summary Title"), r)
chk("the open thread keeps its messages", waitf(has("REPLY_1"), 5) && waitf(has("FIRST_QUESTION about one row"), 5))
shot("02-after-push-one-row")

# 3) Continuing the chat stays in the same session and the same row.
send("SECOND_QUESTION")
chk("second reply arrives", waitf(has("REPLY_2"), 60))
users <- Filter(function(e) identical(e$kind, "user"), peer())
sids <- unique(vapply(users, `[[`, character(1), "session"))
chk("both turns went to one session", length(users) == 2L && length(sids) == 1L, sids)
push_again()
chk("still one row after continuing and another push", length(rows()) == 1L, rows())
chk("no history reload replaced the live thread", waitf(has("REPLY_2"), 5) && waitf(has("FIRST_QUESTION about one row"), 5))
shot("03-after-continue")

# 4) Archive and unarchive by the row; the mark persists across a reload.
chk("archive from the row menu", menu("AI Summary Title", "Archive"))
Sys.sleep(1.5)
expand_archived(); Sys.sleep(0.5)
chk("the row moved to the archive area", length(active_rows()) == 0L && archived_has("AI Summary Title"))
push_again(); expand_archived(); Sys.sleep(0.5)
chk("archived row stays single after a push", length(rows()) == 1L && length(active_rows()) == 0L, rows())
chk("reload keeps it archived (stored under the session)", open_page() && waitf("!!document.querySelector('[data-slot=aui_thread-list-archived]')", 15) &&
      { expand_archived(); Sys.sleep(0.8); length(active_rows()) == 0L && archived_has("AI Summary Title") && length(rows()) == 1L }, rows())
shot("04-archived-after-reload")
chk("unarchive", click("document.querySelector('[data-slot=aui_thread-list-unarchive]')"))
Sys.sleep(1.5)
chk("reload shows it active again", open_page() && waitf(sprintf("!!(%s)", item("AI Summary Title")), 15) && length(rows()) == 1L, rows())

# 5) A new chat deleted right after its first reply removes the session on disk.
before <- transcripts()
chk("New chat (2)", click("[...document.querySelectorAll('[data-slot=aui_workspace-project-new]')].find(e=>e.getAttribute('aria-label')==='New chat in project-a')"))
Sys.sleep(1)
send("FIRST_QUESTION delete me")
chk("reply in the second chat", waitf(has("REPLY_1"), 60))
Sys.sleep(1.5)
created <- setdiff(transcripts(), before)
chk("the second chat wrote one transcript", length(created) == 1L, created)
# Push once so the second chat is adopted (one row, its AI title), then delete
# from that row: the request carries the local thread id.
push_again()
chk("the second chat is one row with its session title",
    waitf(sprintf("!!(%s)", item("AI Title Delete")), 10) &&
      length(unlist(ev("[...document.querySelectorAll('[data-slot=aui_thread-list-item-title]')].map(e=>e.textContent).filter(t=>t.includes('delete me')||t.includes('AI Title Delete'))"))) == 1L)
chk("menu Delete", menu("AI Title Delete", "Delete"))
chk("confirm Delete", click("document.querySelector('[data-confirm-delete]')"))
ok_gone <- FALSE
for (i in 1:50) { if (!length(intersect(created, transcripts()))) { ok_gone <- TRUE; break }; Sys.sleep(0.2) }
chk("deleting by the new chat removed its session transcript", ok_gone, transcripts())
push_again()
chk("the deleted chat does not come back", !waitf(sprintf("!!(%s)", item("AI Title Delete")), 3))
chk("the first conversation is still one row", length(rows()) == 1L, rows())
chk("at most one blank row after chats come and go", blank_rows() <= 1L, blank_rows())
shot("05-after-delete")

# 6) A reload lists each conversation once (unchanged behaviour).
chk("reload lists one row", open_page() && waitf(sprintf("!!(%s)", item("AI Summary Title")), 15) && length(rows()) == 1L, rows())
chk("reload shows at most one blank row", blank_rows() <= 1L, blank_rows())
chk("no page exceptions", !length(errs), errs)
if (length(fail)) {
  cat("app stderr tail:\n", tail(readLines(stderr, warn = FALSE), 30), sep = "\n")
  cat("FAILED:", paste(fail, collapse = "; "), "\n"); quit(status = 1L, save = "no")
}
cat("ALL PASS verify_no_duplicate_threads\n")

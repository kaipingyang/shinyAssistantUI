# 0.5.8.9020 gate: files touched in a turn. Real installed package + ClaudeAgentSDK +
# headless Chromium against a local fake Claude CLI (tests/verify/fixtures/claude_turn_files.py)
# in a temporary HOME with a synthetic git project; no provider, no real tool runs,
# nothing opened in an IDE (rstudioapi::navigateToFile is replaced by a recorder).
#   Rscript tests/verify/verify_turn_files.R
#   AUI_SHOTS=/tmp/aui-9020-shots Rscript tests/verify/verify_turn_files.R
# A fake `git` on PATH logs every call and forwards to the real git; while the file
# $HOME/slow-git exists `git status` sleeps 5 s first.
# Checks: after a turn with Edit/Write + Bash the card lists the Edit/Write files and the
# file the command changed (git once: status + diff), counts from git, Edit/Write files
# not listed twice; 2-3 files use one row each with "Changed by commands"; the background
# agent's Write joins the card under its name, which then folds (top 3 + "Show 1 more",
# tags); inline references: changed-dot, eye opens the Files preview, hover card says
# "not changed this turn", unconfirmed text stays grey, "Mentioned, not changed" chips;
# a turn without Bash runs no git; slow git: "not checked" + Check now within the 3 s
# budget, then Check now finds the change; narrow layout; 0.5.8.9033: a file outside
# the project with a long absolute path keeps +N −N and Preview ↗ inside the card and
# on the file name's line, with the drawer open (chat ~700 px) and closed, the path
# shortened in the middle (file name kept, full path on hover); 0.5.8.9038: "Show N
# more" at the bottom of the chat (1440 px and a width that shortens the new row),
# logged frame by frame: the new rows' text is final from the first frame and the card
# top moves at most 1 px; 0.5.8.9041: git gets 2 s here (option
# shinyAssistantUI.turn_files_git_timeout) and one retry 2 s later, so slow git reports
# "timed out twice" near 6 s; a Bash turn that writes docs/x.png into the folder
# .gitignore ignores and newdir/report.csv into a new untracked folder lists both
# (found from the paths the turn named, by mtime): x.png tagged binary with Preview,
# report.csv new +2; neither is under "Mentioned, not changed"; the Files preview of the
# png has "Show in Files pane" (no Open in RStudio) and it shows the docs folder;
# 0 page exceptions.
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
real_git <- unname(Sys.which("git"))
stopifnot(nzchar(real_git))
root <- normalizePath(tempfile("turn-files-"), mustWork = FALSE); dir.create(root, mode = "0700")
root <- normalizePath(root)
project <- file.path(root, "projects", "demo_app")
dir.create(file.path(project, "R"), recursive = TRUE)
writeLines(c("library(shiny)", "threshold <- 0.5", "server <- function(input, output) NULL"), file.path(project, "R", "app.R"))
writeLines(c("a <- 1", "b <- 2", "c <- 3"), file.path(project, "R", "utils.R"))
writeLines(c("settings <- list(n = 1)"), file.path(project, "R", "old.R"))
writeLines("docs/", file.path(project, ".gitignore"))
g <- function(...) stopifnot(system2(real_git, c("-C", shQuote(project), ...), stdout = FALSE, stderr = FALSE) == 0L)
g("init", "-q"); g("config", "user.email", "gate@example.com"); g("config", "user.name", "gate")
g("add", "."); g("commit", "-q", "-m", "init")
Sys.setFileTime(list.files(project, recursive = TRUE, full.names = TRUE), Sys.time() - 3600)
# 0.5.8.9033: a file outside the project, deep under the fixture HOME (long path).
long_file <- file.path(root, ".claude", "projects", "-data-proj-workspace-users-team-member-shinyAssistantUI",
                       "memory", "local-r-no-ide-ipc.md")
dir.create(dirname(long_file), recursive = TRUE)
writeLines(c("# note", "old line"), long_file)
git_log <- file.path(root, "git-calls.log")
slow_flag <- file.path(root, "slow-git")
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(repo, root, project, port, real_git, git_log, slow_flag, long_file) {
  `%||%` <- function(x, y) if (is.null(x) || !length(x) || (length(x) == 1L && is.na(x))) y else x
  fixture_project <- project
  config <- file.path(root, "claude-config")
  Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config, AUI_TF_PROJECT = project, AUI_TF_LONG_FILE = long_file,
             CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
             SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  options(shinyAssistantUI.claude_idle_start_delay = 0, shinyAssistantUI.turn_files_git_timeout = 2)
  bin <- file.path(root, "bin"); dir.create(bin)
  stopifnot(file.copy(file.path(repo, "tests/verify/fixtures/claude_turn_files.py"), file.path(bin, "claude")))
  writeLines(c("#!/bin/sh", sprintf("printf '%%s\\n' \"$*\" >> '%s'", git_log),
               sprintf("case \" $* \" in *' status '*) if [ -e '%s' ]; then sleep 5; fi ;; esac", slow_flag),
               sprintf("exec '%s' \"$@\"", real_git)), file.path(bin, "git"))
  Sys.chmod(file.path(bin, c("claude", "git")), "0755")
  Sys.setenv(PATH = paste(bin, Sys.getenv("PATH"), sep = .Platform$path.sep))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI); library(ClaudeAgentSDK) })
  message("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=", packageVersion("shinyAssistantUI"))
  opened <- list()
  revealed <- list()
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
    output$probe <- renderText({ tick(); as.character(jsonlite::toJSON(list(opened = opened, revealed = revealed), auto_unbox = TRUE, null = "null")) })
    outputOptions(output, "probe", suspendWhenHidden = FALSE)
    # The same callbacks the addin passes (R/addin.R), with the IDE call recorded.
    assistantUIServer(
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
        shinyAssistantUI:::.file_preview_read(path, project %||% fixture_project)
      },
      on_reveal_file = function(path, thread_id = NULL, project = NULL) {
        result <- shinyAssistantUI:::.addin_reveal_file(path, project %||% fixture_project, navigate = function(dir) {
          revealed[[length(revealed) + 1L]] <<- dir
          TRUE
        })
        tick(isolate(tick()) + 1L)
        result
      },
      turn_files_checker = function(since, exclude = character(), thread_id = NULL, project = NULL, on_done,
                                    candidates = character(), on_partial = NULL) {
        started <- Sys.time()
        message(sprintf("TURN_FILES_CANDIDATES %s", paste(candidates, collapse = " ")))
        shinyAssistantUI:::.turn_files_check(project %||% fixture_project, since = since, exclude = exclude,
          candidates = candidates,
          on_partial = function(result) {
            message(sprintf("TURN_FILES_PARTIAL files=%d", length(result$files)))
            on_partial(result)
          },
          on_done = function(result) {
            message(sprintf("TURN_FILES_CHECK status=%s files=%d elapsed_ms=%s wall_ms=%.0f",
                            result$status, length(result$files), result$elapsedMs %||% NA,
                            1000 * as.numeric(difftime(Sys.time(), started, units = "secs"))))
            on_done(result)
          })
      }
    )
  }
  runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(repo = repo, root = root, project = project, port = port, real_git = real_git,
               git_log = git_log, slow_flag = slow_flag, long_file = long_file),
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
has <- function(text) sprintf("document.querySelector('[data-slot=aui_thread-viewport]')?.innerText.includes(%s)", q(text))
shot <- function(name) if (nzchar(shots)) writeBin(base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
click_sel <- function(sel) isTRUE(ev(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return false;e.scrollIntoView({block:'center'});e.click();return true})()", q(sel))))
send <- function(text) {
  ev("document.querySelector('[contenteditable=true]').focus(); true"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
idle <- function(secs = 30) waitf("!document.querySelector('.aui-composer-cancel:not([disabled])')", secs)
git_calls <- function() if (file.exists(git_log)) readLines(git_log, warn = FALSE) else character()
checks <- function() grep("TURN_FILES_CHECK", readLines(stderr, warn = FALSE), value = TRUE)
card <- "document.querySelector('[data-slot=aui_turn_files]')"
rows <- function() ev(sprintf("[...(%s?.querySelectorAll('[data-slot=aui_turn_file]')??[])].map(r=>r.dataset.source+':'+r.dataset.path.replace(%s,''))", card, q(paste0(project, "/"))))
row_text <- function(rel) ev(sprintf("document.querySelector('[data-slot=aui_turn_file][data-path=%s]')?.innerText", q(file.path(project, rel)))) %||% ""

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))

# ── Turn 1: Edit + Write + Bash (command change) + background agent ──────────
send("TURN_FILES")
chk("the reply finishes", waitf(has("TURN_FILES_DONE"), 60) && idle())
chk("the card appears", waitf(sprintf("!!%s", card), 10))
chk("command check finished", waitf(sprintf("%s?.querySelector('[data-slot=aui_turn_files_foot]')?.dataset.check==='ok'", card), 10),
    paste(checks(), collapse = " | "))
r1 <- unlist(rows())
chk("3 files: own Edit/Write, then the command change",
    identical(r1, c("edit:R/app.R", "edit:R/new.R", "command:R/utils.R")), paste(r1, collapse = ","))
chk("2-3 files: one row each (layout rows)", isTRUE(ev(sprintf("%s.dataset.layout==='rows'", card))))
chk("section header Changed by commands",
    isTRUE(ev(sprintf("%s.querySelector('[data-slot=aui_turn_files_group][data-kind=command]')?.innerText.trim().toLowerCase()==='changed by commands'", card))))
chk("utils.R counts from git: +1 -2", grepl("+1", row_text("R/utils.R"), fixed = TRUE) && grepl("−2", row_text("R/utils.R"), fixed = TRUE),
    gsub("\n", " | ", row_text("R/utils.R")))
chk("new.R from Write is listed once, as new", sum(grepl("R/new.R", r1, fixed = TRUE)) == 1L && grepl("new", row_text("R/new.R")))
foot <- ev(sprintf("%s.querySelector('[data-slot=aui_turn_files_foot]').innerText", card)) %||% ""
chk("footer names git status and its time", grepl("git status at the end of the turn \\([0-9.]+ s\\)", foot), foot)
calls <- git_calls()
# 0.5.8.9041: plus one `ls-files` for the named paths (in parallel with status).
git_kind <- function(calls) sub("^.*core\\.untrackedCache=true ([a-z-]+).*$", "\\1", calls)
chk("git ran once: status, diff --numstat, ls-files for the named paths",
    length(calls) == 3L && setequal(git_kind(calls), c("status", "diff", "ls-files")) &&
      any(grepl("--no-optional-locks .*status --porcelain=v1 -z$", calls)) &&
      any(grepl("diff --numstat -z --no-renames HEAD -- R/utils.R$", calls)),
    paste(calls, collapse = " | "))
shot("01-turn-rows")

# Inline references.
ref <- function(path) sprintf("[data-slot=aui_file_ref]:has(code[data-file-ref=%s])", q(path))
chk("R/app.R reference is confirmed and marked changed",
    waitf(sprintf("document.querySelector(%s)?.dataset.turnChanged==='true'&&!!document.querySelector(%s+' code.aui-file-ref-changed')", q(ref("R/app.R")), q(ref("R/app.R"))), 10))
chk("R/old.R reference is confirmed, not marked", waitf(sprintf("!!document.querySelector(%s)&&!document.querySelector(%s)?.dataset.turnChanged", q(ref("R/old.R")), q(ref("R/old.R"))), 10))
chk("nope/missing.R stays grey code", isTRUE(ev("!!document.querySelector('code[data-file-ref-candidate=\"nope/missing.R\"]')")))
# 0.5.9.9009: the background agent's completion wakes the CLI for a turn of its own,
# shown as running; meanwhile the turn's card and footer are hidden and the reply
# text moves, and they come back when that turn ends (about 1-4 s after the user's
# turn). Hover the references once the agent's file has joined the card and the
# reference has kept its place for 2 s.
chk("the CLI turn after the agent ends",
    waitf(sprintf("!!%s?.querySelector('[data-slot=aui_turn_file][data-source=agent]')", card), 40) && idle())
ref_place_js <- sprintf("(()=>{const e=document.querySelector(%s+' code');const r=e?.getBoundingClientRect();return r?Math.round(r.left)+','+Math.round(r.top)+','+document.querySelector('[data-slot=aui_thread-viewport]').scrollHeight:''})()", q(ref("R/old.R")))
place <- ""; same <- 0L; t_end <- Sys.time() + 20
while (Sys.time() < t_end && same < 4L) {
  Sys.sleep(0.5); now_place <- ev(ref_place_js) %||% ""
  same <- if (nzchar(now_place) && identical(now_place, place)) same + 1L else 0L
  place <- now_place
}
chk("the reply keeps its place after the CLI turn", same >= 4L, place)
eye_old <- sprintf("%s [data-slot=aui_file_ref_eye]", ref("R/old.R"))
chk("the eye is hidden until hover", isTRUE(ev(sprintf("getComputedStyle(document.querySelector(%s)).opacity==='0'", q(eye_old)))))
ev(sprintf("document.querySelector(%s+' code').scrollIntoView({block:'center'});true", q(ref("R/old.R"))))
Sys.sleep(1)  # the viewport scrolls smoothly; measure after it settles
pos_js <- sprintf("(()=>{const e=document.querySelector(%s+' code');const r=e.getBoundingClientRect();const x=r.left+Math.min(8,r.width/2),y=r.top+r.height/2;const hit=document.elementFromPoint(x,y);return {x:x,y:y,hit:!!hit&&e.contains(hit)}})()", q(ref("R/old.R")))
pos <- ev(pos_js)
b$Input$dispatchMouseEvent(type = "mouseMoved", x = pos$x - 30, y = pos$y)
b$Input$dispatchMouseEvent(type = "mouseMoved", x = pos$x, y = pos$y)
chk("hover shows the eye", waitf(sprintf("getComputedStyle(document.querySelector(%s)).opacity==='1'", q(eye_old)), 5),
    as.character(toJSON(pos, auto_unbox = TRUE)))
chk("hover card: path and not changed this turn",
    waitf("(()=>{const c=document.querySelector('[data-slot=aui_file_ref_card]');return !!c&&c.innerText.includes('old.R')&&c.innerText.includes('not changed this turn')&&c.innerText.includes('Open in RStudio')})()", 5))
shot("02-hover-card")
chk("hover card Open in RStudio goes through on_open_file", click_sel("[data-slot=aui_file_ref_card_open]") &&
      waitf(sprintf("JSON.parse(document.getElementById('probe').textContent).opened.some(o=>o.path===%s)", q(file.path(project, "R", "old.R"))), 10))
pos <- ev(pos_js)
b$Input$dispatchMouseEvent(type = "mouseMoved", x = pos$x - 30, y = pos$y)
b$Input$dispatchMouseEvent(type = "mouseMoved", x = pos$x, y = pos$y)
waitf(sprintf("getComputedStyle(document.querySelector(%s)).opacity==='1'", q(eye_old)), 5)
chk("the eye opens the Files preview", click_sel(eye_old) &&
      waitf("document.querySelector('[data-slot=aui_inspector]')?.dataset.tab==='files'&&document.querySelector('[data-slot=aui_files_tab]')?.innerText.includes('settings <- list')", 10))
chk("clicking the name still opens in RStudio (not the preview)",
    click_sel(sprintf("%s code", ref("R/app.R"))) &&
      waitf(sprintf("JSON.parse(document.getElementById('probe').textContent).opened.some(o=>o.path===%s)", q(file.path(project, "R", "app.R"))), 10))
chk("Mentioned, not changed: old.R chip only",
    identical(unlist(ev("[...document.querySelectorAll('[data-slot=aui_turn_mention]')].map(e=>e.innerText)")), "old.R"))

# The background agent's Write joins the card after the turn, then the card folds.
chk("agent file joins the card", waitf(sprintf("!!%s?.querySelector('[data-slot=aui_turn_file][data-source=agent]')", card), 40))
idle()
chk("4 files fold: top 3 + Show 1 more", waitf(sprintf("%s?.dataset.layout==='folded'&&%s.querySelectorAll('[data-slot=aui_turn_file]').length===3&&%s.innerText.includes('Show 1 more')", card, card, card), 5),
    paste(unlist(rows()), collapse = ","))
chk("folded: header totals name the agent and command shares",
    isTRUE(ev(sprintf("%s.innerText.includes('4 files changed')&&%s.innerText.includes('1 by agent')&&%s.innerText.includes('1 by commands')", card, card, card))))
# 0.5.8.9038: Show N more paints each new row once and the card stays where it is.
# Frame log, with the chat scrolled to the bottom (the thread follows the bottom there):
# one snapshot before the click, then 10 animation frames after it. Each snapshot has
# the card top (window px), the viewport scrollTop and every new row's name text and
# width. "Show fewer" is logged the same way for comparison.
ev_await <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE, awaitPromise = TRUE)$result$value,
                                  error = function(e) NULL)
to_bottom <- function() {
  ev("(()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');v.scrollTo({top:v.scrollHeight,behavior:'instant'});return true})()")
  Sys.sleep(0.8)
  ev("(()=>{const v=document.querySelector('[data-slot=aui_thread-viewport]');return {overflow:v.scrollHeight-v.clientHeight,gap:v.scrollHeight-v.clientHeight-v.scrollTop}})()")
}
record_frames <- function() ev_await(sprintf("new Promise(done=>{const card=%s,v=document.querySelector('[data-slot=aui_thread-viewport]');
  const btn=card.querySelector('[data-slot=aui_turn_files_more]');
  const seen=new Set([...card.querySelectorAll('[data-slot=aui_turn_file]')].map(r=>r.dataset.path));
  const snap=()=>({top:+card.getBoundingClientRect().top.toFixed(1),scrollTop:+v.scrollTop.toFixed(1),
    rows:[...card.querySelectorAll('[data-slot=aui_turn_file]')].filter(r=>!seen.has(r.dataset.path)).map(r=>{
      const n=r.querySelector('[data-slot=aui_turn_file_name]');
      return {file:r.dataset.path.split('/').pop(),text:n?n.textContent:null,w:n?+n.getBoundingClientRect().width.toFixed(1):null}})});
  const frames=[snap()];btn.click();
  const tick=()=>{frames.push(snap());if(frames.length<11)requestAnimationFrame(tick);else done(frames)};
  requestAnimationFrame(tick)})", card))
print_frames <- function(label, frames, bottom) {
  cat(sprintf("frames %s (overflow=%s gap=%s):\n", label, bottom$overflow %||% NA, bottom$gap %||% NA))
  for (i in seq_along(frames)) {
    f <- frames[[i]]
    rows_txt <- vapply(f$rows, function(r) sprintf("%s=\"%s\"(%s)", r$file, r$text %||% "", r$w %||% NA), "")
    cat(sprintf("  %-6s top=%7.1f scrollTop=%7.1f %s\n", if (i == 1L) "before" else sprintf("f%d", i - 1L),
                f$top, f$scrollTop, paste(rows_txt, collapse = " ")))
  }
}
check_expand_frames <- function(label, frames) {
  after <- frames[-1L]
  ok_frames <- length(after) >= 5L
  texts <- lapply(after, function(f) vapply(f$rows, function(r) paste(r$file, r$text %||% ""), ""))
  stable <- ok_frames && length(texts[[1L]]) > 0L && all(vapply(texts, identical, TRUE, texts[[1L]]))
  chk(sprintf("%s: new rows' text does not change after frame 1", label), stable,
      paste(unique(unlist(texts)), collapse = " | "))
  moved <- if (ok_frames) max(abs(vapply(after, function(f) f$top, 0) - frames[[1L]]$top)) else NA
  chk(sprintf("%s: card top moves at most 1 px", label), ok_frames && moved <= 1, sprintf("max move %s px", moved))
}
set_frame_width <- function(w) { b$Emulation$setDeviceMetricsOverride(width = as.integer(w), height = 960L, deviceScaleFactor = 1, mobile = FALSE); Sys.sleep(1) }
# A tight width: the agent row's name column about 10 px, so the hidden command row
# (shorter tag, ~22 px wider) has to shorten R/utils.R. Found from the visible rows
# before the click.
agent_name_w <- function() ev(sprintf("%s.querySelector('[data-slot=aui_turn_file][data-source=agent] [data-open-file]')?.getBoundingClientRect().width", card))
tight_width <- function() {
  lo <- 320; hi <- 1440  # the name column narrows with the page once the chat column does
  for (i in 1:8) {
    w <- round((lo + hi) / 2)
    set_frame_width(w)
    nw <- agent_name_w()
    if (!is.numeric(nw)) break
    if (abs(nw - 10) <= 4) break
    if (nw > 10) hi <- w else lo <- w
  }
  cat(sprintf("tight width %s px: agent name column %s px\n", w, agent_name_w() %||% NA))
  w
}
for (w in c(1440L, -1L)) {
  if (w < 0) w <- tight_width() else set_frame_width(w)
  bottom <- to_bottom()
  expand_frames <- record_frames()
  print_frames(sprintf("Show more @%dpx", w), expand_frames, bottom)
  check_expand_frames(sprintf("Show more @%dpx", w), expand_frames)
  Sys.sleep(0.8)
  bottom <- to_bottom()
  print_frames(sprintf("Show fewer @%dpx", w), record_frames(), bottom)
  Sys.sleep(0.8)
}
set_frame_width(1440L)  # clearDeviceMetricsOverride() would return to chromote's default window
click_sel("[data-slot=aui_turn_files_more]")
chk("expanded: 4 rows, agent tagged test-writer", waitf(sprintf("%s.querySelectorAll('[data-slot=aui_turn_file]').length===4", card), 5) &&
      isTRUE(ev(sprintf("%s.querySelector('[data-slot=aui_turn_file][data-source=agent] [data-slot=aui_turn_file_tag]')?.innerText==='test-writer'", card))))
chk("agent row: tests/test-new.R new +3", grepl("new", row_text("tests/test-new.R")) && grepl("+3", row_text("tests/test-new.R"), fixed = TRUE),
    gsub("\n", " | ", row_text("tests/test-new.R")))
chk("no git for the agent's follow-up (no new Bash)", length(git_calls()) == 3L, paste(git_calls(), collapse = " | "))
shot("03-turn-folded")

# ── Turn 2: slow git → not checked + Check now ──────────────────────────────
writeLines("1", slow_flag)
t_end <- NULL
send("TURN_SLOW")
chk("slow turn finishes", waitf(has("TURN_SLOW_DONE"), 60) && idle())
t_end <- Sys.time()
last_card <- "[...document.querySelectorAll('[data-slot=aui_turn_files]')].at(-1)"
chk("slow git: still running after the first timeout (trying again)",
    waitf(sprintf("%s?.querySelector('[data-slot=aui_turn_files_foot]')?.dataset.check==='retrying'", last_card), 6) &&
      grepl("git status is still running", ev(sprintf("%s.querySelector('[data-slot=aui_turn_files_foot]').innerText", last_card)) %||% "", fixed = TRUE))
chk("slow git: footer says not checked after the second timeout",
    waitf(sprintf("%s?.querySelector('[data-slot=aui_turn_files_foot]')?.dataset.check==='timeout'", last_card), 10),
    sprintf("%.1f s after the turn", as.numeric(difftime(Sys.time(), t_end, units = "secs"))))
slow_foot <- ev(sprintf("%s.querySelector('[data-slot=aui_turn_files_foot]').innerText", last_card)) %||% ""
chk("slow git: wording and Check now", grepl("Bash ran 1 command. git status timed out twice", slow_foot, fixed = TRUE) &&
      grepl("Check now", slow_foot, fixed = TRUE), slow_foot)
chk("slow git: the Edit file is still listed", isTRUE(ev(sprintf("!!%s.querySelector('[data-slot=aui_turn_file][data-source=edit]')", last_card))))
shot("04-slow-git")
unlink(slow_flag)
chk("Check now finds the command change", click_sel("[data-slot=aui_turn_files_check_now]") &&
      waitf(sprintf("%s?.querySelector('[data-slot=aui_turn_files_foot]')?.dataset.check==='ok'&&!!%s.querySelector('[data-slot=aui_turn_file][data-source=command]')", last_card, last_card), 10))
cat("checks:\n"); cat(checks(), sep = "\n")
timeout_line <- grep("status=timeout", checks(), value = TRUE)
chk("timed-out check: 2 s + 2 s wait + 2 s, about 6 s", length(timeout_line) == 1L &&
      as.numeric(sub(".*wall_ms=([0-9.]+).*", "\\1", timeout_line)) < 7600, timeout_line)

# Narrow layout.
b$Emulation$setDeviceMetricsOverride(width = 480L, height = 900L, deviceScaleFactor = 1, mobile = FALSE)
Sys.sleep(1)
narrow <- ev(sprintf("(()=>{const c=%s;c.scrollIntoView({block:'center'});const d=c.querySelector('.aui-turn-dir');return {overflow:document.documentElement.scrollWidth>innerWidth+1,dir:d?getComputedStyle(d).display:'none'}})()", last_card))
chk("narrow: no page overflow, path column hidden", !isTRUE(narrow$overflow) && identical(narrow$dir, "none"), as.character(toJSON(narrow, auto_unbox = TRUE)))
shot("05-narrow")
b$Emulation$clearDeviceMetricsOverride()

# ── Turn 3 (0.5.8.9033): one file outside the project, long absolute path ────
send("TURN_LONG")
chk("long-path turn finishes", waitf(has("TURN_LONG_DONE"), 60) && idle())
long_row <- sprintf("[...document.querySelectorAll('[data-slot=aui_turn_files]')].at(-1)?.querySelector('[data-slot=aui_turn_file][data-path=%s]')", q(long_file))
chk("long path: single-line card for the outside file", waitf(sprintf("%s?.dataset.layout==='single'", long_row), 10))
# Card, name, counts and Preview ↗ rectangles; the name's shown text and hover title.
long_geom <- function() ev(sprintf("(()=>{const r=%s;if(!r)return null;r.scrollIntoView({block:'center'});
  const box=e=>{if(!e)return null;const b=e.getBoundingClientRect();return {l:b.left,r:b.right,t:b.top,b:b.bottom}};
  const name=r.querySelector('[data-open-file]'),p=r.querySelector('[data-slot=aui_turn_file_preview]'),d=r.querySelector('[data-slot=aui_turn_file_delta]');
  const v=document.querySelector('[data-slot=aui_thread-viewport]');
  return {chat:v?v.clientWidth:null,card:box(r),name:box(name),preview:box(p),delta:box(d),
    shown:r.querySelector('[data-slot=aui_turn_file_name]')?.textContent,title:name?.title,delta_text:d?.innerText}})()", long_row))
inside <- function(x, card) !is.null(x) && !is.null(card) && x$l >= card$l - 0.5 && x$r <= card$r + 0.5 && x$t >= card$t - 0.5 && x$b <= card$b + 0.5
same_line <- function(x, y) !is.null(x) && !is.null(y) && abs((x$t + x$b) / 2 - (y$t + y$b) / 2) < (y$b - y$t) / 2
check_long <- function(label) {
  Sys.sleep(0.8)
  g <- long_geom()
  detail <- sprintf("chat=%s shown=%s", g$chat %||% NA, g$shown %||% NA)
  chk(sprintf("%s: Preview ↗ inside the card", label), inside(g$preview, g$card), detail)
  chk(sprintf("%s: +1 −1 inside the card", label), inside(g$delta, g$card) && grepl("+1", g$delta_text %||% "", fixed = TRUE) &&
        grepl("−1", g$delta_text %||% "", fixed = TRUE), g$delta_text %||% "")
  chk(sprintf("%s: Preview ↗ and the counts on the file name's line", label), same_line(g$preview, g$name) && same_line(g$delta, g$name))
  chk(sprintf("%s: name keeps the file name, full path on hover", label),
      endsWith(g$shown %||% "", "/local-r-no-ide-ipc.md") && identical(g$title, long_file) &&
        (identical(g$shown, long_file) || grepl("…", g$shown %||% "", fixed = TRUE)), detail)
  g
}
# clearDeviceMetricsOverride() returns to chromote's default window, not 1440 px: set it.
set_width <- function(w) { b$Emulation$setDeviceMetricsOverride(width = as.integer(w), height = 960L, deviceScaleFactor = 1, mobile = FALSE); Sys.sleep(1) }
set_width(1440)
ev("document.querySelector('[data-slot=aui_inspector_close]')?.click(); true")
chk("drawer closed at 1440 px", waitf("!document.querySelector('[data-slot=aui_inspector]')", 5))
closed <- check_long("drawer closed")
chk("drawer closed: the long path is shortened in the middle", grepl("…", closed$shown %||% "", fixed = TRUE), closed$shown %||% "")
shot("06-long-path-closed")
chk("long path: Preview ↗ opens the drawer", click_sel(sprintf("[data-path=%s] [data-slot=aui_turn_file_preview]", q(long_file))) &&
      waitf("document.querySelector('[data-slot=aui_inspector]')?.dataset.tab==='files'", 10))
Sys.sleep(0.8)
# Size the page so the chat column next to the open drawer is about 700 px.
page_w <- 1440
for (i in 1:3) {
  chat_w <- ev("document.querySelector('[data-slot=aui_thread-viewport]').clientWidth")
  if (!is.numeric(chat_w) || abs(chat_w - 700) <= 20) break
  page_w <- page_w + 700 - chat_w
  set_width(page_w)
}
opened_g <- check_long("drawer open")
chk("drawer open: drawer shown next to the chat", isTRUE(ev("document.querySelector('[data-slot=aui_inspector]')?.dataset.mode==='push'")),
    ev("document.querySelector('[data-slot=aui_inspector]')?.dataset.mode") %||% "")
chk("drawer open: chat column about 700 px", is.numeric(opened_g$chat) && abs(opened_g$chat - 700) <= 40,
    sprintf("chat=%s page=%s", opened_g$chat %||% NA, page_w))
chk("drawer open: no page overflow", !isTRUE(ev("document.documentElement.scrollWidth>innerWidth+1")))
shot("07-long-path-drawer")
b$Emulation$clearDeviceMetricsOverride()

# ── Turn 4 (0.5.8.9041): command output git does not list ───────────────────
send("TURN_PNG")
chk("png turn finishes", waitf(has("TURN_PNG_DONE"), 60) && idle())
png_card <- "[...document.querySelectorAll('[data-slot=aui_turn_files]')].at(-1)"
chk("png turn: command check finished", waitf(sprintf("%s?.querySelector('[data-slot=aui_turn_files_foot]')?.dataset.check==='ok'", png_card), 15),
    paste(tail(checks(), 1), collapse = ""))
png_rows <- unlist(ev(sprintf("[...(%s?.querySelectorAll('[data-slot=aui_turn_file]')??[])].map(r=>r.dataset.source+':'+r.dataset.path.replace(%s,''))",
                              png_card, q(paste0(project, "/")))))
chk("png turn: docs/x.png (ignored) and newdir/report.csv (untracked folder) by command",
    setequal(png_rows, c("command:docs/x.png", "command:newdir/report.csv")), paste(png_rows, collapse = ","))
chk("png turn: x.png is tagged binary, without line counts",
    grepl("binary", row_text("docs/x.png"), fixed = TRUE) && !grepl("+[0-9]", row_text("docs/x.png")),
    gsub("\n", " | ", row_text("docs/x.png")))
chk("png turn: report.csv is new +2", grepl("new", row_text("newdir/report.csv")) && grepl("+2", row_text("newdir/report.csv"), fixed = TRUE),
    gsub("\n", " | ", row_text("newdir/report.csv")))
png_foot <- ev(sprintf("%s.querySelector('[data-slot=aui_turn_files_foot]').innerText", png_card)) %||% ""
chk("png turn: footer says ignored files came from modification time", grepl("by modification time", png_foot, fixed = TRUE), png_foot)
mention_text <- ev(sprintf("%s.querySelector('[data-slot=aui_turn_mentions]')?.innerText ?? ''", png_card)) %||% ""
chk("png turn: changed files are not under Mentioned, not changed",
    !grepl("x.png", mention_text, fixed = TRUE) && !grepl("report.csv", mention_text, fixed = TRUE), mention_text)
x_png <- file.path(project, "docs", "x.png")
chk("png turn: Preview ↗ opens the png in the Files tab",
    click_sel(sprintf("[data-slot=aui_turn_file][data-path=%s] [data-slot=aui_turn_file_preview]", q(x_png))) &&
      waitf("document.querySelector('[data-slot=aui_inspector]')?.dataset.tab==='files'&&!!document.querySelector('[data-slot=aui_inspector] img')", 10))
chk("png preview header: Show in Files pane, no Open in RStudio",
    waitf("!!document.querySelector('[data-slot=aui_inspector] [data-slot=aui_file_reveal]')", 5) &&
      !isTRUE(ev("!!document.querySelector('[data-slot=aui_inspector] [data-slot=aui_file_open_rstudio]')")),
    ev("document.querySelector('[data-slot=aui_inspector] [data-slot=aui_file_reveal]')?.innerText") %||% "")
shot("08-png-preview")
probe_value <- function() tryCatch(fromJSON(ev("document.getElementById('probe')?.innerText") %||% "{}"), error = function(e) list())
chk("Show in Files pane navigates to the png's folder, nothing opened in the editor",
    click_sel("[data-slot=aui_inspector] [data-slot=aui_file_reveal]") &&
      waitf(sprintf("(document.getElementById('probe')?.innerText??'').includes(%s)", q(file.path(project, "docs"))), 10) &&
      !any(grepl("x.png", unlist(probe_value()$opened), fixed = TRUE)),
    ev("document.getElementById('probe')?.innerText") %||% "")
cat(grep("TURN_FILES_CANDIDATES", readLines(stderr, warn = FALSE), value = TRUE), sep = "\n")

chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) {
  cat("DOM tail:", ev("document.querySelector('[data-slot=aui_thread-viewport]')?.innerText.slice(-2500)"), "\n")
  peer_log <- file.path(root, "peer-error.log")
  if (file.exists(peer_log)) cat("peer errors:", readLines(peer_log, warn = FALSE), sep = "\n")
  cat(tail(readLines(stderr, warn = FALSE), 40), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("TURN_FILES_DONE_GATE\n")

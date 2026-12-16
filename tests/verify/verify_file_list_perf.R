# 0.5.8.9055 perf gate: render time of the drawer's file lists, before and after the
# file tiles (tiles, dates, sort header, context menu). Same app as verify_project_tab.R
# (installed package, fake Claude CLI tests/verify/fixtures/claude_file_preview.py,
# temporary HOME, no provider). Measured in the page with performance.now() from the
# click to the frame after the target row exists:
#   - Project tab: expand a 2000-entry folder (first = R listing + render; again = render
#     only, the listing is kept), median of 5;
#   - Files tab: list a 500-entry folder outside the project (first = R + render; again =
#     switch Project -> Files, which mounts the 500 rows again), median of 5.
# Prints PERF lines; fails only when a measurement cannot be taken or a page error occurs.
#   Rscript tests/verify/verify_file_list_perf.R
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
for (d in c(file.path(project, c("R", "big")), dirname(outside))) dir.create(d, recursive = TRUE)
writeLines("x <- 1", file.path(project, "R", "app.R"))
writeLines(c("# Demo app"), file.path(project, "README.md"))
stopifnot(all(file.create(file.path(project, "big", sprintf("f%04d.txt", 0:1999)))))
# 500 entries outside the project: 40 folders and 460 files of mixed types.
exts <- c("R", "Rmd", "qmd", "py", "md", "csv", "json", "yml", "js", "ts", "html", "css", "sql", "sh",
          "txt", "log", "png", "pdf", "rds", "zip", "unknown")
for (i in 0:39) dir.create(file.path(dirname(outside), sprintf("dir%02d", i)))
stopifnot(all(file.create(file.path(dirname(outside), sprintf("f%03d.%s", 0:458, rep_len(exts, 459))))))
writeLines(c("outside the project"), outside)
stopifnot(system2("git", c("-C", shQuote(project), "init", "-q")) == 0L)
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
                 "HISTORY_READY_Live folder: `", dirname(outside), "/`."))),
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
ev <- function(js) invisible(tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL))
evp <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE, awaitPromise = TRUE, timeout_ = 40)$result$value,
                             error = function(e) NA_real_)
waitf <- function(js, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.1) }; FALSE }
q <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
has <- function(text) sprintf("document.body.innerText.includes(%s)", q(text))
click_sel <- function(sel) invisible(isTRUE(ev(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return false;e.click();return true})()", q(sel)))))
row <- function(path) sprintf("[data-slot=aui_project_row][data-path=%s]", q(path))
tab_on <- function(tab) sprintf("document.querySelector('[data-slot=aui_inspector]')?.dataset.tab===%s", q(tab))
# Click `click` (a selector, or a JS expression giving the element), then resolve with the
# ms until the frame after `want` holds (want = JS boolean expression).
measure <- function(click, want, secs = 20) {
  as.numeric(evp(sprintf(
    "new Promise((res)=>{const el=%s;if(!el){res(-1);return;}const t0=performance.now();const end=t0+%d;el.click();const tick=()=>{if(%s){requestAnimationFrame(()=>res(performance.now()-t0));return;}if(performance.now()>end){res(-1);return;}requestAnimationFrame(tick)};tick();})",
    click, secs * 1000L, want)))
}
sel <- function(s) sprintf("document.querySelector(%s)", q(s))
fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok); cat(sprintf("[%s] %-60s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d/", port))); invisible(b$Page$loadEventFired())
chk("page opens", waitf("!!document.querySelector('[contenteditable=true]')", 40))
chk("Live conversation opens", waitf("(()=>{const r=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].find(x=>x.innerText.includes('Live'));const b=r?.querySelector('[data-slot=aui_thread-list-item-trigger]');if(!b)return false;b.click();return true})()", 20) &&
      waitf(has("HISTORY_READY_Live"), 20))
if (!isTRUE(ev("!!document.querySelector('[data-slot=aui_inspector]')"))) click_sel("[data-slot=aui_inspector_toggle]")
waitf("!!document.querySelector('[data-slot=aui_inspector_tab][data-tab=project]')", 10)
click_sel("[data-slot=aui_inspector_tab][data-tab=project]")
chk("Project tab lists the root", waitf(tab_on("project"), 5) && waitf(sprintf("!!%s", sel(row("big"))), 15))
Sys.sleep(1)
child <- sprintf("!!%s", sel(row("big/f0000.txt")))
first_tree <- measure(sel(row("big")), child)
tree <- numeric()
for (i in 1:5) {
  Sys.sleep(0.4)
  measure(sel(row("big")), sprintf("!%s", child))
  Sys.sleep(0.4)
  tree <- c(tree, measure(sel(row("big")), child))
}
chk("Project tab: 2000-entry folder measured", first_tree > 0 && all(tree > 0), paste(round(tree), collapse = ","))
rows_total <- ev("+document.querySelector('[data-slot=aui_project_tree]').dataset.rows")
cat(sprintf("PERF project_expand_2000 first_ms=%.0f again_median_ms=%.0f again_ms=%s tree_rows=%s dom_rows=%s\n",
            first_tree, stats::median(tree), paste(round(tree), collapse = ","), rows_total,
            ev("document.querySelectorAll('[data-slot=aui_project_row]').length")))
outside_dir <- dirname(outside)
dir_code <- sprintf("document.querySelector('code[data-dir-ref=%s]')", gsub("'", "\\'", q(paste0(outside_dir, "/"))))
chk("outside folder reference is a link", waitf(sprintf("%s?.dataset.dirRefAction==='files-tab'", dir_code), 15))
list_row <- "!!document.querySelector('[data-slot=aui_dir_list_row][data-name=\"f000.R\"]')"
first_files <- measure(dir_code, list_row)
files <- numeric()
for (i in 1:5) {
  click_sel("[data-slot=aui_inspector_tab][data-tab=project]"); waitf(tab_on("project"), 5); Sys.sleep(0.4)
  files <- c(files, measure(sel("[data-slot=aui_inspector_tab][data-tab=files]"), list_row))
}
n_files <- ev("document.querySelectorAll('[data-slot=aui_dir_list_row]').length")
chk("Files tab: 500-entry folder measured", first_files > 0 && all(files > 0) && identical(as.integer(n_files), 500L),
    sprintf("%s rows", n_files))
cat(sprintf("PERF files_list_500 first_ms=%.0f again_median_ms=%.0f again_ms=%s rows=%s\n",
            first_files, stats::median(files), paste(round(files), collapse = ","), n_files))
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) {
  cat(tail(readLines(stderr, warn = FALSE), 40), sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("FILE_LIST_PERF_DONE\n")

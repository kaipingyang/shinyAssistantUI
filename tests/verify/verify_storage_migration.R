#!/usr/bin/env Rscript
# Plan 176 / OPT-014 — browser gate for the unified HOME storage layout.
#
# Builds an OLD-layout temporary HOME (~/.claude_addin: settings, projects,
# recent dirs, Kiro + Claude ids in one archived.rds, session map), points
# SHINYASSISTANTUI_HOME at a temp parent folder and launches the real Kiro addin
# shell from the INSTALLED package with a fake `kiro-cli` (local ACP peer, no
# network / model / credentials). Checks in headless Chromium:
#   1. the UI is usable immediately (composer mounts, a turn streams) while the
#      background migration has not finished yet (layout.json absent at mount)
#   2. history + archive + saved settings are visible from the old layout
#   3. switching the Kiro permission mode writes kiro/settings.json
#   4. the background migration completes (layout.json complete, MIGRATED.txt,
#      old folder intact, archive split claude/ vs kiro/)
#   5. after a relaunch (new process -> new layout) history, archive, density
#      and favourites are still there and the Kiro permission mode survived
#   6. 0 console errors / exceptions / window errors; every child reaped
#
# Run from the repo root after `npm run build && R CMD INSTALL .`:
#   Rscript tests/verify/verify_storage_migration.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })

repo <- normalizePath(".", mustWork = TRUE)
peer <- file.path(repo, "tests", "testthat", "fixtures", "fake_kiro_peer.R")
if (!file.exists(peer)) stop("Run from the repository root (fake_kiro_peer.R not found).")
source(file.path(repo, "tests", "verify", "ide_isolation.R"))
source(file.path(repo, "tests", "verify", "window_error_capture.R"))
source(file.path(repo, "tests", "verify", "owned_process_cleanup.R"))
source(file.path(repo, "tests", "verify", "browser_nav.R"))
register_owned_process_cleanup()
port <- as.integer(Sys.getenv("AUI_STORAGE_MIGRATION_PORT", httpuv::randomPort()))
# The migration starts this many seconds after the app serves (onStart). It must stay
# pending until the page has mounted, also on a busy pod (page mount took > 6 s there,
# OPT-054), so the window is wide; step 4 waits for completion with its own timeout.
migration_delay <- Sys.getenv("AUI_STORAGE_MIGRATION_DELAY", "30")

root <- tempfile("aui-storage-migration-")
home <- file.path(root, "home"); bin <- file.path(root, "bin")
parent <- file.path(home, ".shinyassistantui")
sessions <- file.path(root, "kiro-sessions"); project <- file.path(root, "proj-storage")
other <- file.path(root, "proj-favourite")
for (d in c(home, bin, sessions, project, other)) dir.create(d, recursive = TRUE)
project <- normalizePath(project); other <- normalizePath(other)
old <- file.path(home, ".claude_addin"); dir.create(old)

rscript <- file.path(R.home("bin"), "Rscript")
writeLines(c(
  "#!/bin/sh",
  # OPT-022 probe answers (a current v3 CLI); never a real update.
  "case \"$1 $2\" in",
  "  '--version '*) echo 'kiro-cli 3.7.1'; exit 0 ;;",
  "  'acp --help') echo '      --agent-engine <ENGINE>'; exit 0 ;;",
  "  'update --check') echo 'You are on the latest version'; exit 0 ;;",
  "  update*) exit 1 ;;",
  "esac",
  sprintf("R_LIBS=%s; export R_LIBS", shQuote(paste(.libPaths(), collapse = ":"))),
  sprintf("exec %s --vanilla %s", shQuote(rscript), shQuote(peer))
), file.path(bin, "kiro-cli"))
Sys.chmod(file.path(bin, "kiro-cli"), "0755")

header <- function(id, cwd, updated, title) {
  writeLines(toJSON(list(
    session_id = id, cwd = cwd, created_at = updated, updated_at = updated,
    title = title, session_created_reason = "subagent", session_state = list(version = "v1")
  ), auto_unbox = TRUE, pretty = TRUE), file.path(sessions, paste0(id, ".json")))
}
header("kiro-store-a", project, "2026-11-20T10:00:00Z", "Storage history alpha")
header("kiro-store-b", project, "2026-11-21T10:00:00Z", "Storage archived beta")

# Old layout, written with the installed package's own transactional writer.
env <- c(HOME = home, SHINYASSISTANTUI_HOME = parent, SHINYASSISTANTUI_KIRO_SESSIONS_DIR = sessions)
callr::r(function(env, project, other, old) {
  do.call(Sys.setenv, as.list(env))
  ns <- asNamespace("shinyAssistantUI")
  stopifnot(ns$.transact_addin_setting("composerDensity", 0, "comfortable")$ok)
  saveRDS(c(project, other), file.path(old, "projects.rds"))
  saveRDS(c(project), file.path(old, "recent_dirs.rds"))
  saveRDS(list(thread_x = "claude-session-x"), file.path(old, "session_map.rds"))
  saveRDS(setNames(list(c("kiro-store-b", "claude-archived-1")), project),
          file.path(old, "archived.rds"))
}, args = list(env = env, project = project, other = other, old = old))
old_snapshot <- tools::md5sum(list.files(old, full.names = TRUE, recursive = TRUE))

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-62s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}

launch <- function(tag) {
  out <- file.path(root, paste0(tag, ".out")); err <- file.path(root, paste0(tag, ".err"))
  proc <- callr::r_bg(function(project, port, env, bin, delay) {
    do.call(Sys.setenv, as.list(env))
    Sys.setenv(PATH = paste(bin, Sys.getenv("PATH"), sep = ":"),
               SHINYASSISTANTUI_STORAGE_MIGRATION_DELAY = delay)
    suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
    app <- shinyAssistantUI:::.claude_chat_app(project, prewarm = FALSE, backend = "kiro")
    shiny::runApp(app, host = "127.0.0.1", port = port, launch.browser = FALSE)
  }, args = list(project = project, port = port, env = env, bin = bin, delay = migration_delay),
  stdout = out, stderr = err)
  for (i in 1:160) {
    if (!proc$is_alive()) break
    if (file.exists(err) && any(grepl("Listening on", readLines(err, warn = FALSE)))) break
    Sys.sleep(0.25)
  }
  if (!proc$is_alive()) {
    cat(tail(readLines(err, warn = FALSE), 30), sep = "\n")
    stop("storage gate app failed to boot (", tag, ")")
  }
  list(proc = proc, err = err)
}

app <- launch("first")
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app$proc)

chromote::set_chrome_args(unique(c(chromote::default_chrome_args(),
                                   "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
b <- ChromoteSession$new(width = 1100, height = 900)
console_errors <- character()
b$Runtime$enable()
b$Runtime$consoleAPICalled(callback_ = function(m) {
  if (identical(m$type, "error")) console_errors <<- c(console_errors, "console.error")
})
b$Runtime$exceptionThrown(callback_ = function(m) console_errors <<- c(console_errors, "exception"))
window_errors <- capture_browser_window_errors(b, stage = function() "storage-migration")

val <- function(js) {
  r <- b$Runtime$evaluate(js, returnByValue = TRUE)
  if (!is.null(r$exceptionDetails)) stop(r$exceptionDetails$text)
  r$result$value
}
waitf <- function(js, timeout = 30, interval = 0.15) {
  deadline <- Sys.time() + timeout
  repeat {
    if (isTRUE(tryCatch(val(js), error = function(e) FALSE))) return(TRUE)
    if (Sys.time() >= deadline) return(FALSE)
    Sys.sleep(interval)
  }
}
wait_file <- function(predicate, timeout = 60) {
  deadline <- Sys.time() + timeout
  while (!isTRUE(tryCatch(predicate(), error = function(e) FALSE)) && Sys.time() < deadline)
    Sys.sleep(0.25)
  isTRUE(tryCatch(predicate(), error = function(e) FALSE))
}
click_sel <- function(sel, index = 0L) {
  p <- val(sprintf(paste0(
    "(function(){const e=document.querySelectorAll(%s)[%d];if(!e)return null;",
    "e.scrollIntoView({block:'center'});const r=e.getBoundingClientRect();",
    "return JSON.stringify({x:r.left+Math.min(20,r.width/2),y:r.top+r.height/2})})()"),
    toJSON(sel, auto_unbox = TRUE), as.integer(index)))
  if (is.null(p)) return(FALSE)
  p <- fromJSON(p)
  b$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
  b$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
  TRUE
}
composer <- ".aui-lexical-input[contenteditable='true']"
body_has <- function(text) sprintf("document.body.innerText.includes(%s)", toJSON(text, auto_unbox = TRUE))
archived_has <- function(text) sprintf(
  "(document.querySelector('[data-slot=aui_thread-list-archived]')?.textContent||'').includes(%s)",
  toJSON(text, auto_unbox = TRUE))
send <- function(text) {
  click_sel(composer); Sys.sleep(0.3)
  b$Input$insertText(text = text); Sys.sleep(0.3)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
layout_complete <- function() isTRUE(fromJSON(file.path(parent, "layout.json"))$complete)
permission_value <- "document.querySelector('.aui-permission-mode select')?.value"

# ── first launch: old layout, migration pending ─────────────────────────────
aui_navigate(b, sprintf("http://127.0.0.1:%d", port))
mounted <- waitf(sprintf("!!document.querySelector(%s)", toJSON(composer, auto_unbox = TRUE)), 40)
chk("1. composer mounts", mounted)
chk("1. UI usable before migration finished (layout.json absent at mount)",
    !file.exists(file.path(parent, "layout.json")))
send("hello during migration")
chk("1. a turn streams while migration is pending/running", waitf(body_has("hello during migration"), 30) &&
      waitf("!document.querySelector('[data-slot=tool-fallback-trigger][data-status=running]')", 30))
chk("2. history lists the Kiro session", waitf(body_has("Storage history alpha"), 30))
chk("2. old-layout archive shows the archived Kiro session", waitf(archived_has("Storage archived beta"), 20))
chk("2. old-layout settings applied (density comfortable)",
    waitf("document.querySelector('[data-density]')?.dataset.density==='comfortable'", 20))
chk("3. Kiro permission control present", waitf(sprintf("!!(%s)", permission_value), 20))
val(paste0("(function(){const s=document.querySelector('.aui-permission-mode select');",
           "const set=Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype,'value').set;",
           "set.call(s,'trust_all');s.dispatchEvent(new Event('change',{bubbles:true}));return true})()"))
kiro_settings <- file.path(parent, "kiro", "settings.json")
chk("3. composer switch persisted to kiro/settings.json", wait_file(function()
  identical(fromJSON(kiro_settings)$permissionMode, "trust_all"), 20))

chk("4. background migration completes", wait_file(layout_complete, 90 + as.numeric(migration_delay)))
chk("4. MIGRATED.txt left in the old folder", file.exists(file.path(old, "MIGRATED.txt")))
now_old <- tools::md5sum(names(old_snapshot))
chk("4. old folder files unchanged", identical(unname(now_old), unname(old_snapshot)))
chk("4. archive split: kiro/", identical(readRDS(file.path(parent, "kiro", "archived.rds"))[[project]],
                                         "kiro-store-b"))
chk("4. archive split: claude/", identical(readRDS(file.path(parent, "claude", "archived.rds"))[[project]],
                                           "claude-archived-1"))
chk("4. running app still usable after migration", {
  send("after migration"); waitf(body_has("after migration"), 30)
})

# ── relaunch: new process, new layout ───────────────────────────────────────
try(app$proc$kill_tree(), silent = TRUE); try(app$proc$wait(5000), silent = TRUE)
app <- launch("second")
aui_navigate(b, sprintf("http://127.0.0.1:%d", port))
chk("5. composer mounts after relaunch",
    waitf(sprintf("!!document.querySelector(%s)", toJSON(composer, auto_unbox = TRUE)), 40))
chk("5. history still listed", waitf(body_has("Storage history alpha"), 30))
chk("5. archive still visible (kiro/archived.rds)", waitf(archived_has("Storage archived beta"), 20))
chk("5. settings still applied (shared/settings.json)",
    waitf("document.querySelector('[data-density]')?.dataset.density==='comfortable'", 20))
chk("5. Kiro permission mode survived relaunch", waitf(sprintf("(%s)==='trust_all'", permission_value), 20))
favourites <- callr::r(function(env) {
  do.call(Sys.setenv, as.list(env))
  ns <- asNamespace("shinyAssistantUI")
  list(path = ns$.aui_storage_path("projects"),
       projects = ns$.read_saved_projects(ns$.aui_storage_path("projects")))
}, args = list(env = env))
chk("5. favourites resolved from the new layout",
    startsWith(favourites$path, parent) && other %in% favourites$projects)
chk("5. no new writes reached the old folder after relaunch",
    identical(unname(tools::md5sum(names(old_snapshot))), unname(old_snapshot)))
chk("6. no console errors / exceptions", length(console_errors) == 0L,
    paste(unique(console_errors), collapse = ","))
chk("6. no window errors", length(window_errors()) == 0L)

app_err_tail <- tail(readLines(app$err, warn = FALSE), 30)
cleanup()
unlink(root, recursive = TRUE, force = TRUE)
if (length(fail)) {
  cat(app_err_tail, sep = "\n")
  stop("FAILED: ", paste(fail, collapse = ", "))
}
cat("STORAGE_MIGRATION_VERIFY_DONE\n")

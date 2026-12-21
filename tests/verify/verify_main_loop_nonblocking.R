#!/usr/bin/env Rscript
# 0.5.8.9042 — the Job's main loop keeps beating while heavy history, delete,
# session-list and @-index work runs. A later callback records a heartbeat every
# 100 ms; each scenario reports the largest gap between beats while it runs
# (from just before it starts to just after it ends). With a 0.5.8.9042+ library
# every gap must stay at or under AUI_GATE_MAX_GAP (1 s); an older library
# (no `.aui_worker_run`) runs the same scenarios through the old synchronous
# calls and only records the numbers (the "before" column).
#
# All data is synthetic and lives under a temporary HOME: two transcripts of
# about 80 MB and 150 MB, 13 small git projects with 8 transcripts each, and a
# git project with 4000 files. Nothing reads the user's ~/.claude or
# ~/.shinyassistantui.
#
#   HOME=<temp> AUI_GATE_LIB=<temp lib> AUI_GATE_OUT=<dir> AUI_GATE_LABEL=after \
#     AUI_SOURCE_ROOT=<tree> Rscript tests/verify/verify_main_loop_nonblocking.R
# 0.5.8.9044 adds reconcile_after_8MB_append_<size> (worker extension).
# 0.5.8.9048 adds git_branch_slow_git_10s (a git child that sleeps 10 s) and
# stall_log_names_blocking_call (a 3 s blocking call lands in <log>.stall).
# 0.5.8.9053 adds warmup_resume_cli_init_8s (fake CLI answers initialize after
# AUI_SLOW_INIT_SECS, default 8; needs python3 and AUI_SOURCE_ROOT).
# 0.5.8.9056 adds ide_context_send_fast_ide / ide_context_send_slow_ide_3s: a fake
# RStudio (a child R process answering rstudioapi's Job IPC files after
# AUI_SLOW_IDE_SECS, default 3) while the addin's IDE context provider runs twice,
# as one Send does (composer preview + submit); ide_context_send_after_slow checks
# the context comes back once the IDE answers in time again. The IPC files live in the
# temporary HOME; the real IDE variables stay unset. A library without
# `.addin_ide_context_provider` runs the old provider and only records numbers.
# Optional: AUI_GATE_SIZES="80,150" (MB), AUI_GATE_ONLY=<regex of scenario names>.
`%||%` <- function(a, b) if (is.null(a)) b else a
lib <- Sys.getenv("AUI_GATE_LIB")
if (nzchar(lib)) .libPaths(c(lib, .libPaths()))
home <- Sys.getenv("HOME")
out_dir <- Sys.getenv("AUI_GATE_OUT", file.path(home, "gate-out"))
label <- Sys.getenv("AUI_GATE_LABEL", "run")
max_gap <- as.numeric(Sys.getenv("AUI_GATE_MAX_GAP", "1"))
only <- Sys.getenv("AUI_GATE_ONLY", "")
sizes <- as.numeric(strsplit(Sys.getenv("AUI_GATE_SIZES", "80,150"), ",")[[1L]])
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
# The temporary HOME must not be the user's home: every path below lives in it.
stopifnot(nzchar(home), grepl("gate-home", home, fixed = TRUE))
Sys.setenv(CLAUDE_CONFIG_DIR = file.path(home, ".claude"),
           SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"))
for (v in c("RSTUDIO", "RS_RPOSTBACK_PATH", "RSTUDIOAPI_IPC_REQUESTS_FILE",
            "RSTUDIOAPI_IPC_RESPONSE_FILE", "RSTUDIOAPI_IPC_SHARED_SECRET",
            "RSTUDIO_SESSION_STREAM", "RSTUDIO_WORKBENCH_JOB", "RS_SERVER_ADDRESS",
            "RS_SESSION_RPC_COOKIE", "PWB_SESSION_RUNTIME_DIR")) Sys.unsetenv(v)

suppressPackageStartupMessages({
  library(later)
  library(shinyAssistantUI)
  loadNamespace("ClaudeAgentSDK")
})
ns <- asNamespace("shinyAssistantUI")
after <- exists(".aui_worker_run", envir = ns, inherits = FALSE)
cat(sprintf("[gate] %s: shinyAssistantUI %s at %s (%s) | SDK %s | %s | cores %d\n", label,
            format(packageVersion("shinyAssistantUI")), find.package("shinyAssistantUI"),
            if (after) "async" else "sync baseline", format(packageVersion("ClaudeAgentSDK")),
            R.version.string, parallel::detectCores()))
if (nzchar(lib)) stopifnot(startsWith(find.package("shinyAssistantUI"), normalizePath(lib)))
csv <- file.path(out_dir, paste0(label, ".csv"))
cat("label,scenario,max_gap_s,wall_s,note\n", file = csv)

# ── heartbeat + measurement ───────────────────────────────────────────────────
hb <- new.env()
hb$t <- numeric()
hb$on <- FALSE
beat <- function() {
  hb$t <- c(hb$t, as.numeric(Sys.time()))
  if (isTRUE(hb$on)) later::later(beat, 0.1)
}
spin <- function(secs) {
  until <- as.numeric(Sys.time()) + secs
  while (as.numeric(Sys.time()) < until) later::run_now(0.02)
}
results <- list()
measure <- function(name, start, done = NULL, timeout = 600, note = NULL) {
  if (nzchar(only) && !grepl(only, name)) return(invisible(NULL))
  gc(FALSE)
  hb$t <- numeric()
  hb$on <- TRUE
  later::later(beat, 0)
  spin(0.35)
  st <- new.env()
  st$done <- FALSE
  t0 <- as.numeric(Sys.time())
  later::later(function() {
    st$value <- tryCatch(start(st), error = function(e) {
      st$error <- conditionMessage(e)
      NULL
    })
    if (is.null(done)) st$done <- TRUE
  }, 0)
  repeat {
    later::run_now(0.02)
    if (isTRUE(st$done) || !is.null(st$error)) break
    if (!is.null(done) && isTRUE(tryCatch(done(st), error = function(e) FALSE))) break
    if (as.numeric(Sys.time()) - t0 > timeout) {
      st$error <- "timeout"
      break
    }
  }
  t1 <- as.numeric(Sys.time())
  spin(0.3)
  hb$on <- FALSE
  spin(0.15)
  ts <- hb$t
  window <- c(max(c(t0, ts[ts < t0])), ts[ts >= t0 & ts <= t1],
              min(c(t1 + 0.3, ts[ts > t1])))
  gap <- max(diff(window))
  text <- paste(c(if (!is.null(st$error)) paste0("error=", st$error),
                  if (is.function(note)) tryCatch(note(st), error = function(e) "note-error")),
                collapse = ";")
  text <- gsub("[,\n]", " ", text)
  cat(sprintf("%s,%s,%.3f,%.3f,%s\n", label, name, gap, t1 - t0, text), file = csv, append = TRUE)
  cat(sprintf("[gate] %-38s max gap %6.3f s  wall %7.3f s  %s\n", name, gap, t1 - t0, text))
  results[[name]] <<- list(gap = gap, error = st$error)
  invisible(st)
}

# ── synthetic transcripts ─────────────────────────────────────────────────────
uuid <- function(prefix, n) sprintf("%s%07d-0000-4000-8000-000000000000", prefix, n)
json <- function(x) as.character(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null"))
write_transcript <- function(path, session_id, cwd, mb, start = 1L, parent = NULL) {
  payload <- paste(rep("synthetic tool output line for the main-loop gate", 400), collapse = "\n")
  con <- file(path, open = if (start > 1L) "ab" else "wb")
  on.exit(close(con), add = TRUE)
  written <- 0
  n <- start - 1L
  while (written < mb * 1024^2) {
    n <- n + 1L
    ts <- "2026-12-15T00:00:00.000Z"
    common <- list(sessionId = session_id, cwd = cwd, timestamp = ts, isSidechain = FALSE,
                   userType = "external")
    u <- uuid("a", n); a <- uuid("b", n); r <- uuid("c", n); b <- uuid("d", n)
    tool <- sprintf("toolu_gate_%07d", n)
    lines <- c(
      json(c(list(type = "user", uuid = u, parentUuid = parent,
                  message = list(role = "user", content = paste("Synthetic question", n))), common)),
      json(c(list(type = "assistant", uuid = a, parentUuid = u, message = list(
        role = "assistant", content = list(list(type = "tool_use", id = tool, name = "Bash",
                                                input = list(command = paste("echo", n)))))), common)),
      json(c(list(type = "user", uuid = r, parentUuid = a, message = list(
        role = "user", content = list(list(type = "tool_result", tool_use_id = tool,
                                           content = payload, is_error = FALSE)))), common)),
      json(c(list(type = "assistant", uuid = b, parentUuid = r, message = list(
        role = "assistant", content = list(list(type = "text", text = paste("Answer", n))))), common))
    )
    bytes <- charToRaw(enc2utf8(paste0(paste(lines, collapse = "\n"), "\n")))
    writeBin(bytes, con)
    written <- written + length(bytes)
    parent <- b
  }
  invisible(list(last = n, parent = parent))
}
project_dir_for <- function(project) {
  dir <- ClaudeAgentSDK:::.get_project_dir(project)
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  dir
}

drain_jobs <- function(limit = 600) {
  t0 <- Sys.time()
  repeat {
    alive <- vapply(ls(ns$.history_index_jobs, all.names = TRUE), function(nm) isTRUE(tryCatch(
      get(nm, envir = ns$.history_index_jobs)$process$is_alive(), error = function(e) FALSE)),
      logical(1))
    if (!any(alive) || difftime(Sys.time(), t0, units = "secs") > limit) break
    spin(0.5)
  }
  for (nm in ls(ns$.history_index_jobs, all.names = TRUE)) {
    try(get(nm, envir = ns$.history_index_jobs)$process$kill(), silent = TRUE)
    rm(list = nm, envir = ns$.history_index_jobs)
  }
  for (nm in ls(ns$.history_index_failures, all.names = TRUE)) {
    rm(list = nm, envir = ns$.history_index_failures)
  }
}

smap <- file.path(Sys.getenv("SHINYASSISTANTUI_HOME"), "session_map.rds")
dir.create(dirname(smap), recursive = TRUE, showWarnings = FALSE)
cache_root <- ns$.claude_history_cache_root()
stopifnot(startsWith(normalizePath(cache_root, mustWork = FALSE), normalizePath(home)))
cap <- ns$.claude_history_index_capability()
stopifnot(isTRUE(cap$ok))

open_page <- function(loader, sid, project, cursor = NULL) {
  function(st) {
    st$statuses <- character()
    loader(sid, "thread-gate", function(messages, cursor = NULL, has_more = FALSE, ...) {
      st$page <- list(messages = messages, cursor = cursor, has_more = has_more)
    }, cursor = cursor, limit = 50L, project = project,
    on_status = function(status, text = NULL) st$statuses <- c(st$statuses, status))
    invisible(NULL)
  }
}
page_done <- function(st) !is.null(st$page) || "history-read-failed" %in% st$statuses
page_note <- function(st) sprintf("msgs=%d statuses=%s", length(st$page$messages %||% list()),
                                  paste(unique(st$statuses %||% character()), collapse = "|"))

transcript_scenarios <- function(mb) {
  tag <- sprintf("%dMB", mb)
  project <- normalizePath(file.path(home, "work", paste0("big-", tag)), mustWork = FALSE)
  dir.create(project, recursive = TRUE, showWarnings = FALSE)
  sid <- sprintf("%08d-1111-4111-8111-111111111111", as.integer(mb))
  path <- file.path(project_dir_for(project), paste0(sid, ".jsonl"))
  t0 <- Sys.time()
  state <- write_transcript(path, sid, project, mb)
  cat(sprintf("[gate] wrote %s transcript: %.1f MB in %.1f s\n", tag, file.size(path) / 1e6,
              as.numeric(difftime(Sys.time(), t0, units = "secs"))))
  sidecar <- ns$.claude_history_sidecar_path(path, cache_root)
  append_mb <- function(size) {
    state <<- write_transcript(path, sid, project, size, start = state$last + 1L,
                               parent = state$parent)
  }
  build_sidecar <- function() {
    drain_jobs()
    unlink(sidecar)
    ns$.load_claude_history_index(path, cache_root = cache_root, sdk_version = cap$version)
    invisible(NULL)
  }

  # 1. first open without a sidecar (background index build)
  drain_jobs(); unlink(sidecar)
  measure(paste0("open_no_sidecar_", tag),
          open_page(make_claude_session_loader(session_map_path = smap), sid, project),
          page_done, note = page_note)
  drain_jobs()
  # 2. Load older x3 on one loader
  loader <- make_claude_session_loader(session_map_path = smap)
  first <- measure(paste0("open_with_sidecar_", tag), open_page(loader, sid, project),
                   page_done, note = page_note)
  cursor <- first$page$cursor
  for (p in 1:3) {
    if (is.null(cursor)) break
    st <- measure(sprintf("load_older_p%d_%s", p, tag), open_page(loader, sid, project, cursor),
                  page_done, note = page_note)
    cursor <- st$page$cursor
  }
  # 3. reconcile through the snapshot reader after a 1 MB append
  reader <- ns$.new_claude_history_snapshot_reader(
    cache_root = cache_root, decisions = function() list(), metadata = function() list(),
    stamp_paths = function() character(), fallback = function(...) stop("fallback used"))
  tryCatch(reader("thread-gate", sid, project), error = function(e) NULL)
  append_mb(1)
  measure(paste0("reconcile_after_1MB_append_", tag),
          function(st) reader("thread-gate", sid, project))
  # 3b. 0.5.8.9044: an 8 MiB append is over the 4 MiB main-loop limit, so the
  #     extension runs in the worker; reconcile asks again (at most 1 s apart,
  #     as the reconciler does) until the snapshot arrives.
  drain_jobs()
  append_mb(8)
  measure(paste0("reconcile_after_8MB_append_", tag), function(st) {
    ask <- function() {
      value <- tryCatch(reader("thread-gate", sid, project), error = function(e) e)
      if (inherits(value, "claude_history_index_pending")) {
        st$pending <- (st$pending %||% 0L) + 1L
        return(later::later(ask, 1))
      }
      if (inherits(value, "error")) return(st$error <- conditionMessage(value))
      st$messages <- value
    }
    ask()
  }, function(st) !is.null(st$messages),
  note = function(st) sprintf("msgs=%d pending=%d", length(st$messages), st$pending %||% 0L))
  drain_jobs()
  # 4. sidecar prefix rewritten + small append: old code rebuilt synchronously
  build_sidecar()
  idx <- readRDS(sidecar)
  idx$source$prefix_probe <- "rewritten-prefix"
  saveRDS(idx, sidecar, version = 3, compress = FALSE)
  rm(idx); gc(FALSE)
  append_mb(0.2)
  measure(paste0("prefix_rewritten_open_", tag),
          open_page(make_claude_session_loader(session_map_path = smap), sid, project),
          page_done, note = page_note)
  drain_jobs()
  # 5. delete ids without a sidecar
  unlink(sidecar)
  if (after) {
    measure(paste0("delete_ids_no_sidecar_", tag), function(st) {
      ns$.session_tool_use_ids_async(sid, project, on_done = function(ids) st$ids <- ids)
    }, function(st) !is.null(st$ids), note = function(st) sprintf("ids=%d", length(st$ids)))
  } else {
    measure(paste0("delete_ids_no_sidecar_", tag), function(st) {
      st$ids <- ns$.session_tool_use_ids(sid, project)
    }, note = function(st) sprintf("ids=%d", length(st$ids)))
  }
  # 6. loader fallback when the index request fails
  build_sidecar()
  original <- ns$.request_claude_history_index
  utils::assignInNamespace(".request_claude_history_index",
                           function(...) stop("simulated index failure"), ns = "shinyAssistantUI")
  measure(paste0("loader_fallback_index_error_", tag),
          open_page(make_claude_session_loader(session_map_path = smap), sid, project),
          page_done, note = page_note)
  utils::assignInNamespace(".request_claude_history_index", original, ns = "shinyAssistantUI")
  # 7. reconciler fallback (index unusable): 0.5.8.9042 asks on the
  #    reconciler's schedule (at most 1 s apart) until the worker answers.
  if (after) {
    thread <- paste0("gate-", tag)
    measure(paste0("reconcile_fallback_", tag), function(st) {
      ask <- function() {
        value <- tryCatch(ns$.claude_snapshot_fallback(thread, sid, project), error = function(e) e)
        if (inherits(value, "claude_history_index_pending")) return(later::later(ask, 1))
        st$messages <- value
      }
      ask()
    }, function(st) !is.null(st$messages),
    note = function(st) sprintf("msgs=%d", if (is.list(st$messages)) length(st$messages) else -1L))
  } else {
    measure(paste0("reconcile_fallback_", tag), function(st) {
      st$messages <- ns$.claude_msgs_to_thread(ns$.get_claude_session_messages(sid, project))
    }, note = function(st) sprintf("msgs=%d", length(st$messages)))
  }
  drain_jobs()
  unlink(path)
  unlink(sidecar)
}

for (mb in sizes) transcript_scenarios(mb)

# ── sidebar session list, cold ────────────────────────────────────────────────
projects <- vapply(1:13, function(i) {
  project <- normalizePath(file.path(home, "work", sprintf("project-%02d", i)), mustWork = FALSE)
  dir.create(project, recursive = TRUE, showWarnings = FALSE)
  system2("git", c("-C", shQuote(project), "init", "-q"), stdout = FALSE, stderr = FALSE)
  for (k in 1:8) {
    sid <- sprintf("%04d%04d-2222-4222-8222-222222222222", i, k)
    write_transcript(file.path(project_dir_for(project), paste0(sid, ".jsonl")), sid, project, 0.15)
  }
  project
}, character(1))
archived <- file.path(Sys.getenv("SHINYASSISTANTUI_HOME"), "archived.rds")
clear_lists <- function() {
  for (e in list(ns$.session_list_cache$claude_dirs, ns$.session_list_cache$worktrees)) {
    rm(list = ls(e, all.names = TRUE), envir = e)
  }
}
for (run in 1:2) {
  clear_lists()
  name <- sprintf("session_list_cold_run%d", run)
  if (after) {
    measure(name, function(st) {
      step <- function() {
        s <- ns$.session_list_budgeted(function() ns$.workspace_session_snapshot(projects, archived))
        st$steps <- (st$steps %||% 0L) + 1L
        if (isTRUE(s$complete)) return(st$sessions <- s$value)
        ns$.session_list_schedule(s$waits, step)
      }
      step()
    }, function(st) !is.null(st$sessions),
    note = function(st) sprintf("sessions=%d steps=%d", length(st$sessions), st$steps %||% 0L))
  } else {
    measure(name, function(st) st$sessions <- ns$.workspace_session_snapshot(projects, archived),
            note = function(st) sprintf("sessions=%d", length(st$sessions)))
  }
}

# ── @ index, cold (no cache) ──────────────────────────────────────────────────
repo <- normalizePath(file.path(home, "work", "at-index"), mustWork = FALSE)
dir.create(repo, recursive = TRUE, showWarnings = FALSE)
for (d in sprintf("dir%02d", 1:40)) {
  dir.create(file.path(repo, d), showWarnings = FALSE)
  for (f in sprintf("file%03d.R", 1:100)) writeLines("x <- 1", file.path(repo, d, f))
}
system2("git", c("-C", shQuote(repo), "init", "-q"), stdout = FALSE, stderr = FALSE)
system2("git", c("-C", shQuote(repo), "add", "-A"), stdout = FALSE, stderr = FALSE)
system2("git", c("-C", shQuote(repo), "-c", "user.name=gate", "-c", "user.email=gate@example.invalid",
                 "commit", "-q", "-m", "synthetic"), stdout = FALSE, stderr = FALSE)
ws_cache <- file.path(home, "ws-cache")
for (run in 1:2) {
  unlink(ws_cache, recursive = TRUE)
  name <- sprintf("at_index_cold_run%d", run)
  if (after) {
    measure(name, function(st) {
      provider <- ns$.make_addin_workspace_search_provider(repo, cache_path = ws_cache)
      items <- provider("file050")
      st$first_indexing <- isTRUE(attr(items, "indexing"))
      if (!st$first_indexing) return(st$items <- items)
      attr(items, "when_ready")(function() st$items <- provider("file050"))
    }, function(st) !is.null(st$items), timeout = 300,
    note = function(st) sprintf("results=%d indexing_first=%s", length(st$items), st$first_indexing))
  } else {
    measure(name, function(st) {
      provider <- ns$.make_addin_workspace_search_provider(repo, cache_path = ws_cache)
      st$items <- provider("file050")
    }, note = function(st) sprintf("results=%d", length(st$items)))
  }
  t0 <- Sys.time()
  while (length(ls(ns$.addin_workspace_jobs)) &&
         any(vapply(ls(ns$.addin_workspace_jobs), function(f) ns$.addin_workspace_job_running(f),
                    logical(1))) && difftime(Sys.time(), t0, units = "secs") < 120) spin(0.5)
}

# ── 0.5.8.9048: git that hangs (sleep 10) for the branch label and HEAD ───────
git_async <- exists(".aui_git_lookup", envir = ns, inherits = FALSE)
slow_bin <- file.path(home, "slow-git"); dir.create(slow_bin, showWarnings = FALSE)
slow_git <- file.path(slow_bin, "git")
writeLines(c("#!/bin/sh", "sleep 10", "echo late"), slow_git); Sys.chmod(slow_git, "0755")
git_project <- file.path(home, "work", "git-slow"); dir.create(git_project, recursive = TRUE, showWarnings = FALSE)
old_git <- options(shinyAssistantUI.git_command = slow_git, shinyAssistantUI.git_timeout_secs = 12)
if (git_async) {
  measure("git_branch_slow_git_10s", function(st) {
    st$branch <- ns$.addin_git_branch(git_project)
    st$head <- ns$.addin_git_head(git_project)
    st$at <- Sys.time()
  }, done = function(st) !is.null(st$at) && difftime(Sys.time(), st$at, units = "secs") > 11,
  timeout = 60, note = function(st) sprintf("branch=%s head=%s", format(st$branch %||% "NULL"),
                                            format(st$head %||% "NULL")))
} else {
  # Before 9048 these were system2() calls on the real git; a fake slow git on
  # PATH shows what a hung git did to the loop.
  old_path <- Sys.getenv("PATH")
  Sys.setenv(PATH = paste(slow_bin, old_path, sep = .Platform$path.sep))
  measure("git_branch_slow_git_10s", function(st) {
    st$branch <- ns$.addin_git_branch(git_project)
  }, timeout = 60)
  Sys.setenv(PATH = old_path)
}
options(old_git)

# ── 0.5.8.9048: a blocking call is named in the stall log ─────────────────────
if (exists(".aui_stall_configure", envir = ns, inherits = FALSE)) {
  stall_log <- file.path(home, "logs", "gate-job.log")
  dir.create(dirname(stall_log), recursive = TRUE, showWarnings = FALSE)
  rows <- character()
  ns$.aui_stall_configure(stall_log, on_stall = function(duration_ms, category) {
    rows <<- c(rows, sprintf("%s:%d", category, as.integer(duration_ms)))
  }, profile = TRUE)
  guard <- ns$.new_memory_pressure_guard(
    sample = function() list(available = FALSE), busy_snapshot = function() list(),
    gc_full = function() NULL,
    schedule = function(callback, delay) { timer <- later::later(callback, delay); function() timer() },
    config = list(enabled = TRUE, idle_interval = 1, active_interval = 1))
  guard$start()
  spin(1.5)
  later::later(function() ns$.aui_timed("gate_blocking_call", Sys.sleep(3)), 0)
  spin(3.5)
  guard$dispose()
  ns$.aui_stall_disable()
  log_lines <- if (file.exists(paste0(stall_log, ".stall"))) readLines(paste0(stall_log, ".stall")) else character()
  ok <- length(rows) >= 1L && startsWith(rows[[1L]], "gate_blocking_call:") &&
    any(grepl("^  \\* start=\\S+ ms=3[0-9]{3} gate_blocking_call$", log_lines)) &&
    file.exists(paste0(stall_log, ".stall.prof"))
  cat(sprintf("[gate] %-38s %s rows=%s profile=%s\n", "stall_log_names_blocking_call",
              if (ok) "PASS" else "FAIL", paste(rows, collapse = "|"),
              file.exists(paste0(stall_log, ".stall.prof"))))
  cat(sprintf("%s,%s,%.3f,%.3f,%s\n", label, "stall_log_names_blocking_call", 0, 0,
              if (ok) "ok" else "missing"), file = csv, append = TRUE)
  if (!ok) results[["stall_log_names_blocking_call"]] <- list(gap = 0, error = "stall log missing")
}

# ── 0.5.8.9053: warmup resumes a session whose CLI takes 8 s to initialize ────
# Before 9053 the warmup called the SDK's blocking connect(); the whole
# initialize wait ran on the main loop. The fake CLI answers initialize after
# AUI_SLOW_INIT_SECS (8) and runs no tools.
source_root <- Sys.getenv("AUI_SOURCE_ROOT", ".")
slow_cli_src <- file.path(source_root, "tests", "verify", "fixtures", "claude_slow_init.py")
if (file.exists(slow_cli_src) && nzchar(Sys.which("python3"))) {
  slow_init <- as.numeric(Sys.getenv("AUI_SLOW_INIT_SECS", "8"))
  Sys.setenv(AUI_SLOW_INIT_SECS = format(slow_init))
  slow_cli <- file.path(home, "slow-cli", "claude")
  dir.create(dirname(slow_cli), showWarnings = FALSE)
  stopifnot(file.copy(slow_cli_src, slow_cli, overwrite = TRUE))
  Sys.chmod(slow_cli, "0755")
  warm_project <- file.path(home, "work", "warmup")
  dir.create(warm_project, recursive = TRUE, showWarnings = FALSE)
  warm_map <- file.path(home, "warmup-session-map.rds")
  warm_sid <- "55555555-5555-4555-8555-555555555555"
  ns$.update_claude_session_map(warm_map, "thread-warm", warm_sid)
  warm_handler <- shinyAssistantUI::make_claude_handler(
    options = ClaudeAgentSDK::ClaudeAgentOptions(
      cwd = warm_project, cli_path = slow_cli, permission_mode = "default",
      permission_prompt_tool_name = "stdio", include_partial_messages = TRUE
    ),
    session_map_path = warm_map,
    memory_guard_config = list(enabled = FALSE)
  )
  measure("warmup_resume_cli_init_8s", function(st) {
    st$commands <- 0L
    value <- attr(warm_handler, "warmup")(
      "thread-warm", project = warm_project,
      on_commands = function(...) st$commands <- st$commands + 1L
    )
    st$returned <- TRUE
    st$async <- inherits(value, "promise")
    if (isTRUE(st$async)) {
      promises::then(value, function(v) st$settled <- "ok",
                     function(e) st$settled <- paste("failed", conditionMessage(e)))
    } else {
      st$settled <- "ok"
    }
    invisible(NULL)
  }, done = function(st) !is.null(st$settled), timeout = slow_init + 30,
  note = function(st) sprintf("async=%s settled=%s commands=%d", isTRUE(st$async),
                              st$settled %||% "no", st$commands %||% 0L))
  if (!is.null(results[["warmup_resume_cli_init_8s"]]) &&
      is.null(results[["warmup_resume_cli_init_8s"]]$error) &&
      !identical(attr(warm_handler, "performance_snapshot")()$coordinators, 1L)) {
    results[["warmup_resume_cli_init_8s"]]$error <- "warm client missing"
  }
  attr(warm_handler, "cleanup")()
}

# ── 0.5.8.9056: IDE context on Send while the IDE is slow ─────────────────────
ide_after <- exists(".addin_ide_context_provider", envir = ns, inherits = FALSE)
if (!nzchar(only) || grepl(only, "ide_context_send_fast_ide") ||
    grepl(only, "ide_context_send_slow_ide_3s")) {
  ide_delay <- as.numeric(Sys.getenv("AUI_SLOW_IDE_SECS", "3"))
  ide_dir <- file.path(home, "fake-ide")
  dir.create(ide_dir, recursive = TRUE, showWarnings = FALSE)
  ide_req <- file.path(ide_dir, "request.rds")
  ide_resp <- file.path(ide_dir, "response.rds")
  ide_delay_file <- file.path(ide_dir, "delay")
  ide_log <- file.path(ide_dir, "calls.log")
  ide_doc <- file.path(ide_dir, "doc.R")
  writeLines(c("x <- 1", "y <- 2", "z <- 3"), ide_doc)
  writeLines("0", ide_delay_file)
  file.create(ide_log)
  responder <- callr::r_bg(function(req, resp, delay_file, doc, log) {
    repeat {
      if (file.exists(req)) {
        data <- tryCatch(readRDS(req), error = function(e) NULL)
        if (!is.null(data)) {
          unlink(req)
          call <- data$call
          fn <- as.character(call[[1L]])
          fn <- fn[length(fn)]
          if (identical(fn, "callFun")) fn <- as.character(call[[2L]])
          cat(fn, "\n", sep = "", file = log, append = TRUE)
          Sys.sleep(as.numeric(readLines(delay_file, warn = FALSE)[1L]))
          value <- switch(fn,
            isAvailable = TRUE,
            getSourceEditorContext = list(
              id = "doc-1", path = doc, contents = readLines(doc, warn = FALSE),
              selection = list(list(range = c(2, 1, 2, 7), text = "y <- 2"))),
            documentSave = TRUE,
            NULL)
          tmp <- paste0(resp, ".tmp")
          saveRDS(value, tmp)
          file.rename(tmp, resp)
        }
      }
      Sys.sleep(0.02)
    }
  }, args = list(ide_req, ide_resp, ide_delay_file, ide_doc, ide_log))
  options(shinyAssistantUI.ide_slow_cooldown_secs = 2)
  Sys.setenv(RSTUDIOAPI_IPC_REQUESTS_FILE = ide_req, RSTUDIOAPI_IPC_RESPONSE_FILE = ide_resp,
             RSTUDIOAPI_IPC_SHARED_SECRET = "gate-secret")
  if (ide_after) ns$.addin_ide_reset()
  provider <- if (ide_after) ns$.addin_ide_context_provider(reuse_secs = 1) else
    function(thread_id = NULL, project = NULL) {
      ns$.addin_save_dirty_docs()
      ns$.addin_editor_context(project)
    }
  ide_sends <- 0L
  ide_send <- function(st) {
    ide_sends <<- ide_sends + 1L
    thread <- paste0("thread-ide-", ide_sends)  # each Send is its own reading
    before <- length(readLines(ide_log, warn = FALSE))
    preview <- provider(thread, ide_dir)
    submit <- provider(thread, ide_dir)
    st$selection <- submit$selection %||% "none"
    st$preview <- !is.null(preview)
    st$calls <- length(readLines(ide_log, warn = FALSE)) - before
    invisible(NULL)
  }
  ide_note <- function(st) sprintf("selection=%s preview=%s ide_round_trips=%d",
                                   st$selection %||% "?", isTRUE(st$preview), st$calls %||% -1L)
  st <- measure("ide_context_send_fast_ide", ide_send, timeout = 120, note = ide_note)
  if (!is.null(st) && !identical(st$selection, "y <- 2") &&
      !is.null(results[["ide_context_send_fast_ide"]])) {
    results[["ide_context_send_fast_ide"]]$error <- "IDE context missing with a fast IDE"
  }
  writeLines(format(ide_delay), ide_delay_file)
  measure("ide_context_send_slow_ide_3s", ide_send, timeout = 300, note = ide_note)
  # The IDE is fast again: after the cooldown (2 s here) and the late answer to
  # the timed-out request, the next Send has its context again.
  writeLines("0", ide_delay_file)
  Sys.sleep(ide_delay + 1)
  st <- measure("ide_context_send_after_slow", ide_send, timeout = 120, note = ide_note)
  if (ide_after && !is.null(st) && !identical(st$selection, "y <- 2") &&
      !is.null(results[["ide_context_send_after_slow"]])) {
    results[["ide_context_send_after_slow"]]$error <- "IDE context missing after the IDE recovered"
  }
  Sys.unsetenv(c("RSTUDIOAPI_IPC_REQUESTS_FILE", "RSTUDIOAPI_IPC_RESPONSE_FILE",
                 "RSTUDIOAPI_IPC_SHARED_SECRET"))
  responder$kill()
  if (!ide_after) {
    for (name in c("ide_context_send_fast_ide", "ide_context_send_slow_ide_3s",
                   "ide_context_send_after_slow")) {
      if (!is.null(results[[name]])) results[[name]]$gap <- 0  # recorded only (baseline)
    }
  }
}

gaps <- vapply(results, `[[`, numeric(1), "gap")
errors <- Filter(Negate(is.null), lapply(results, `[[`, "error"))
cat(sprintf("[gate] %s: %d scenarios, largest gap %.3f s (%s)\n", label, length(gaps),
            max(gaps), names(gaps)[which.max(gaps)]))
if (after) {
  over <- gaps[gaps > max_gap]
  if (length(over) || length(errors)) {
    cat("[gate] FAIL:", paste(sprintf("%s=%.3f", names(over), over), collapse = " "),
        paste(names(errors), collapse = " "), "\n")
    quit(status = 1L)
  }
  cat(sprintf("[gate] PASS: every gap <= %.1f s\n", max_gap))
}

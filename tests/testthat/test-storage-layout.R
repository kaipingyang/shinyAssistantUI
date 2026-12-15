# Plan 176: unified HOME storage layout (~/.shinyassistantui) — resolver,
# background migration, drift guard, archive split, log retention, Kiro mode.
# Every test uses a temporary HOME + SHINYASSISTANTUI_HOME; nothing real is touched.

storage_fixture <- function(env = parent.frame()) {
  home <- withr::local_tempdir(.local_envir = env)
  root <- file.path(home, ".shinyassistantui")
  kiro_sessions <- withr::local_tempdir(.local_envir = env)
  withr::local_envvar(
    HOME = home, SHINYASSISTANTUI_HOME = root,
    SHINYASSISTANTUI_KIRO_SESSIONS_DIR = kiro_sessions,
    R_USER_CACHE_DIR = file.path(home, ".cache"),
    SHINYASSISTANTUI_BACKEND_FILE = NA, SHINYASSISTANTUI_STORAGE_MIGRATION = NA,
    .local_envir = env
  )
  withr::local_options(shinyAssistantUI.kiro_sessions_dir = NULL,
                       shinyAssistantUI.history_index_dir = NULL, .local_envir = env)
  .aui_storage_reset()
  withr::defer(.aui_storage_reset(), envir = env)
  list(home = home, root = root, old = file.path(home, ".claude_addin"),
       kiro_sessions = kiro_sessions, ctx = .aui_storage_ctx())
}

seed_old_layout <- function(fx, sessions = 3L) {
  dir.create(fx$old, recursive = TRUE, showWarnings = FALSE)
  old <- function(name) file.path(fx$old, name)
  expect_identical(.transact_addin_setting("composerDensity", 0, "comfortable")$category, "ok")
  expect_identical(.transact_addin_setting("defaultPermissionMode", 0, "plan")$category, "ok")
  expect_identical(.transact_addin_setting("modeVisibility", 0,
                                           list(showBypass = FALSE, showYolo = TRUE))$category, "ok")
  writeLines('{"backend":"copilot"}', old("backend.json"))
  writeLines('{"enabled":false}', old("run_r_output_review.json"))
  saveRDS(c("/p/a", "/p/b"), old("projects.rds"))
  saveRDS(c("/p/a"), old("recent_dirs.rds"))
  saveRDS(FALSE, old("follow_files.rds"))
  map <- setNames(as.list(sprintf("session-%04d", seq_len(sessions))),
                  sprintf("thread-%04d", seq_len(sessions)))
  saveRDS(map, old("session_map.rds"))
  saveRDS(list(toolu_1 = "approved"), old("tool_decisions.rds"))
  saveRDS(list(toolu_1 = list(startLine = 3L)), old("tool_metadata.rds"))
  writeLines("{}", file.path(fx$kiro_sessions, "kiro-1.json"))
  saveRDS(list("/p/a" = c("claude-1", "kiro-1"), "/p/b" = "claude-2"), old("archived.rds"))
  dir.create(old("logs"), showWarnings = FALSE)
  writeLines("x", old("logs/chat-20261101T000000-g1-p1.log"))
  invisible(fx)
}

old_bytes <- function(fx) {
  files <- list.files(fx$old, recursive = TRUE, full.names = TRUE)
  setNames(lapply(files, function(f) readBin(f, "raw", file.size(f))), files)
}

test_that("resolver returns old paths until layout.json is complete", {
  fx <- storage_fixture()
  dir.create(fx$old)  # an existing install (Plan 195: a fresh one starts on the new layout)
  expect_identical(.aui_storage_path("session_map"), file.path(fx$old, "session_map.rds"))
  expect_identical(.aui_storage_path("archived", "kiro"), file.path(fx$old, "archived.rds"))
  expect_identical(.addin_settings_path(), file.path(fx$old, "addin_settings.json"))
  expect_identical(.aui_storage_path("history_index"),
                   file.path(tools::R_user_dir("shinyAssistantUI", "cache"), "history-index"))
  # New-only keys always resolve to the new folder.
  expect_identical(.aui_storage_path("logs"), file.path(fx$root, "logs", "jobs"))
  expect_identical(.kiro_settings_path(), file.path(fx$root, "kiro", "settings.json"))
  expect_error(.aui_storage_path("nope"), "Unknown storage key")
  expect_error(.aui_storage_path("archived", "gpt"), "Unknown storage backend")

  dir.create(fx$root)
  writeLines('{"schema":1,"complete":false}', file.path(fx$root, "layout.json"))
  expect_false(.aui_layout_complete())
  writeLines('{"schema":1,"complete":true}', file.path(fx$root, "layout.json"))
  expect_true(.aui_layout_complete())
  expect_identical(.aui_storage_path("session_map"), file.path(fx$root, "claude", "session_map.rds"))
  expect_identical(.aui_storage_path("archived", "kiro"), file.path(fx$root, "kiro", "archived.rds"))
  expect_identical(.aui_storage_path("archived"), file.path(fx$root, "claude", "archived.rds"))
  expect_identical(.addin_settings_path(), file.path(fx$root, "shared", "settings.json"))
  expect_identical(.aui_storage_path("history_index"), file.path(fx$root, "cache", "history-index"))
  expect_identical(.diagnostics_default_dir(), file.path(fx$root, "diagnostics"))
  expect_identical(.addin_backend_path(), file.path(fx$root, "shared", "backend.json"))
  # tool_decisions / tool_metadata stay next to session_map (claude/).
  sm <- .aui_storage_path("session_map")
  expect_identical(dirname(.claude_decisions_path(sm)), file.path(fx$root, "claude"))
  expect_identical(dirname(.claude_tool_metadata_path(sm)), file.path(fx$root, "claude"))
  # Rollback: removing layout.json returns to the old layout.
  unlink(file.path(fx$root, "layout.json"))
  expect_false(.aui_layout_complete())
})

test_that("SHINYASSISTANTUI_HOME overrides the parent folder; an explicit other home does not", {
  fx <- storage_fixture()
  other <- withr::local_tempdir()
  withr::local_envvar(SHINYASSISTANTUI_HOME = other)
  expect_identical(.aui_storage_root(), other)
  expect_identical(.aui_storage_root(fx$home), other)            # same as $HOME
  elsewhere <- withr::local_tempdir()
  expect_identical(.aui_storage_root(elsewhere), file.path(elsewhere, ".shinyassistantui"))
})

test_that("fresh install: migration completes with nothing to copy", {
  fx <- storage_fixture()
  expect_identical(as.character(.aui_storage_migrate_now()), "complete")
  layout <- jsonlite::fromJSON(file.path(fx$root, "layout.json"), simplifyVector = FALSE)
  expect_true(layout$complete)
  expect_true(all(vapply(layout$items, function(x) identical(x$status, "absent"), logical(1))))
  expect_false(file.exists(file.path(fx$old, "MIGRATED.txt")))
  expect_false(file.exists(file.path(fx$root, ".migration-state.json")))
  expect_false(dir.exists(file.path(fx$root, ".migrate.lock")))
  expect_true(.aui_layout_complete())
})

test_that("old-only: every item is copied and verified; the old folder stays intact", {
  fx <- storage_fixture()
  seed_old_layout(fx)
  before_settings <- .read_addin_settings_document()
  before <- old_bytes(fx)
  expect_identical(as.character(.aui_storage_migrate_now()), "complete")
  after <- old_bytes(fx)
  expect_identical(after[names(before)], before)          # nothing changed in the old folder
  expect_true(file.exists(file.path(fx$old, "MIGRATED.txt")))

  new <- function(...) file.path(fx$root, ...)
  for (pair in list(c("backend.json", "shared/backend.json"),
                    c("run_r_output_review.json", "shared/run_r_output_review.json"),
                    c("projects.rds", "shared/projects.rds"),
                    c("recent_dirs.rds", "shared/recent_dirs.rds"),
                    c("follow_files.rds", "shared/follow_files.rds"),
                    c("session_map.rds", "claude/session_map.rds"),
                    c("tool_decisions.rds", "claude/tool_decisions.rds"),
                    c("tool_metadata.rds", "claude/tool_metadata.rds"))) {
    expect_identical(unname(tools::md5sum(new(pair[[2]]))),
                     unname(tools::md5sum(file.path(fx$old, pair[[1]]))), info = pair[[2]])
  }
  # Settings split: shared vs Claude-only fields, values and revisions kept.
  expect_true(.aui_layout_complete())
  after_settings <- .read_addin_settings_document()
  expect_identical(after_settings$classification, "valid")
  expect_identical(after_settings$settings, before_settings$settings)
  expect_identical(after_settings$revisions, before_settings$revisions)
  claude <- jsonlite::fromJSON(new("claude/settings.json"), simplifyVector = FALSE)
  shared <- jsonlite::fromJSON(new("shared/settings.json"), simplifyVector = FALSE)
  expect_setequal(setdiff(names(claude), "_settingsV2"), c("defaultPermissionMode", "modeVisibility"))
  expect_false(any(c("defaultPermissionMode", "modeVisibility") %in% names(shared)))
  expect_identical(shared$composerDensity, "comfortable")
  # CAS keeps working on the split document.
  stale <- .transact_addin_setting("defaultPermissionMode", 0, "acceptEdits")
  expect_identical(stale$category, "stale_revision")
  ok <- .transact_addin_setting("defaultPermissionMode", 1, "acceptEdits")
  expect_identical(ok$category, "ok")
  expect_identical(.read_addin_settings()$defaultPermissionMode, "acceptEdits")
  expect_identical(.read_addin_settings()$composerDensity, "comfortable")
  # Old document untouched by the new write.
  expect_identical(.read_addin_settings_document(file.path(fx$old, "addin_settings.json"))$settings$defaultPermissionMode, "plan")
  # Logs and diagnostics are not migrated.
  expect_false(dir.exists(new("logs/jobs")))
  expect_false(dir.exists(new("diagnostics")))
})

test_that("Claude and Kiro archives are split by known Kiro sessions and stay isolated", {
  fx <- storage_fixture()
  seed_old_layout(fx)
  .aui_storage_migrate_now()
  expect_identical(readRDS(file.path(fx$root, "kiro", "archived.rds")), list("/p/a" = "kiro-1"))
  expect_identical(readRDS(file.path(fx$root, "claude", "archived.rds")),
                   list("/p/a" = "claude-1", "/p/b" = "claude-2"))
  .toggle_archived_id(.aui_storage_path("archived", "kiro"), "/p/b", "kiro-9", TRUE)
  .toggle_archived_id(.aui_storage_path("archived", "claude"), "/p/a", "claude-1", FALSE)
  expect_identical(.read_archived_ids(.aui_storage_path("archived", "claude"), "/p/b"), "claude-2")
  expect_identical(.read_archived_ids(.aui_storage_path("archived", "kiro"), "/p/b"), "kiro-9")
  expect_identical(.read_archived_ids(.aui_storage_path("archived", "kiro"), "/p/a"), "kiro-1")
  expect_identical(.read_archived_ids(.aui_storage_path("archived", "claude"), "/p/a"), character(0))
})

test_that("old + new: existing targets are never replaced; map-like targets are unioned", {
  fx <- storage_fixture()
  seed_old_layout(fx)
  dir.create(file.path(fx$root, "shared"), recursive = TRUE)
  dir.create(file.path(fx$root, "claude"), recursive = TRUE)
  writeLines('{"backend":"kiro"}', file.path(fx$root, "shared", "backend.json"))
  saveRDS(c("/p/new"), file.path(fx$root, "shared", "projects.rds"))
  saveRDS(list(thread_new = "s-new", "thread-0001" = "s-kept"),
          file.path(fx$root, "claude", "session_map.rds"))
  saveRDS(TRUE, file.path(fx$root, "shared", "follow_files.rds"))
  .aui_storage_migrate_now()
  expect_identical(jsonlite::fromJSON(file.path(fx$root, "shared", "backend.json"))$backend, "kiro")
  expect_identical(readRDS(file.path(fx$root, "shared", "projects.rds")), c("/p/new", "/p/a", "/p/b"))
  map <- readRDS(file.path(fx$root, "claude", "session_map.rds"))
  expect_identical(map$thread_new, "s-new")
  expect_identical(map$`thread-0001`, "s-kept")            # new wins on conflict
  expect_identical(map$`thread-0002`, "session-0002")
  expect_true(readRDS(file.path(fx$root, "shared", "follow_files.rds")))
  layout <- jsonlite::fromJSON(file.path(fx$root, "layout.json"), simplifyVector = FALSE)
  expect_identical(layout$items$backend$status, "kept_existing")
  expect_identical(layout$items$projects$status, "merged")
})

test_that("an interrupted migration resumes after the owner died and finishes once", {
  skip_if_not_installed("processx")
  fx <- storage_fixture()
  seed_old_layout(fx)
  for (i in 1:3) expect_identical(as.character(.aui_migration_step(fx$ctx)), "continue")
  state <- jsonlite::fromJSON(file.path(fx$root, ".migration-state.json"), simplifyVector = FALSE)
  expect_length(state$items, 3L)
  expect_false(file.exists(file.path(fx$root, "layout.json")))
  # Crash mid-tick: lock left behind by a process that is gone; a stray temp file.
  dead <- processx::process$new(file.path(R.home("bin"), "Rscript"), c("-e", "invisible(0)"))
  dead$wait(10000)
  lock <- file.path(fx$root, ".migrate.lock"); dir.create(lock)
  writeLines(as.character(jsonlite::toJSON(list(
    pid = dead$get_pid(), startToken = "1", createdUtc = floor(as.numeric(Sys.time())),
    token = strrep("a", 32)), auto_unbox = TRUE)), file.path(lock, "owner.json"))
  writeLines("partial", file.path(fx$root, "claude", ".session_map.rds.migrate-1-1"))
  expect_identical(as.character(.aui_storage_migrate_now(max_busy = 2L)), "complete")
  expect_identical(readRDS(file.path(fx$root, "claude", "session_map.rds")),
                   readRDS(file.path(fx$old, "session_map.rds")))
  expect_identical(.read_addin_settings()$defaultPermissionMode, "plan")
  expect_false(dir.exists(lock))
})

test_that("a live lock holder makes other migrators wait (busy), never double-work", {
  fx <- storage_fixture()
  seed_old_layout(fx)
  lock <- .aui_migration_lock_acquire(fx$ctx)
  expect_false(is.null(lock))
  expect_identical(as.character(.aui_migration_step(fx$ctx)), "busy")
  .aui_migration_lock_release(lock)
  expect_identical(as.character(.aui_migration_step(fx$ctx)), "continue")
})

test_that("an open settings migration journal or quarantine defers migration", {
  fx <- storage_fixture()
  seed_old_layout(fx)
  journal <- file.path(fx$old, ".settings-rds-migration-v2.json")
  writeLines("{}", journal)
  expect_identical(as.character(.aui_migration_step(fx$ctx)), "deferred")
  expect_false(file.exists(file.path(fx$root, "layout.json")))
  file.rename(journal, paste0(journal, ".quarantine-", strrep("b", 32)))
  expect_identical(as.character(.aui_migration_step(fx$ctx)), "deferred")
  unlink(paste0(journal, ".quarantine-", strrep("b", 32)))
  # Legacy rds settings not yet folded into addin_settings.json also defer.
  file.rename(file.path(fx$old, "addin_settings.json"), file.path(fx$old, "settings.bak"))
  saveRDS("plan", file.path(fx$old, "default_permission_mode.rds"))
  expect_identical(as.character(.aui_migration_step(fx$ctx)), "deferred")
  unlink(file.path(fx$old, "default_permission_mode.rds"))
  expect_identical(as.character(.aui_storage_migrate_now()), "complete")
})

test_that("an unwritable parent folder fails softly and keeps the old layout", {
  fx <- storage_fixture()
  seed_old_layout(fx)
  # Inside HOME so the legacy folder still belongs to this root (Plan 195).
  parent <- file.path(fx$home, "readonly")
  dir.create(parent)
  withr::local_envvar(SHINYASSISTANTUI_HOME = file.path(parent, "sub", ".shinyassistantui"))
  Sys.chmod(parent, "0555")
  withr::defer(Sys.chmod(parent, "0755"))
  skip_if(suppressWarnings(dir.create(file.path(parent, "probe"))),
          "running with privileges that ignore modes")
  ctx <- .aui_storage_ctx()
  expect_identical(as.character(.aui_migration_step(ctx)), "failed")
  expect_false(.aui_layout_complete())
  expect_identical(.aui_storage_path("session_map"), file.path(fx$old, "session_map.rds"))
  # Old target folder read-only too: settings still readable from the old place.
  expect_identical(.read_addin_settings()$composerDensity, "comfortable")
})

test_that("two concurrent migrators (separate processes) produce one complete layout", {
  skip_on_cran()
  skip_if_not_installed("callr")
  skip_if_not_installed("pkgload")
  fx <- storage_fixture()
  seed_old_layout(fx, sessions = 200L)
  pkg <- normalizePath(testthat::test_path("..", ".."))
  worker <- function(pkg, home, root, kiro) {
    Sys.setenv(HOME = home, SHINYASSISTANTUI_HOME = root, SHINYASSISTANTUI_KIRO_SESSIONS_DIR = kiro)
    suppressMessages(pkgload::load_all(pkg, quiet = TRUE, helpers = FALSE, compile = FALSE))
    ns <- asNamespace("shinyAssistantUI")
    as.character(ns$.aui_storage_migrate_now(busy_wait = 0.01, max_busy = 2000L))
  }
  args <- list(pkg, fx$home, fx$root, fx$kiro_sessions)
  a <- callr::r_bg(worker, args = args)
  b <- callr::r_bg(worker, args = args)
  a$wait(180000); b$wait(180000)
  expect_identical(a$get_result(), "complete")
  expect_identical(b$get_result(), "complete")
  expect_true(.aui_layout_complete())
  expect_identical(readRDS(file.path(fx$root, "claude", "session_map.rds")),
                   readRDS(file.path(fx$old, "session_map.rds")))
  expect_identical(.read_addin_settings()$modeVisibility, list(showBypass = FALSE, showYolo = TRUE))
  leftovers <- list.files(fx$root, pattern = "\\.migrate-|\\.tmp-", recursive = TRUE, all.files = TRUE)
  expect_length(leftovers, 0L)
  expect_false(dir.exists(file.path(fx$root, ".migrate.lock")))
})

test_that("drift guard: old-only changes are copied, both-changed maps are unioned, others keep new", {
  fx <- storage_fixture()
  seed_old_layout(fx)
  .aui_storage_migrate_now()
  old <- function(name) file.path(fx$old, name)
  new <- function(...) file.path(fx$root, ...)
  # An old-version process keeps writing the old files after migration.
  Sys.sleep(1.1)
  map_old <- readRDS(old("session_map.rds")); map_old$thread_old <- "s-old"
  saveRDS(map_old, old("session_map.rds"))
  map_new <- readRDS(new("claude", "session_map.rds")); map_new$thread_new <- "s-new"
  saveRDS(map_new, new("claude", "session_map.rds"))
  saveRDS(list("/p/a" = c("claude-1", "kiro-1", "claude-3"), "/p/b" = "claude-2"), old("archived.rds"))
  writeLines('{"backend":"kiro"}', old("backend.json"))                     # only old changed
  writeLines('{"enabled":true}', old("run_r_output_review.json"))           # both changed
  writeLines('{"enabled":false,"x":1}', new("shared", "run_r_output_review.json"))
  # This version's own old-pinned session changed a setting in the old file.
  doc <- .read_addin_settings_document(old("addin_settings.json"))
  expect_identical(.transact_addin_setting("composerDensity", doc$revisions$composerDensity,
                                           "compact", path = old("addin_settings.json"))$category, "ok")

  result <- .aui_storage_startup(pin = FALSE)
  keys <- vapply(result$events, `[[`, "", "key")
  expect_setequal(keys, c("session_map", "archived", "backend", "run_r_review", "settings"))
  map <- readRDS(new("claude", "session_map.rds"))
  expect_identical(map$thread_old, "s-old")
  expect_identical(map$thread_new, "s-new")
  expect_identical(readRDS(new("claude", "archived.rds"))$`/p/a`, c("claude-1", "claude-3"))
  expect_identical(jsonlite::fromJSON(new("shared", "backend.json"))$backend, "kiro")
  expect_identical(jsonlite::fromJSON(new("shared", "run_r_output_review.json"))$x, 1L)
  expect_identical(.read_addin_settings()$composerDensity, "compact")
  log <- readLines(new("logs", "storage-events.log"))
  expect_true(any(grepl('"event":"drift"', log)))
  # Idempotent: nothing more to reconcile.
  expect_length(.aui_storage_startup(pin = FALSE)$events, 0L)
})

test_that("a pinned app process keeps its startup layout; the next launch switches", {
  fx <- storage_fixture()
  seed_old_layout(fx)
  .aui_storage_startup(pin = TRUE)
  .aui_storage_migrate_now()
  expect_identical(.aui_storage_path("session_map"), file.path(fx$old, "session_map.rds"))
  .aui_storage_unpin()
  expect_identical(.aui_storage_path("session_map"), file.path(fx$root, "claude", "session_map.rds"))
})

test_that("background migration never runs in the caller and each tick stays small", {
  skip_if_not_installed("later")
  fx <- storage_fixture()
  # Warm up in a scratch root first: under load_all the package is not
  # byte-compiled, so the first calls pay JIT compilation (an installed package
  # is byte-compiled at install time). The budget applies to warm ticks.
  # R compiles a closure only after a few calls, so warm up three rounds.
  for (round in 1:3) {
    scratch <- withr::local_tempdir()
    withr::with_envvar(c(HOME = scratch, SHINYASSISTANTUI_HOME = file.path(scratch, ".s")), {
      seed_old_layout(list(old = file.path(scratch, ".claude_addin"),
                           kiro_sessions = fx$kiro_sessions), sessions = 1000L)
      warm <- .aui_storage_start_background(delay = 0, tick = 0)
      deadline <- Sys.time() + 30
      while (!grepl("pruned", warm$state$status) && Sys.time() < deadline) later::run_now(0.01)
      warm$cancel()
    })
  }
  .aui_storage_reset()
  seed_old_layout(fx, sessions = 1000L)
  gc()
  started <- proc.time()[["elapsed"]]
  job <- .aui_storage_start_background(delay = 0, tick = 0)
  elapsed <- proc.time()[["elapsed"]] - started
  on.exit(job$cancel(), add = TRUE)
  # Nothing happened synchronously.
  expect_false(dir.exists(fx$root))
  expect_identical(job$state$status, "scheduled")
  expect_lt(elapsed, 0.1)
  deadline <- Sys.time() + 30
  while (!grepl("pruned", job$state$status) && Sys.time() < deadline) later::run_now(0.01)
  expect_match(job$state$status, "^complete")
  expect_true(.aui_layout_complete())
  expect_identical(length(readRDS(file.path(fx$root, "claude", "session_map.rds"))), 1000L)
  expect_gte(length(job$state$ticks_ms), length(.aui_migration_items) + 1L)
  # Budget ~20 ms per tick. CPU time is asserted (the shared test container
  # adds scheduling noise to wall time); wall time is reported and bounded.
  # Idle (load_all): the largest tick takes ~18-21 ms CPU, the median tick ~10 ms
  # wall, and the whole migration ~120 ms CPU / ~180-290 ms wall. Under the full
  # suite single ticks stall, so the bounds are 60 ms CPU for the largest tick
  # (3x idle: 10x would exceed doing the whole migration in one tick, which is the
  # regression to catch) and 100 ms wall for the median tick (10x idle).
  ticks <- paste(round(job$state$ticks_ms, 1), collapse = ",")
  message(sprintf("[storage migration perf] schedule %.1f ms; cpu ms per tick max %.1f, sum %.1f; wall ms per tick median %.1f, max %.1f, sum %.1f",
                  elapsed * 1000, max(job$state$ticks_cpu_ms), sum(job$state$ticks_cpu_ms),
                  stats::median(job$state$ticks_ms), max(job$state$ticks_ms), sum(job$state$ticks_ms)))
  expect_lt(max(job$state$ticks_cpu_ms), 60, label = paste("cpu ms per tick; wall:", ticks))
  expect_lt(stats::median(job$state$ticks_ms), 100, label = ticks)
})

test_that("job logs: new files go to logs/jobs; retention keeps 30 days and 200 files", {
  skip_if_not_installed("later")
  fx <- storage_fixture()
  path <- .claude_bg_log_path(list(workspace = TRUE), 5000L, "n", 2L, backend = "kiro")
  expect_identical(dirname(path), file.path(fx$root, "logs", "jobs"))
  expect_match(basename(path), "^kiro-workspace-[0-9T]+-g2-p5000\\.log$")
  old_logs <- file.path(fx$old, "logs"); dir.create(old_logs, recursive = TRUE)
  new_logs <- file.path(fx$root, "logs", "jobs")
  now <- Sys.time()
  make <- function(directory, n, age_days, prefix) {
    files <- file.path(directory, sprintf("%s-%03d.log", prefix, seq_len(n)))
    for (i in seq_along(files)) {
      writeLines("x", files[[i]])
      Sys.setFileTime(files[[i]], now - age_days * 86400 - i)
    }
    files
  }
  expired <- make(old_logs, 5, 40, "chat")
  recent_old <- make(old_logs, 3, 1, "workspace")
  many <- make(new_logs, 230, 2, "claude-chat")
  candidates <- .aui_logs_prune_candidates(.aui_log_dirs(fx$ctx), now = now)
  expect_setequal(candidates, c(expired, many[201:230]))       # oldest beyond 200 go
  job <- .aui_storage_start_background(delay = 0, tick = 0, migrate = FALSE, prune_batch = 7L)
  on.exit(job$cancel(), add = TRUE)
  deadline <- Sys.time() + 20
  while (!grepl("pruned", job$state$status) && Sys.time() < deadline) later::run_now(0.01)
  expect_identical(job$state$pruned, 35L)
  expect_true(all(file.exists(recent_old)))
  expect_length(list.files(new_logs), 200L)
  expect_true(all(file.exists(many[1:200])))
})

test_that("Kiro permission mode persists in kiro/settings.json; explicit launch value wins", {
  fx <- storage_fixture()
  expect_identical(.read_kiro_permission_mode(), "ask")
  expect_true(.write_kiro_permission_mode("trust_all"))
  expect_identical(.read_kiro_permission_mode(), "trust_all")
  expect_false(.write_kiro_permission_mode("bypassPermissions"))
  expect_identical(.kiro_resolve_permission_mode(NULL), "trust_all")
  expect_identical(.kiro_resolve_permission_mode("default"), "trust_all")
  expect_identical(.kiro_resolve_permission_mode("ask"), "ask")
  expect_identical(.read_kiro_permission_mode(), "trust_all")   # explicit is not persisted

  # Composer switch: persisted only after the adapter accepted it.
  state <- new.env(); state$mode <- "trust_all"; state$fail <- FALSE
  handler <- function(...) NULL
  attr(handler, "action_handler") <- function(id, thread_id = NULL, send_action_result = function(...) NULL) {
    if (!state$fail) state$mode <- sub("^permissions:", "", id)
  }
  attr(handler, "permission_mode") <- function() state$mode
  wrapped <- .kiro_persist_permission_mode(handler)
  attr(wrapped, "action_handler")("permissions:ask", "t1")
  expect_identical(.read_kiro_permission_mode(), "ask")
  state$fail <- TRUE
  attr(wrapped, "action_handler")("permissions:trust_all", "t1")
  expect_identical(.read_kiro_permission_mode(), "ask")
  # A malformed file falls back to "ask" and is repaired by the next write.
  writeLines("{not json", .kiro_settings_path())
  expect_identical(.read_kiro_permission_mode(), "ask")
  expect_true(.write_kiro_permission_mode("trust_all"))
  expect_identical(.read_kiro_permission_mode(), "trust_all")
})

test_that("kiro_addin() resolves the persisted mode at launch unless given explicitly", {
  fx <- storage_fixture()
  .write_kiro_permission_mode("trust_all")
  captured <- list()
  testthat::local_mocked_bindings(
    .claude_chat_app = function(...) { captured[[length(captured) + 1L]] <<- list(...); "app" },
    .run_claude_gadget = function(app, viewer) "ran"
  )
  testthat::local_mocked_bindings(isAvailable = function(...) FALSE, .package = "rstudioapi")
  kiro_addin(project = fx$home, background = FALSE)
  kiro_addin(project = fx$home, permission_mode = "ask", background = FALSE)
  expect_identical(captured[[1L]]$permission_mode, "trust_all")
  expect_identical(captured[[2L]]$permission_mode, "ask")
  expect_identical(.read_kiro_permission_mode(), "trust_all")
})

# ── Plan 195: isolation and fresh installs ─────────────────────────────────────

test_that("a storage override outside HOME never uses that HOME's ~/.claude_addin", {
  # The 2026-12-04 gate set SHINYASSISTANTUI_HOME to a temp folder but kept the
  # real HOME: the migration then read the real ~/.claude_addin and rewrote its
  # MIGRATED.txt. The legacy folder must belong to the same home as the root.
  real_home <- withr::local_tempdir()
  dir.create(file.path(real_home, ".claude_addin"))
  saveRDS(list(t = "s"), file.path(real_home, ".claude_addin", "session_map.rds"))
  writeLines("original note", file.path(real_home, ".claude_addin", "MIGRATED.txt"))
  elsewhere <- withr::local_tempdir()
  withr::local_envvar(HOME = real_home, SHINYASSISTANTUI_HOME = file.path(elsewhere, "storage"),
                      SHINYASSISTANTUI_STORAGE_MIGRATION = NA)
  .aui_storage_reset(); withr::defer(.aui_storage_reset())
  ctx <- .aui_storage_ctx()
  expect_false(startsWith(normalizePath(ctx$old, mustWork = FALSE),
                          normalizePath(real_home, mustWork = FALSE)))
  expect_identical(as.character(.aui_storage_migrate_now()), "complete")
  expect_identical(readLines(file.path(real_home, ".claude_addin", "MIGRATED.txt")), "original note")
  expect_true(startsWith(.aui_storage_path("session_map"), file.path(elsewhere, "storage")))
})

test_that("an override inside HOME still migrates from that HOME's ~/.claude_addin", {
  fx <- storage_fixture()
  seed_old_layout(fx)
  expect_identical(.aui_storage_ctx()$old, fx$old)
  expect_identical(as.character(.aui_storage_migrate_now()), "complete")
  expect_true(file.exists(file.path(fx$old, "MIGRATED.txt")))
})

test_that("a fresh install uses the new layout at once and never creates ~/.claude_addin", {
  fx <- storage_fixture()
  expect_false(dir.exists(fx$old))
  expect_identical(.aui_storage_path("session_map"), file.path(fx$root, "claude", "session_map.rds"))
  .aui_storage_pin(); withr::defer(.aui_storage_unpin())
  expect_true(.aui_layout_complete())
  expect_identical(.transact_addin_setting("composerDensity", 0, "compact")$category, "ok")
  expect_false(dir.exists(fx$old))
  # The background migration still records the completed layout on disk.
  expect_identical(as.character(.aui_storage_migrate_now()), "complete")
  expect_true(isTRUE(jsonlite::fromJSON(file.path(fx$root, "layout.json"))$complete))
  expect_false(dir.exists(fx$old))
})

# ── 0.5.8.9049: an override inside HOME next to an already migrated legacy folder ──

test_that("an override inside HOME skips a legacy folder that was already migrated", {
  # The legacy folder carries MIGRATED.txt: its data now lives in another root.
  # A new SHINYASSISTANTUI_HOME under HOME must not keep writing diagnostics and
  # the rest into ~/.claude_addin just because that folder still exists.
  fx <- storage_fixture()
  dir.create(fx$old)
  writeLines("copied elsewhere", file.path(fx$old, "MIGRATED.txt"))
  root <- file.path(fx$home, "aui-storage-new")
  withr::local_envvar(SHINYASSISTANTUI_HOME = root)
  .aui_storage_reset()
  ctx <- .aui_storage_ctx()
  expect_identical(ctx$old, fx$old)
  expect_true(.aui_layout_complete())
  expect_identical(.aui_storage_path("diagnostics"), file.path(root, "diagnostics"))
  expect_identical(.aui_storage_path("session_map"), file.path(root, "claude", "session_map.rds"))
  expect_false(dir.exists(file.path(fx$old, "diagnostics")))
})

test_that("an override inside HOME keeps sharing a legacy folder that is not migrated", {
  fx <- storage_fixture()
  dir.create(fx$old)
  root <- file.path(fx$home, "aui-storage-new")
  withr::local_envvar(SHINYASSISTANTUI_HOME = root)
  .aui_storage_reset()
  expect_false(.aui_layout_complete())
  expect_identical(.aui_storage_path("diagnostics"), file.path(fx$old, "diagnostics"))
})

test_that("the default root still reads MIGRATED.txt alone as nothing (layout.json decides)", {
  fx <- storage_fixture()
  dir.create(fx$old)
  writeLines("note", file.path(fx$old, "MIGRATED.txt"))
  for (value in list(NA, fx$root)) {
    withr::local_envvar(SHINYASSISTANTUI_HOME = value)
    .aui_storage_reset()
    expect_false(isTRUE(.aui_storage_ctx()$override))
    expect_false(.aui_layout_complete())
    expect_identical(.aui_storage_path("diagnostics"), file.path(fx$old, "diagnostics"))
  }
})

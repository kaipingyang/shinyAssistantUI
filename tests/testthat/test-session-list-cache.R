# 0.5.8.9026: cached session lists. Synthetic stores only (temporary
# CLAUDE_CONFIG_DIR / Kiro roots); nothing reads the real ~/.claude or ~/.kiro.

claude_line <- function(session_id, text, cwd, ts = "2026-12-01T10:00:00.000Z") {
  sprintf(paste0(
    '{"type":"user","uuid":"%s-u","sessionId":"%s","cwd":"%s","timestamp":"%s",',
    '"message":{"role":"user","content":"%s"}}'
  ), session_id, session_id, cwd, ts, text)
}

make_claude_store <- function() {
  config <- tempfile("claude-config-")
  project <- normalizePath(tempfile("claude-proj-"), mustWork = FALSE)
  dir.create(project)
  project <- normalizePath(project)
  withr::local_envvar(CLAUDE_CONFIG_DIR = config, .local_envir = parent.frame())
  dir <- ClaudeAgentSDK:::.get_project_dir(project)
  dir.create(dir, recursive = TRUE)
  list(config = config, project = project, dir = dir)
}

write_claude_session <- function(store, id, text, mtime = NULL) {
  path <- file.path(store$dir, paste0(id, ".jsonl"))
  writeLines(claude_line(id, text, store$project), path)
  if (!is.null(mtime)) Sys.setFileTime(path, mtime)
  path
}

counting_api <- function() {
  api <- shinyAssistantUI:::.claude_session_list_api()
  reads <- new.env()
  reads$n <- 0L
  read <- api$.read_session_lite
  api$.read_session_lite <- function(file_path) {
    reads$n <- reads$n + 1L
    read(file_path)
  }
  list(api = api, reads = reads)
}

ids <- function(sessions) vapply(sessions, function(s) s$session_id, character(1))

test_that("a file's stamp does not depend on the other files stamped with it", {
  dir <- tempfile("stamps-")
  dir.create(dir)
  small <- file.path(dir, "small.json")
  big <- file.path(dir, "big.json")
  writeLines("x", small)
  writeLines(strrep("x", 5000), big)
  # Different sub-second digits and sizes of different widths: format() on the
  # whole vector used to pad and round every element to a common width.
  Sys.setFileTime(small, as.POSIXct(1797240852.0956590, origin = "1970-01-01"))
  Sys.setFileTime(big, as.POSIXct(1797240852.1056592, origin = "1970-01-01"))
  alone <- shinyAssistantUI:::.session_file_stamps(small)
  together <- shinyAssistantUI:::.session_file_stamps(c(small, big))
  expect_identical(together[[1L]], alone)
  expect_identical(together[[2L]], shinyAssistantUI:::.session_file_stamps(big))
})

test_that("cached Claude listing equals ClaudeAgentSDK::list_sessions and rereads only changes", {
  skip_if_not_installed("ClaudeAgentSDK")
  skip_if(is.null(shinyAssistantUI:::.claude_session_list_api()), "SDK helpers changed")
  store <- make_claude_store()
  a <- "11111111-1111-4111-8111-111111111111"
  b <- "22222222-2222-4222-8222-222222222222"
  c <- "33333333-3333-4333-8333-333333333333"
  write_claude_session(store, a, "first prompt", Sys.time() - 300)
  write_claude_session(store, b, "second prompt", Sys.time() - 200)
  writeLines("not a session", file.path(store$dir, "notes.jsonl"))
  probe <- counting_api()

  first <- shinyAssistantUI:::.claude_list_sessions_cached(store$project, api = probe$api)
  expect_identical(first, ClaudeAgentSDK::list_sessions(directory = store$project))
  expect_identical(ids(first), c(b, a))
  expect_identical(probe$reads$n, 2L)

  again <- shinyAssistantUI:::.claude_list_sessions_cached(store$project, api = probe$api)
  expect_identical(again, first)
  expect_identical(probe$reads$n, 2L)          # warm: nothing reread

  write_claude_session(store, c, "third prompt")                       # added
  writeLines(c(claude_line(a, "first prompt", store$project),
               claude_line(a, "more text", store$project)),
             file.path(store$dir, paste0(a, ".jsonl")))                 # modified
  unlink(file.path(store$dir, paste0(b, ".jsonl")))                    # deleted
  changed <- shinyAssistantUI:::.claude_list_sessions_cached(store$project, api = probe$api)
  expect_identical(changed, ClaudeAgentSDK::list_sessions(directory = store$project))
  expect_setequal(ids(changed), c(a, c))
  expect_identical(probe$reads$n, 4L)          # only the added and modified files

  limited <- shinyAssistantUI:::.claude_list_sessions_cached(store$project, limit = 1L,
                                                             api = probe$api)
  expect_identical(limited, ClaudeAgentSDK::list_sessions(directory = store$project, limit = 1L))
})

test_that("list_claude_sessions keeps its row shape through the cache", {
  skip_if_not_installed("ClaudeAgentSDK")
  store <- make_claude_store()
  id <- "44444444-4444-4444-8444-444444444444"
  write_claude_session(store, id, "hello there")
  rows <- list_claude_sessions(store$project, limit = NULL, archived_ids = id)
  expect_length(rows, 1L)
  expect_identical(rows[[1L]]$id, id)
  expect_identical(rows[[1L]]$preview, "hello there")
  expect_true(rows[[1L]]$archived)
})

test_that("worktree list is reused until the repository's worktrees folder changes", {
  skip_if(Sys.which("git") == "", "git not available")
  skip_if_not_installed("ClaudeAgentSDK")
  api <- shinyAssistantUI:::.claude_session_list_api()
  skip_if(is.null(api))
  repo <- normalizePath(tempfile("wt-repo-"), mustWork = FALSE)
  dir.create(repo)
  q <- function(...) suppressWarnings(system2("git", c("-C", shQuote(repo), ...),
                                              stdout = FALSE, stderr = FALSE))
  q("init", "-q"); q("config", "user.email", "t@example.com"); q("config", "user.name", "t")
  writeLines("x", file.path(repo, "a.R")); q("add", "."); q("commit", "-qm", "one")
  calls <- 0L
  real <- api$.get_worktree_paths
  api$.get_worktree_paths <- function(cwd) { calls <<- calls + 1L; real(cwd) }
  repo <- api$.canonicalize_path(repo)

  first <- shinyAssistantUI:::.claude_worktree_paths_cached(api, repo)
  second <- shinyAssistantUI:::.claude_worktree_paths_cached(api, repo)
  expect_identical(first, second)
  expect_identical(calls, 1L)

  other <- file.path(dirname(repo), paste0(basename(repo), "-wt"))
  q("worktree", "add", "-q", shQuote(other))
  third <- shinyAssistantUI:::.claude_worktree_paths_cached(api, repo)
  expect_identical(calls, 2L)
  expect_length(third, 2L)
  # From inside the linked worktree the common dir is the main repository's.
  expect_identical(
    normalizePath(shinyAssistantUI:::.claude_git_common_dir(other)),
    normalizePath(file.path(repo, ".git"))
  )
})

# ---- Kiro ------------------------------------------------------------------

write_kiro_v1 <- function(root, id, cwd, updated, title = NULL, prompt = "hi") {
  header <- list(session_id = id, cwd = cwd, created_at = updated, updated_at = updated,
                 session_state = list(blob = strrep("x", 2000)))
  if (!is.null(title)) header$title <- title
  writeLines(jsonlite::toJSON(header, auto_unbox = TRUE), file.path(root, paste0(id, ".json")))
  writeLines(sprintf('{"kind":"Prompt","data":{"content":[{"kind":"text","data":"%s"}]}}', prompt),
             file.path(root, paste0(id, ".jsonl")))
}

write_kiro_v2 <- function(base, id, cwd, updated, prompt = "v2 hi") {
  dir <- file.path(base, "hash1", id)
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  header <- list(id = id, workspacePaths = list(cwd), createdAt = updated,
                 lastModifiedAt = updated)
  writeLines(jsonlite::toJSON(header, auto_unbox = TRUE), file.path(dir, "session.json"))
  writeLines(sprintf('{"id":"m1","payload":{"type":"user","content":["%s"]}}', prompt),
             file.path(dir, "messages.jsonl"))
}

make_kiro_store <- function() {
  base <- tempfile("kiro-sessions-")
  root <- file.path(base, "cli")
  dir.create(root, recursive = TRUE)
  project <- normalizePath(tempfile("kiro-proj-"), mustWork = FALSE)
  dir.create(project)
  list(base = base, root = root, project = normalizePath(project))
}

test_that("Kiro listing reparses only new or changed headers, both stores", {
  store <- make_kiro_store()
  write_kiro_v1(store$root, "v1a", store$project, "2026-12-01T10:00:00Z", title = "Alpha")
  write_kiro_v1(store$root, "v1other", "/somewhere/else", "2026-12-01T11:00:00Z")
  write_kiro_v2(store$base, "sess_b", store$project, "2026-12-02T10:00:00Z")
  parsed <- 0L
  real_v1 <- shinyAssistantUI:::.kiro_read_session_header
  real_v2 <- shinyAssistantUI:::.kiro_read_v2_header
  testthat::local_mocked_bindings(
    .kiro_read_session_header = function(path, ...) { parsed <<- parsed + 1L; real_v1(path, ...) },
    .kiro_read_v2_header = function(path, ...) { parsed <<- parsed + 1L; real_v2(path, ...) }
  )
  first <- shinyAssistantUI:::list_kiro_sessions(store$project, root = store$root)
  expect_identical(vapply(first, `[[`, character(1), "id"), c("sess_b", "v1a"))
  expect_identical(first[[2L]]$title, "Alpha")
  expect_identical(parsed, 3L)

  again <- shinyAssistantUI:::list_kiro_sessions(store$project, root = store$root)
  expect_identical(again, first)
  expect_identical(parsed, 3L)                  # warm: no header parsed

  write_kiro_v1(store$root, "v1c", store$project, "2026-12-03T10:00:00Z", title = "Gamma")
  write_kiro_v1(store$root, "v1a", store$project, "2026-12-04T10:00:00Z", title = "Alpha 2")
  unlink(file.path(store$base, "hash1", "sess_b"), recursive = TRUE)
  changed <- shinyAssistantUI:::list_kiro_sessions(store$project, root = store$root)
  expect_identical(vapply(changed, `[[`, character(1), "id"), c("v1a", "v1c"))
  expect_identical(changed[[1L]]$title, "Alpha 2")
  expect_identical(parsed, 5L)                  # only the two written headers

  all <- shinyAssistantUI:::list_kiro_sessions(NULL, root = store$root)
  expect_setequal(vapply(all, `[[`, character(1), "id"), c("v1a", "v1c", "v1other"))
  expect_identical(parsed, 5L)
})

# Under the full suite (parallel workers on a 4-CPU container) one sample can stall
# for reasons unrelated to the cache. So each listing is the median of 7 warm runs
# against 250 ms, about 10x the idle value; the cold listing that parses every file is
# timed once and only printed (it is the regression this gate is meant to catch).
test_that("warm session listing takes < 250 ms (300 Claude + 300 Kiro sessions, median of 7)", {
  skip_on_cran()
  skip_if_not_installed("ClaudeAgentSDK")
  skip_if(is.null(shinyAssistantUI:::.claude_session_list_api()))
  claude <- make_claude_store()
  for (i in seq_len(300)) {
    id <- sprintf("%08d-0000-4000-8000-%012d", i, i)
    write_claude_session(claude, id, paste("prompt", i))
  }
  kiro <- make_kiro_store()
  for (i in seq_len(150)) {
    write_kiro_v1(kiro$root, sprintf("v1-%03d", i), kiro$project, "2026-12-01T10:00:00Z")
    write_kiro_v2(kiro$base, sprintf("sess_%03d", i), kiro$project, "2026-12-01T10:00:00Z")
  }
  once <- function(f) { start <- proc.time()[["elapsed"]]; f(); proc.time()[["elapsed"]] - start }
  claude_cold <- once(function() list_claude_sessions(claude$project, limit = NULL))
  kiro_cold <- once(function() shinyAssistantUI:::list_kiro_sessions(kiro$project, root = kiro$root))
  warm <- function(f) stats::median(vapply(1:7, function(i) once(f), numeric(1)))
  claude_warm <- warm(function() list_claude_sessions(claude$project, limit = NULL))
  kiro_warm <- warm(function() shinyAssistantUI:::list_kiro_sessions(kiro$project, root = kiro$root))
  message(sprintf("[session list perf] Claude cold %.0f ms, warm %.0f ms; Kiro cold %.0f ms, warm %.0f ms",
                  claude_cold * 1000, claude_warm * 1000, kiro_cold * 1000, kiro_warm * 1000))
  expect_lt(claude_warm, 0.250, label = sprintf("Claude warm %.0f ms", claude_warm * 1000))
  expect_lt(kiro_warm, 0.250, label = sprintf("Kiro warm %.0f ms", kiro_warm * 1000))
})

test_that("0.5.8.9042: a budgeted scan reads in steps and ends with the full list", {
  skip_if_not_installed("ClaudeAgentSDK")
  skip_if(is.null(shinyAssistantUI:::.claude_session_list_api()), "SDK helpers changed")
  store <- make_claude_store()
  for (i in 1:12) {
    write_claude_session(store, sprintf("%08d-1111-4111-8111-111111111111", i),
                         paste("prompt", i), Sys.time() - 100 * i)
  }
  rm(list = ls(shinyAssistantUI:::.session_list_cache$claude_dirs, all.names = TRUE),
     envir = shinyAssistantUI:::.session_list_cache$claude_dirs)
  probe <- counting_api()
  listing <- function() shinyAssistantUI:::.claude_list_sessions_cached(store$project, api = probe$api)
  # A zero budget still reads one transcript per step.
  steps <- 0L
  repeat {
    steps <- steps + 1L
    step <- shinyAssistantUI:::.session_list_budgeted(listing, secs = 1e-9)
    if (isTRUE(step$complete) || steps > 40L) break
  }
  expect_true(step$complete)
  expect_gt(steps, 1L)
  expect_identical(probe$reads$n, 12L)            # each transcript read once
  expect_setequal(ids(step$value), ids(ClaudeAgentSDK::list_sessions(store$project)))
  expect_false(isTRUE(shinyAssistantUI:::.session_list_budget$active))
})

test_that("0.5.8.9042: inside a budget git worktree list runs as a child; the step waits for it", {
  skip_if(!nzchar(Sys.which("git")))
  repo <- normalizePath(tempfile("wt-repo-"), mustWork = FALSE)
  dir.create(repo)
  system2("git", c("-C", repo, "init", "-q"), stdout = FALSE, stderr = FALSE)
  jobs <- shinyAssistantUI:::.session_list_cache$worktree_jobs
  on.exit(rm(list = ls(jobs, all.names = TRUE), envir = jobs), add = TRUE)
  first <- shinyAssistantUI:::.session_list_budgeted(
    function() shinyAssistantUI:::.claude_worktree_paths_async(normalizePath(repo)), secs = 5
  )
  if (is.null(first$value)) {
    expect_false(first$complete)
    expect_length(first$waits, 1L)
    woke <- FALSE
    shinyAssistantUI:::.session_list_schedule(first$waits, function() woke <<- TRUE)
    deadline <- Sys.time() + 10
    while (!woke && Sys.time() < deadline) later::run_now(0.1)
    expect_true(woke)
    first <- shinyAssistantUI:::.session_list_budgeted(
      function() shinyAssistantUI:::.claude_worktree_paths_async(normalizePath(repo)), secs = 5
    )
  }
  expect_true(first$complete)
  expect_identical(normalizePath(first$value), normalizePath(repo))
})

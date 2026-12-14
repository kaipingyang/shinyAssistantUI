# Before/after timings for the 0.5.8.9025-9027 R-side performance work.
#
#   Rscript tests/verify/benchmark_incremental_r.R <library dir> <section>
#
# <library dir> is a temporary library with shinyAssistantUI installed
# (byte-compiled, as users run it; `R CMD INSTALL --library=<dir> <checkout>`),
# so the same script times an old version (before) and this one (after). <section>: workspace | sessions |
# history | all. Everything runs on synthetic data in a temporary HOME: no real
# ~/.claude, ~/.kiro or project files are read.
args <- commandArgs(trailingOnly = TRUE)
lib <- normalizePath(args[[1L]], mustWork = TRUE)
section <- if (length(args) >= 2L) args[[2L]] else "all"
`%||%` <- function(a, b) if (is.null(a) || !length(a)) b else a
home <- tempfile("bench-home-"); dir.create(home)
Sys.setenv(HOME = home, SHINYASSISTANTUI_HOME = file.path(home, ".sau"))
.libPaths(c(lib, .libPaths()))   # workers started by the package find the same copy
ns <- asNamespace("shinyAssistantUI")
cat(sprintf("shinyAssistantUI %s from %s\n", getNamespaceVersion(ns), dirname(getNamespaceInfo(ns, "path"))))
elapsed <- function(expr) {
  start <- proc.time()[["elapsed"]]
  force(expr)
  proc.time()[["elapsed"]] - start
}
row <- function(label, seconds) cat(sprintf("  %-46s %9.1f ms\n", label, seconds * 1000))
git <- function(repo, ...) invisible(suppressWarnings(system2(
  "git", c("-C", shQuote(repo), ...), stdout = FALSE, stderr = FALSE)))

bench_workspace <- function() {
  cat("[workspace] synthetic git repo: 6000 tracked + 20000 ignored files\n")
  repo <- file.path(tempdir(), "bench-repo"); dir.create(repo)
  git(repo, "init", "-q"); git(repo, "config", "user.email", "b@example.com")
  git(repo, "config", "user.name", "b")
  for (d in sprintf("pkg%02d/R", 1:30)) dir.create(file.path(repo, d), recursive = TRUE)
  tracked <- sprintf("pkg%02d/R/file_%04d.R", rep(1:30, each = 200), seq_len(6000))
  for (f in tracked) writeLines("x", file.path(repo, f))
  dir.create(file.path(repo, "zz_build"))
  writeLines("zz_build/", file.path(repo, ".gitignore"))
  for (i in 1:200) {
    d <- file.path(repo, "zz_build", sprintf("chunk%03d", i)); dir.create(d)
    file.create(file.path(d, sprintf("out_%03d.o", 1:100)))
  }
  git(repo, "add", "."); git(repo, "commit", "-qm", "init")
  cache <- tempfile("ws-cache")
  provider <- ns$.make_addin_workspace_search_provider(repo, cache_path = cache)
  row("cold first @ (no cache)", elapsed(provider("s")))
  keys <- c("s", "se", "ser", "serv", "server", "fil", "file_0", "zzzq")
  # Warm keystrokes: memo hit, search only.
  times <- vapply(keys, function(q) elapsed(provider(q)), numeric(1))
  row("keystroke, median (warm memo)", stats::median(times))
  row("keystroke, max (warm memo)", max(times))
  cat("  per key ms:", paste(sprintf("%s=%.0f", keys, times * 1000), collapse = " "), "\n")
  index <- attr(provider, "peek_index")()
  cat(sprintf("  index entries %d\n", length(index)))
  search_only <- vapply(keys, function(q) {
    min(vapply(1:3, function(i) elapsed(ns$.addin_workspace_search(index, q)), numeric(1)))
  }, numeric(1))
  row("search() on 10k entries, max over keys", max(search_only))
  # A commit, then the first @ after the memo's HEAD check expires.
  writeLines("y", file.path(repo, "pkg01/R/new_after_commit.R"))
  git(repo, "add", "."); git(repo, "commit", "-qm", "two")
  provider2 <- ns$.make_addin_workspace_search_provider(repo, cache_path = cache)
  t_commit <- elapsed(hits <- provider2("new_after"))
  row("first @ after a commit", t_commit)
  cat(sprintf("  new file found at once: %s\n",
              any(vapply(hits, function(h) grepl("new_after_commit", h$path), logical(1)))))
  jobs <- get0(".addin_workspace_jobs", envir = ns, inherits = FALSE)
  if (is.environment(jobs)) {
    for (key in ls(jobs)) {
      p <- get(key, envir = jobs)
      deadline <- Sys.time() + 120
      while (p$is_alive() && Sys.time() < deadline) Sys.sleep(0.1)
    }
  }
}

# Read-only on a real checkout (BENCH_REAL_REPO): the cache claims the
# parent commit, so the lookup sees "HEAD moved by one commit". Only git
# read commands run in the repo; the cache lives in the temporary HOME.
bench_workspace_real <- function(repo) {
  cat(sprintf("[workspace-real] %s, cache at HEAD~1\n", basename(repo)))
  parent <- system2("git", c("-C", shQuote(repo), "rev-parse", "HEAD~1"), stdout = TRUE)
  key <- normalizePath(repo, winslash = "/", mustWork = FALSE)
  cache <- tempfile("ws-cache")
  t_full <- elapsed(index <- ns$.addin_workspace_index(repo))
  row("full index build (git ls-files + R)", t_full)
  files <- vapply(Filter(function(x) identical(x$kind, "file"), index), `[[`, character(1), "path")
  if (is.function(ns$.addin_workspace_write_entry)) {
    dir.create(cache)
    ns$.addin_workspace_write_entry(ns$.addin_workspace_cache_file(cache, key), key, parent, files)
  } else {
    store <- list(); store[[key]] <- list(head = parent, index = index)
    saveRDS(store, cache)
  }
  provider <- ns$.make_addin_workspace_search_provider(repo, cache_path = cache)
  row("first @ after HEAD moved one commit", elapsed(provider("server")))
  row("next keystroke", elapsed(provider("serve")))
  jobs <- get0(".addin_workspace_jobs", envir = ns, inherits = FALSE)
  if (is.environment(jobs)) for (key in ls(jobs)) {
    p <- get(key, envir = jobs); deadline <- Sys.time() + 120
    while (p$is_alive() && Sys.time() < deadline) Sys.sleep(0.1)
  }
}

bench_sessions <- function() {
  cat("[sessions] synthetic: 3 Claude projects x 200 sessions (~300 KB each); Kiro 400 v1 + 400 v2\n")
  config <- file.path(home, ".claude"); Sys.setenv(CLAUDE_CONFIG_DIR = config)
  projects <- vapply(1:3, function(i) {
    p <- file.path(home, sprintf("proj%d", i)); dir.create(p); normalizePath(p)
  }, character(1))
  filler <- strrep("y", 3000)
  for (p in projects) {
    d <- ClaudeAgentSDK:::.get_project_dir(p); dir.create(d, recursive = TRUE)
    for (j in 1:200) {
      id <- sprintf("%08d-0000-4000-8000-%012d", j, match(p, projects))
      lines <- c(sprintf(paste0('{"type":"user","uuid":"u%d","sessionId":"%s","cwd":"%s",',
                                '"timestamp":"2026-12-01T10:00:00.000Z","message":{"role":"user",',
                                '"content":"prompt %d"}}'), j, id, p, j),
                 rep(sprintf('{"type":"assistant","uuid":"a","message":{"content":"%s"}}', filler), 100))
      writeLines(lines, file.path(d, paste0(id, ".jsonl")))
    }
  }
  kiro_base <- file.path(home, ".kiro", "sessions"); kiro_root <- file.path(kiro_base, "cli")
  dir.create(kiro_root, recursive = TRUE)
  state <- strrep("z", 200000)
  for (j in 1:400) {
    cwd <- projects[[(j %% 3) + 1L]]
    writeLines(sprintf(paste0('{"session_id":"v1-%03d","cwd":"%s","created_at":"2026-12-01T10:00:00Z",',
                              '"updated_at":"2026-12-01T10:00:00Z","title":"t%d","session_state":{"x":"%s"}}'),
                       j, cwd, j, state), file.path(kiro_root, sprintf("v1-%03d.json", j)))
    writeLines('{"kind":"Prompt","data":{"content":[{"kind":"text","data":"hi"}]}}',
               file.path(kiro_root, sprintf("v1-%03d.jsonl", j)))
    d <- file.path(kiro_base, sprintf("h%d", j %% 7), sprintf("sess_%03d", j)); dir.create(d, recursive = TRUE)
    writeLines(sprintf(paste0('{"id":"sess_%03d","workspacePaths":["%s"],"createdAt":"2026-12-01T10:00:00Z",',
                              '"lastModifiedAt":"2026-12-01T10:00:00Z","title":"v2 %d"}'), j, cwd, j),
               file.path(d, "session.json"))
    writeLines('{"id":"m","payload":{"type":"user","content":["hi"]}}', file.path(d, "messages.jsonl"))
  }
  claude_all <- function() for (p in projects) ns$list_claude_sessions(p, limit = NULL)
  row("Claude 3 projects, first call", elapsed(claude_all()))
  row("Claude 3 projects, next call", elapsed(claude_all()))
  row("Claude 1 project, next call", elapsed(ns$list_claude_sessions(projects[[1L]], limit = NULL)))
  kiro <- function() ns$list_kiro_sessions(projects[[1L]], root = kiro_root)
  row("Kiro list (one cwd), first call", elapsed(kiro()))
  row("Kiro list (one cwd), next call", elapsed(n <- kiro()))
  cat(sprintf("  kiro rows %d\n", length(n)))
  # One new session in each store, then list again.
  writeLines(sprintf(paste0('{"session_id":"v1-new","cwd":"%s","created_at":"2026-12-05T10:00:00Z",',
                            '"updated_at":"2026-12-05T10:00:00Z","title":"new"}'), projects[[1L]]),
             file.path(kiro_root, "v1-new.json"))
  writeLines('{"kind":"Prompt","data":{"content":[{"kind":"text","data":"hi"}]}}',
             file.path(kiro_root, "v1-new.jsonl"))
  row("Kiro list after one new session", elapsed(n2 <- kiro()))
  cat(sprintf("  new Kiro session listed first: %s\n", identical(n2[[1L]]$id, "v1-new")))
}

# BENCH_TRANSCRIPT: a large Claude transcript to read (read-only; it is only
# symlinked into the temporary HOME). Without it a ~60 MB synthetic one is used.
bench_history <- function() {
  transcript <- Sys.getenv("BENCH_TRANSCRIPT", "")
  if (!nzchar(transcript)) {
    transcript <- file.path(home, "synthetic.jsonl")
    filler <- strrep("w", 6000)
    con <- file(transcript, "wb")
    parent <- NULL
    for (i in 1:5000) {
      u <- sprintf("u%05d", i); a <- sprintf("a%05d", i)
      lines <- c(
        jsonlite::toJSON(list(type = "user", uuid = u, parentUuid = parent, sessionId = "s",
                              message = list(role = "user", content = paste("q", i))),
                         auto_unbox = TRUE, null = "null"),
        jsonlite::toJSON(list(type = "assistant", uuid = a, parentUuid = u, sessionId = "s",
                              message = list(role = "assistant", content = list(
                                list(type = "tool_use", id = paste0("t", i), name = "Read",
                                     input = list(x = filler))))),
                         auto_unbox = TRUE, null = "null"))
      writeBin(charToRaw(paste0(paste(lines, collapse = "\n"), "\n")), con)
      parent <- a
    }
    close(con)
  }
  cat(sprintf("[history] transcript %.0f MB\n", file.size(transcript) / 2^20))
  config <- file.path(home, ".claude"); Sys.setenv(CLAUDE_CONFIG_DIR = config)
  project <- file.path(home, "hproj"); dir.create(project); project <- normalizePath(project)
  pdir <- ClaudeAgentSDK:::.get_project_dir(project); dir.create(pdir, recursive = TRUE)
  session_id <- "99999999-9999-4999-8999-999999999999"
  path <- file.path(pdir, paste0(session_id, ".jsonl"))
  file.symlink(normalizePath(transcript), path)
  root <- file.path(home, "hidx"); options(shinyAssistantUI.history_index_dir = root)
  row("full index build", elapsed(ns$.load_claude_history_index(path, root, "0.2.5")))
  row("load, same SDK version", elapsed(ns$.load_claude_history_index(path, root, "0.2.5")))
  row("load after SDK upgrade (0.2.5 -> 0.3.1)",
      elapsed(ns$.load_claude_history_index(path, root, "0.3.1")))
  row("tool_use ids before delete", elapsed(ids <- ns$.session_tool_use_ids(session_id, project)))
  cat(sprintf("  tool_use ids %d\n", length(ids)))
  # Worker failure on a first build (no sidecar): the old code built synchronously.
  unlink(root, recursive = TRUE)
  options(shinyAssistantUI.history_index_background_bytes = 1)
  dead <- list(is_alive = function() FALSE, get_result = function() stop("crashed"))
  assignInNamespace(".start_history_index_worker", function(...) dead, "shinyAssistantUI")
  ns$.request_claude_history_index(path, root, "0.3.1")
  row("request after the worker failed", elapsed(r <- ns$.request_claude_history_index(path, root, "0.3.1")))
  cat(sprintf("  state %s\n", r$state))
}

if (section %in% c("workspace", "all")) bench_workspace()
if (section %in% c("history", "all")) bench_history()
if (section %in% c("sessions", "all")) bench_sessions()
real_repo <- Sys.getenv("BENCH_REAL_REPO", "")
if (section %in% c("workspace", "all") && nzchar(real_repo)) bench_workspace_real(real_repo)

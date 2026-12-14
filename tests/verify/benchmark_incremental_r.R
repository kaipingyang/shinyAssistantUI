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

if (section %in% c("workspace", "all")) bench_workspace()
real_repo <- Sys.getenv("BENCH_REAL_REPO", "")
if (section %in% c("workspace", "all") && nzchar(real_repo)) bench_workspace_real(real_repo)

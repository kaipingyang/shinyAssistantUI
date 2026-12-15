# 任务4：workspace 索引缓存（git HEAD 键）+ 文件夹推导正确性
# 0.5.8.9025: one cache file per project, incremental update from git diff,
# full rebuild in a background worker.

test_that(".addin_workspace_index_cached 命中缓存则不重建（同 project+HEAD）", {
  cache_dir <- tempfile("wsidx")
  proj <- tempfile("proj"); dir.create(proj)
  build_calls <- 0L
  fake_index <- list(list(kind = "folder", path = "R/"), list(kind = "file", path = "R/app.R"))

  testthat::local_mocked_bindings(
    .addin_git_head = function(project) "deadbeef",
    .addin_workspace_files = function(project, max_files = 10000L) {
      build_calls <<- build_calls + 1L
      "R/app.R"
    }
  )

  # 0.5.8.9042: background = FALSE allows the synchronous first build.
  first <- shinyAssistantUI:::.addin_workspace_index_cached(proj, cache_dir, background = FALSE)
  second <- shinyAssistantUI:::.addin_workspace_index_cached(proj, cache_dir, background = FALSE)

  expect_identical(first, fake_index)
  expect_identical(second, fake_index)
  expect_identical(build_calls, 1L)  # 第二次命中缓存，不重建
})

test_that("each project gets its own cache file", {
  cache_dir <- tempfile("wsidx")
  a <- tempfile("proja"); dir.create(a)
  b <- tempfile("projb"); dir.create(b)
  testthat::local_mocked_bindings(
    .addin_git_head = function(project) "deadbeef",
    .addin_workspace_files = function(project, max_files = 10000L) basename(project)
  )
  shinyAssistantUI:::.addin_workspace_index_cached(a, cache_dir, background = FALSE)
  shinyAssistantUI:::.addin_workspace_index_cached(b, cache_dir, background = FALSE)
  files <- list.files(cache_dir, pattern = "^ws-.*[.]rds$")
  expect_length(files, 2L)
  one <- readRDS(file.path(cache_dir, files[[1L]]))
  expect_length(one$files, 1L)
})

test_that("HEAD change keeps the old index, applies the diff and rebuilds in background", {
  cache_dir <- tempfile("wsidx")
  proj <- tempfile("proj"); dir.create(proj)
  writeLines("x", file.path(proj, "new.R"))
  head_val <- "aaa"
  sync_builds <- 0L
  started <- 0L
  testthat::local_mocked_bindings(
    .addin_git_head = function(project) head_val,
    .addin_workspace_files = function(project, max_files = 10000L) {
      sync_builds <<- sync_builds + 1L
      "old.R"
    },
    .addin_workspace_git_changes = function(project, from, to)
      list(added = "new.R", deleted = "old.R"),
    .addin_workspace_start_rebuild = function(project, file, max_files) {
      started <<- started + 1L
      TRUE
    }
  )
  shinyAssistantUI:::.addin_workspace_index_cached(proj, cache_dir, background = FALSE)
  head_val <- "bbb"
  idx <- shinyAssistantUI:::.addin_workspace_index_cached(proj, cache_dir)
  paths <- vapply(idx, `[[`, character(1), "path")
  expect_identical(sync_builds, 1L)        # 没有第二次同步全量
  expect_identical(started, 1L)            # 全量重建交给后台
  expect_identical(paths, "new.R")         # old.R 已不在工作区、new.R 由 diff 加入
  # The incremental result is persisted under the new HEAD.
  again <- shinyAssistantUI:::.addin_workspace_index_cached(proj, cache_dir)
  expect_identical(again, idx)
  expect_identical(started, 1L)
})

test_that("without a worker and without a diff, HEAD change rebuilds synchronously", {
  cache_dir <- tempfile("wsidx")
  proj <- tempfile("proj"); dir.create(proj)
  head_val <- "aaa"
  build_calls <- 0L
  testthat::local_mocked_bindings(
    .addin_git_head = function(project) head_val,
    .addin_workspace_files = function(project, max_files = 10000L) {
      build_calls <<- build_calls + 1L
      paste0("f-", build_calls, ".R")
    },
    .addin_workspace_git_changes = function(project, from, to) NULL,
    .addin_workspace_start_rebuild = function(project, file, max_files) FALSE
  )
  shinyAssistantUI:::.addin_workspace_index_cached(proj, cache_dir)
  head_val <- "bbb"
  idx <- shinyAssistantUI:::.addin_workspace_index_cached(proj, cache_dir)
  expect_identical(build_calls, 2L)
  expect_identical(idx[[1L]]$path, "f-2.R")
  expect_identical(shinyAssistantUI:::.addin_workspace_files_cached(proj, cache_dir), "f-2.R")
})

test_that(".addin_workspace_index_cached 非 git（HEAD NULL）不写缓存、每次重建", {
  cache_dir <- tempfile("wsidx")
  proj <- tempfile("proj"); dir.create(proj)
  build_calls <- 0L

  testthat::local_mocked_bindings(
    .addin_git_head = function(project) NULL,
    .addin_workspace_files = function(project, max_files = 10000L) {
      build_calls <<- build_calls + 1L
      character()
    }
  )

  shinyAssistantUI:::.addin_workspace_index_cached(proj, cache_dir)
  shinyAssistantUI:::.addin_workspace_index_cached(proj, cache_dir)
  expect_identical(build_calls, 2L)
  expect_false(dir.exists(cache_dir))
})

test_that("git diff changes parse added, modified and deleted paths (NUL-safe)", {
  skip_if(Sys.which("git") == "", "git not available")
  repo <- normalizePath(tempfile("repo"), winslash = "/", mustWork = FALSE)
  dir.create(repo)
  q <- function(...) suppressWarnings(system2("git", c("-C", shQuote(repo), ...),
                                              stdout = FALSE, stderr = FALSE))
  q("init", "-q"); q("config", "user.email", "t@example.com"); q("config", "user.name", "t")
  writeLines("a", file.path(repo, "keep.R")); writeLines("b", file.path(repo, "gone.R"))
  q("add", "."); q("commit", "-qm", "one")
  first <- shinyAssistantUI:::.addin_git_head(repo)
  dir.create(file.path(repo, "sub dir"))
  writeLines("c", file.path(repo, "sub dir", "new file.R"))
  writeLines("a2", file.path(repo, "keep.R"))
  q("rm", "-q", "gone.R"); q("add", "."); q("commit", "-qm", "two")
  second <- shinyAssistantUI:::.addin_git_head(repo)

  changes <- shinyAssistantUI:::.addin_workspace_git_changes(repo, first, second)
  expect_setequal(changes$added, c("keep.R", "sub dir/new file.R"))
  expect_identical(changes$deleted, "gone.R")
  expect_null(shinyAssistantUI:::.addin_workspace_git_changes(repo, "0000000", second))

  after <- shinyAssistantUI:::.addin_workspace_apply_changes(c("gone.R", "keep.R"), changes, repo)
  expect_identical(after, shinyAssistantUI:::.addin_workspace_files(repo))
})

test_that("folder derivation matches the per-file walk", {
  files <- sort(c("a.R", "R/x.R", "R/sub/y.R", "R/sub/deep/z.R", "docs/a b/c.md", "R/w.R"))
  idx <- shinyAssistantUI:::.addin_workspace_index_from_files(files)
  paths <- vapply(idx, `[[`, character(1), "path")
  kinds <- vapply(idx, `[[`, character(1), "kind")
  expect_identical(paths[kinds == "folder"],
                   sort(c("R/", "R/sub/", "R/sub/deep/", "docs/", "docs/a b/")))
  expect_identical(paths[kinds == "file"], files)
  expect_length(shinyAssistantUI:::.addin_workspace_index_from_files(character()), 0L)
  expect_true(isTRUE(attr(shinyAssistantUI:::.addin_workspace_index_from_files("a.R", TRUE),
                          "incomplete")))
})

test_that("background worker writes the entry a later lookup picks up", {
  skip_on_cran()
  skip_if(Sys.which("git") == "", "git not available")
  skip_if_not_installed("processx")
  repo <- normalizePath(tempfile("repo"), winslash = "/", mustWork = FALSE)
  dir.create(repo)
  q <- function(...) suppressWarnings(system2("git", c("-C", shQuote(repo), ...),
                                              stdout = FALSE, stderr = FALSE))
  q("init", "-q"); q("config", "user.email", "t@example.com"); q("config", "user.name", "t")
  writeLines("a", file.path(repo, "one.R")); q("add", "."); q("commit", "-qm", "one")
  cache_dir <- tempfile("wsidx")
  file <- shinyAssistantUI:::.addin_workspace_cache_file(
    cache_dir, shinyAssistantUI:::.addin_workspace_key(repo))
  # 0.5.8.9042: a cold first build runs in the worker unless background = FALSE.
  shinyAssistantUI:::.addin_workspace_index_cached(repo, cache_dir, background = FALSE)
  writeLines("u", file.path(repo, "untracked.R"))   # only a full rebuild sees it
  writeLines("b", file.path(repo, "two.R")); q("add", "two.R"); q("commit", "-qm", "two")

  idx <- shinyAssistantUI:::.addin_workspace_index_cached(repo, cache_dir)
  paths <- vapply(idx, `[[`, character(1), "path")
  expect_true("two.R" %in% paths)            # from the diff, at once
  expect_false("untracked.R" %in% paths)
  expect_true(shinyAssistantUI:::.addin_workspace_job_running(file) ||
                file.exists(file))
  deadline <- Sys.time() + 60
  while (shinyAssistantUI:::.addin_workspace_job_running(file) && Sys.time() < deadline) {
    Sys.sleep(0.2)
  }
  idx <- shinyAssistantUI:::.addin_workspace_index_cached(repo, cache_dir)
  expect_true("untracked.R" %in% vapply(idx, `[[`, character(1), "path"))
})

test_that("0.5.8.9042: a project without a cached list is indexed in the worker", {
  cache_dir <- tempfile("wsidx")
  proj <- tempfile("proj"); dir.create(proj)
  started <- 0L
  testthat::local_mocked_bindings(
    .addin_git_head = function(project) "aaa",
    .addin_workspace_files = function(...) stop("cold build on the main loop"),
    .addin_workspace_start_rebuild = function(project, file, max_files) {
      started <<- started + 1L
      TRUE
    }
  )
  files <- shinyAssistantUI:::.addin_workspace_files_cached(proj, cache_dir)
  expect_length(files, 0L)
  expect_true(isTRUE(attr(files, "indexing")))
  expect_identical(started, 1L)
})

test_that("0.5.8.9042: the provider marks indexing results and refreshes when the worker exits", {
  cache_dir <- tempfile("wsidx")
  proj <- tempfile("proj"); dir.create(proj)
  key <- shinyAssistantUI:::.addin_workspace_key(proj)
  file <- shinyAssistantUI:::.addin_workspace_cache_file(cache_dir, key)
  alive <- TRUE
  waiting <- NULL
  testthat::local_mocked_bindings(
    .addin_git_head = function(project) "aaa",
    .addin_workspace_files = function(...) stop("cold build on the main loop"),
    .addin_workspace_start_rebuild = function(project, file, max_files) {
      assign(file, list(is_alive = function() alive), envir = .addin_workspace_jobs)
      TRUE
    },
    .aui_worker_wait = function(process, secs, callback) waiting <<- callback
  )
  on.exit(rm(list = ls(.addin_workspace_jobs, all.names = TRUE), envir = .addin_workspace_jobs),
          add = TRUE)
  provider <- shinyAssistantUI:::.make_addin_workspace_search_provider(proj, cache_path = cache_dir)
  items <- provider("app")
  expect_length(items, 0L)
  expect_true(isTRUE(attr(items, "indexing")))
  refreshed <- FALSE
  expect_true(attr(items, "when_ready")(function() refreshed <<- TRUE))
  # The worker writes the entry and exits.
  dir.create(cache_dir, showWarnings = FALSE)
  shinyAssistantUI:::.addin_workspace_write_entry(file, key, "aaa", "R/app.R")
  alive <- FALSE
  waiting()
  expect_true(refreshed)
  again <- provider("app")
  expect_null(attr(again, "indexing"))
  expect_identical(vapply(again, `[[`, character(1), "path"), "R/app.R")
})

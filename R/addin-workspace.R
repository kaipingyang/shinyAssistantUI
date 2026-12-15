# RStudio addin — workspace (@mention) file/folder index & fuzzy search
# 从 addin.R 拆出（Plan 16 Phase 2，行为不变）：git-aware 索引、缓存、模糊搜索 provider。
# `%||%` / `.atomic_save_rds` 见 handlers.R / 其它包内文件。

# @mention 索引默认排除的"噪声大户"目录（Option 1：展示所有含 gitignore 的内容，
# 但跳过这些包缓存/依赖目录，否则会卡顿）。未来可由 Settings 自定义。
.WORKSPACE_BLOCK_DIRS <- c(
  "node_modules", ".Rproj.user", "__pycache__", ".venv", "venv", ".cache",
  ".quarto", "_freeze", ".pytest_cache", ".mypy_cache", ".ruff_cache",
  ".ipynb_checkpoints", "renv/library", "renv/staging", "renv/cellar",
  "packrat/lib", "packrat/src", ".git"
)

# git ls-files -z 的 NUL-safe 解码。system2(stdout=TRUE) 按行读取会破坏含换行的
# 合法文件名，因此先写 raw 临时文件再按 NUL 切分。
.read_nul_paths <- function(path) {
  size <- file.info(path)$size
  if (is.na(size) || size <= 0) return(character(0))
  raw <- readBin(path, what = "raw", n = size)
  ends <- which(raw == as.raw(0L))
  if (!length(ends)) return(character(0))
  starts <- c(1L, utils::head(ends, -1L) + 1L)
  keep <- ends > starts
  vapply(which(keep), function(i) rawToChar(raw[starts[[i]]:(ends[[i]] - 1L)]), character(1))
}

# 构建 tracked + untracked、遵守 gitignore/global excludes 的 workspace index。
# 非 Git 项目诚实返回空列表，不用 list.files() 冒充 ignore-aware 结果。
# 非 git 回退：剪枝式 BFS 文件遍历。跳过隐藏项(all.files=FALSE → .git/.Rproj.user 等)
# 与 blocklist 大户(node_modules/renv/library…),封顶 max_files。
# 性能：出队用索引指针(避免 queue[-1] 整段复制)、文件结果收进 list 最后一次 unlist
# (避免 out<-c(out,..) 的 O(n^2))、time_budget 兜底极端超大非黑名单目录。
.addin_fs_walk <- function(root, block_re, max_files, time_budget = 2) {
  root_pref <- paste0(sub("/+$", "", root), "/")
  queue <- root
  qi <- 1L                       # 索引指针出队：O(1),不复制
  collected <- list()            # 每目录文件收进 list,末尾 unlist：O(n)
  n_files <- 0L
  deadline <- Sys.time() + time_budget
  while (qi <= length(queue) && n_files < max_files && Sys.time() < deadline) {
    d <- queue[[qi]]; qi <- qi + 1L
    entries <- list.files(d, all.files = FALSE, full.names = TRUE, no.. = TRUE)
    if (!length(entries)) next
    rel <- sub(root_pref, "", entries, fixed = TRUE)
    keep <- !grepl(block_re, rel)          # 剪枝：blocklist 目录/文件不入队、不收
    if (!any(keep)) next
    entries <- entries[keep]; rel <- rel[keep]
    isdir <- dir.exists(entries)
    fh <- rel[!isdir]
    if (length(fh)) {
      collected[[length(collected) + 1L]] <- fh
      n_files <- n_files + length(fh)
    }
    sd <- entries[isdir]
    if (length(sd)) queue <- c(queue, sd)  # 入队次数 = 目录数(远少于文件),可接受
  }
  out <- utils::head(unlist(collected, use.names = FALSE), max(0L, as.integer(max_files)))
  # 0.5.8.9011: the Project tab's filter says "results incomplete" when the walk stopped early.
  if (qi <= length(queue) || n_files >= max_files) attr(out, "incomplete") <- TRUE
  out
}

.addin_workspace_block_re <- function() {
  paste0("(^|/)(",
         paste(gsub(".", "\\.", .WORKSPACE_BLOCK_DIRS, fixed = TRUE), collapse = "|"),
         ")(/|$)")
}

# Index paths must be project-relative, use "/", and stay out of the blocklist.
.addin_workspace_clean_paths <- function(files, block_re = .addin_workspace_block_re()) {
  files <- gsub("\\\\", "/", as.character(files))
  files <- files[nzchar(files) & !grepl("^(?:/|[A-Za-z]:|\\.\\.(?:/|$))", files)]
  files[!grepl(block_re, files)]
}

.addin_workspace_index <- function(project, max_files = 10000L) {
  files <- .addin_workspace_files(project, max_files = max_files)
  if (is.null(files)) return(list())
  .addin_workspace_index_from_files(files, incomplete = isTRUE(attr(files, "incomplete")))
}

# 0.5.8.9025: the sorted, unique project-relative file list behind the index
# (attr `incomplete` when capped). NULL for a missing project. The cache and
# the search work on this vector; `.addin_workspace_index()` turns it into
# the list-of-entries shape other callers use.
.addin_workspace_files <- function(project, max_files = 10000L) {
  if (is.null(project) || !dir.exists(project)) return(NULL)
  project <- normalizePath(project, mustWork = TRUE)
  # 黑名单正则：git 结果兜底过滤 + 非 git 遍历时剪枝,两处共用。
  block_re <- .addin_workspace_block_re()

  files <- NULL
  if (Sys.which("git") != "") {
    out <- tempfile("claude-workspace-", fileext = ".nul")
    err <- tempfile("claude-workspace-", fileext = ".err")
    on.exit(unlink(c(out, err)), add = TRUE)
    # Option 1：包含被 gitignore 的内容（去掉 --exclude-standard），用 pathspec 让 git
    # 直接跳过"噪声大户"（不遍历 → 快）；R 侧再用黑名单兜底保证正确。
    pathspecs <- unlist(lapply(.WORKSPACE_BLOCK_DIRS, function(d)
      c(shQuote(paste0(":(exclude,glob)", d, "/**")),
        shQuote(paste0(":(exclude,glob)**/", d, "/**")))), use.names = FALSE)
    status <- suppressWarnings(tryCatch(
      system2(
        "git",
        c("-C", shQuote(project),
          # 共享盘上仓库常属于别的用户 → git "dubious ownership" 会拒绝。对只读查询放行；
          # 同时禁用 fsmonitor,堵掉 safe.directory=* 下恶意仓库经 fsmonitor 钩子执行代码的向量。
          "-c", shQuote("safe.directory=*"), "-c", shQuote("core.fsmonitor=false"),
          "ls-files", "-z", "--cached", "--others", pathspecs),
        stdout = out, stderr = err
      ),
      error = function(e) 1L
    ))
    if (identical(as.integer(status), 0L)) files <- .read_nul_paths(out)
  }
  # 无 git / 非 git 仓库 / ls-files 失败 → 剪枝遍历回退（普通文件夹也能 @ 搜）。
  if (is.null(files)) files <- .addin_fs_walk(project, block_re, max_files)
  incomplete <- isTRUE(attr(files, "incomplete"))

  files <- .addin_workspace_clean_paths(files, block_re)
  if (length(unique(files)) > max_files) incomplete <- TRUE
  files <- utils::head(sort(unique(files)), max(0L, as.integer(max_files)))
  if (incomplete) attr(files, "incomplete") <- TRUE
  files
}

# 0.5.8.9025: folders of a file list, derived level by level over unique
# parents (vectorized dirname): same set and order as the old per-file loop.
.addin_workspace_folders <- function(files) {
  levels <- list()
  current <- unique(dirname(as.character(files)))
  repeat {
    current <- current[current != "." & nzchar(current)]
    if (!length(current)) break
    levels[[length(levels) + 1L]] <- current
    parent <- dirname(current)
    current <- unique(parent[parent != current])
  }
  if (!length(levels)) return(character())
  sort(unique(paste0(unlist(levels, use.names = FALSE), "/")))
}

# Index entries (folders first, then files) from a sorted, unique file list.
.addin_workspace_index_from_files <- function(files, incomplete = FALSE,
                                              folders = .addin_workspace_folders(files)) {
  files <- as.character(files)
  index <- c(
    lapply(folders, function(path) list(kind = "folder", path = path)),
    lapply(files, function(path) list(kind = "file", path = path))
  )
  if (isTRUE(incomplete)) attr(index, "incomplete") <- TRUE
  index
}

# git HEAD 指纹（用于 workspace 索引缓存失效）。非 git/detached/空仓返回 NULL → 不缓存。
.addin_git_head <- function(project) {
  if (Sys.which("git") == "" || is.null(project) || !dir.exists(project)) return(NULL)
  head <- suppressWarnings(tryCatch(
    system2("git", c("-C", shQuote(project), "-c", shQuote("safe.directory=*"),
                     "rev-parse", "HEAD"),
            stdout = TRUE, stderr = FALSE),
    error = function(e) character(0)
  ))
  head <- head[nzchar(head)]
  if (!length(head)) NULL else head[[1L]]
}

# 带缓存的 workspace 索引：按 normalizePath(project)+git HEAD 缓存到 home 的 rds。

# 当前 Git branch，供 composer footer 显示。Detached HEAD 明确显示短 SHA；
# 非 Git、空仓、无 git 或非法目录返回 NULL。参数只经 system2 argv 传递，不拼 shell。
.addin_git_branch <- function(project) {
  if (Sys.which("git") == "" || is.null(project) || length(project) != 1L ||
      is.na(project[[1L]]) || !nzchar(as.character(project[[1L]])) ||
      !dir.exists(project)) return(NULL)
  run_git <- function(args) {
    value <- suppressWarnings(tryCatch(
      system2(
        "git",
        c("-C", shQuote(as.character(project[[1L]])),
          "-c", shQuote("safe.directory=*"), args),
        stdout = TRUE, stderr = FALSE
      ),
      error = function(e) character(0)
    ))
    status <- attr(value, "status")
    value <- value[nzchar(value)]
    if ((!is.null(status) && !identical(as.integer(status), 0L)) || !length(value)) NULL
    else as.character(value[[1L]])
  }
  branch <- run_git(c("symbolic-ref", "--quiet", "--short", "HEAD"))
  if (!is.null(branch)) return(branch)
  sha <- run_git(c("rev-parse", "--short=8", "HEAD"))
  if (is.null(sha)) NULL else paste0("detached@", sha)
}
# 0.5.8.9025: one cache file per project under `cache/workspace-index/`
# (`.aui_storage_path("workspace_index")`), holding that project's sorted file
# vector, so a lookup reads only its own project (the old shared rds held
# every project's entry lists and was read and rewritten whole).
#
# Freshness is keyed on git HEAD. When HEAD moved and a cached list exists:
#   1. the list is updated from `git diff --name-status` between the two
#      commits (fast; at most `shinyAssistantUI.workspace_incremental_max`
#      changed paths, default 5000), otherwise the old list stays in use;
#   2. a full rebuild (it also picks up new untracked and ignored files)
#      starts in a background Rscript worker. The caller keeps the current list; the next
#      lookup after the worker exits reads its result. Nothing polls: the
#      provider checks the worker on its next call.
# Only a project with no cached list at all builds synchronously (first use),
# and so does a HEAD change when neither a diff nor a worker is available.
# Non-git folders are not cached (the bounded pruned walk runs each time).
.addin_workspace_jobs <- new.env(parent = emptyenv())

.addin_workspace_entry_version <- 2L

.addin_workspace_key <- function(project) {
  tryCatch(normalizePath(project, winslash = "/", mustWork = FALSE),
           error = function(e) as.character(project))
}

.addin_workspace_cache_file <- function(cache_dir, key) {
  file.path(cache_dir, paste0("ws-", .history_hash_text(key), ".rds"))
}

.addin_workspace_read_entry <- function(file, key) {
  if (!file.exists(file)) return(NULL)
  entry <- tryCatch(readRDS(file), error = function(e) NULL)
  if (!is.list(entry) || !identical(entry$version, .addin_workspace_entry_version) ||
      !identical(entry$project, key) || !is.character(entry$head) ||
      !is.character(entry$files)) return(NULL)
  if (isTRUE(entry$incomplete)) attr(entry$files, "incomplete") <- TRUE
  entry
}

.addin_workspace_write_entry <- function(file, key, head, files) {
  entry <- list(version = .addin_workspace_entry_version, project = key, head = head,
                files = as.vector(files), incomplete = isTRUE(attr(files, "incomplete")),
                built_at = as.numeric(Sys.time()))
  tryCatch(.atomic_save_rds(entry, file), error = function(e) NULL)
  invisible(entry)
}

# Paths added and deleted between two commits (NUL-safe), or NULL when git
# cannot answer (unknown commit after gc, shallow clone, no git).
.addin_workspace_git_changes <- function(project, from, to) {
  if (Sys.which("git") == "" || !is.character(from) || !is.character(to)) return(NULL)
  out <- tempfile("claude-workspace-diff-", fileext = ".nul")
  on.exit(unlink(out), add = TRUE)
  status <- suppressWarnings(tryCatch(
    system2("git", c("-C", shQuote(project),
                     "-c", shQuote("safe.directory=*"), "-c", shQuote("core.fsmonitor=false"),
                     "diff", "--name-status", "-z", "--no-renames", "--no-ext-diff",
                     shQuote(from), shQuote(to)),
            stdout = out, stderr = FALSE),
    error = function(e) 1L
  ))
  if (!identical(as.integer(status), 0L)) return(NULL)
  tokens <- .read_nul_paths(out)
  if (length(tokens) %% 2L) return(NULL)
  if (!length(tokens)) return(list(added = character(), deleted = character()))
  codes <- substr(tokens[c(TRUE, FALSE)], 1L, 1L)
  paths <- tokens[c(FALSE, TRUE)]
  list(added = paths[codes %in% c("A", "C", "T", "M")],
       deleted = paths[codes == "D"])
}

# Apply commit changes to a cached file list: deleted paths that are gone from
# the working tree leave, added paths that exist join (modified paths are
# re-added, a no-op when present).
.addin_workspace_apply_changes <- function(files, changes, project, max_files = 10000L) {
  incomplete <- isTRUE(attr(files, "incomplete"))
  block_re <- .addin_workspace_block_re()
  gone <- .addin_workspace_clean_paths(changes$deleted, block_re)
  gone <- gone[!file.exists(file.path(project, gone))]
  added <- .addin_workspace_clean_paths(changes$added, block_re)
  added <- added[file.exists(file.path(project, added)) &
                   !dir.exists(file.path(project, added))]
  files <- unique(c(setdiff(as.vector(files), gone), added))
  if (length(files) > max_files) incomplete <- TRUE
  files <- utils::head(sort(files), max(0L, as.integer(max_files)))
  if (incomplete) attr(files, "incomplete") <- TRUE
  files
}

# Worker body: list the project's files and write its cache entry. HEAD is
# read before listing, so a commit during the build only makes the next
# lookup apply that commit's diff.
.addin_workspace_rebuild_entry <- function(project, file, max_files = 10000L) {
  key <- .addin_workspace_key(project)
  head <- .addin_git_head(project)
  files <- .addin_workspace_files(project, max_files = max_files)
  if (!is.null(head) && !is.null(files)) .addin_workspace_write_entry(file, key, head, files)
  invisible(length(files))
}

.addin_workspace_background_available <- function() {
  requireNamespace("processx", quietly = TRUE)
}

# A plain `Rscript` child through processx: ~10-25 ms on the main thread, where
# the first `callr::r_bg()` of a process costs ~170 ms (callr setup). The child
# gets this session's library paths, so it loads the same package copy.
.start_addin_workspace_worker <- function(project, file, max_files) {
  code <- paste(
    "a <- commandArgs(TRUE)",
    "if (nzchar(a[[4L]])) pkgload::load_all(a[[4L]], quiet = TRUE, helpers = FALSE, attach_testthat = FALSE)",
    "invisible(asNamespace('shinyAssistantUI')$.addin_workspace_rebuild_entry(a[[1L]], a[[2L]], as.integer(a[[3L]])))",
    sep = "; "
  )
  rscript <- file.path(R.home("bin"), if (.Platform$OS.type == "windows") "Rscript.exe" else "Rscript")
  processx::process$new(
    rscript,
    c("--vanilla", "-e", code, project, file, as.character(as.integer(max_files)),
      .history_worker_dev_path() %||% ""),
    env = c("current", R_LIBS = paste(.libPaths(), collapse = .Platform$path.sep)),
    stdin = NULL, stdout = NULL, stderr = NULL, cleanup = TRUE,
    # 0.5.8.9042: lets the page's "Indexing…" results refresh on exit (later_fd).
    poll_connection = TRUE
  )
}

# 0.5.8.9042: call `callback()` once when the rebuild worker for `file` exits
# (or after `timeout` s). FALSE when no worker runs.
.addin_workspace_when_built <- function(file, callback, timeout = 300) {
  job <- get0(file, envir = .addin_workspace_jobs, inherits = FALSE)
  if (is.null(job) || !isTRUE(tryCatch(job$is_alive(), error = function(e) FALSE))) return(FALSE)
  fired <- FALSE
  .aui_worker_wait(job, timeout, function() {
    if (fired) return(invisible(NULL))
    fired <<- TRUE
    # The poll connection is ready just before the child is reaped.
    tryCatch(job$wait(1000L), error = function(e) NULL)
    callback()
  })
  TRUE
}

# TRUE while a rebuild worker for `file` runs. A finished worker is forgotten,
# so the caller reads the entry it wrote.
.addin_workspace_job_running <- function(file) {
  job <- get0(file, envir = .addin_workspace_jobs, inherits = FALSE)
  if (is.null(job)) return(FALSE)
  alive <- tryCatch(job$is_alive(), error = function(e) FALSE)
  if (!alive) rm(list = file, envir = .addin_workspace_jobs)
  alive
}

.addin_workspace_start_rebuild <- function(project, file, max_files) {
  if (.addin_workspace_job_running(file) || !isTRUE(.addin_workspace_background_available())) {
    return(FALSE)
  }
  process <- tryCatch(.start_addin_workspace_worker(project, file, max_files),
                      error = function(e) NULL)
  if (is.null(process)) return(FALSE)
  assign(file, process, envir = .addin_workspace_jobs)
  TRUE
}

# The project's file vector (attr `incomplete`), from cache when possible.
.addin_workspace_files_cached <- function(project, cache_dir, max_files = 10000L,
                                          background = TRUE) {
  head <- .addin_git_head(project)
  if (is.null(head)) return(.addin_workspace_files(project, max_files = max_files))
  key <- .addin_workspace_key(project)
  file <- .addin_workspace_cache_file(cache_dir, key)
  running <- .addin_workspace_job_running(file)
  entry <- .addin_workspace_read_entry(file, key)
  if (is.null(entry)) {
    # 0.5.8.9042: the first build (1.7-4.3 s for 3-4k files on shared storage)
    # runs in the rebuild worker; until it writes the entry the list is empty
    # and marked `indexing`.
    if (isTRUE(background) && (running ||
        isTRUE(.addin_workspace_start_rebuild(project, file, max_files)))) {
      return(structure(character(), indexing = TRUE))
    }
    files <- .addin_workspace_files(project, max_files = max_files)
    if (!is.null(files)) .addin_workspace_write_entry(file, key, head, files)
    return(files)
  }
  files <- entry$files
  if (identical(entry$head, head)) return(files)
  limit <- suppressWarnings(as.integer(getOption(
    "shinyAssistantUI.workspace_incremental_max", 5000L))[[1L]])
  if (is.na(limit) || limit < 0L) limit <- 5000L
  changes <- .addin_workspace_git_changes(project, entry$head, head)
  if (!is.null(changes) && length(changes$added) + length(changes$deleted) <= limit) {
    files <- .addin_workspace_apply_changes(files, changes, project, max_files = max_files)
    .addin_workspace_write_entry(file, key, head, files)
  } else {
    changes <- NULL
  }
  if (isTRUE(background) && !running &&
      !.addin_workspace_start_rebuild(project, file, max_files) && is.null(changes)) {
    # No worker and no usable diff: a synchronous build is the only correct list.
    files <- .addin_workspace_files(project, max_files = max_files)
    if (!is.null(files)) .addin_workspace_write_entry(file, key, head, files)
  }
  files
}

# List-shaped wrapper kept for callers that want index entries.
.addin_workspace_index_cached <- function(project, cache_dir, max_files = 10000L,
                                          background = TRUE) {
  files <- .addin_workspace_files_cached(project, cache_dir, max_files, background)
  if (is.null(files)) return(list())
  .addin_workspace_index_from_files(files, incomplete = isTRUE(attr(files, "incomplete")))
}

.addin_fuzzy_match <- function(needle, haystack) {
  if (!nzchar(needle)) return(TRUE)
  chars <- strsplit(needle, "", fixed = TRUE)[[1L]]
  text <- strsplit(haystack, "", fixed = TRUE)[[1L]]
  pos <- 1L
  for (ch in chars) {
    if (pos > length(text)) return(FALSE)
    found <- which(text[seq.int(pos, length(text))] == ch)
    if (!length(found)) return(FALSE)
    pos <- pos + found[[1L]]
  }
  TRUE
}

.addin_mention_insert_text <- function(path) {
  if (grepl("[[:space:]]", path)) paste0('@"', gsub('"', '\\"', path, fixed = TRUE), '"')
  else paste0("@", path)
}

# 确定性 fuzzy 排序：basename prefix/substring > path prefix/substring >
# subsequence；同分时浅层路径、folder、短路径、字典序优先。
# 0.5.8.9025: per-index columns (`.addin_workspace_columns()`) are computed once
# and reused by every keystroke; the subsequence test is one regex over the
# remaining candidates instead of an R loop per path. Order is unchanged.
.addin_workspace_columns <- function(index) {
  ok <- vapply(index, function(x) {
    is.list(x) && is.character(x$kind) && length(x$kind) == 1L &&
      is.character(x$path) && length(x$path) == 1L && !is.na(x$path) && nzchar(x$path)
  }, logical(1))
  .addin_workspace_columns_for(
    vapply(index[ok], function(x) x$kind, character(1)),
    vapply(index[ok], function(x) x$path, character(1))
  )
}

# Same columns straight from folder/file vectors (no entry lists).
.addin_workspace_columns_from_files <- function(files, folders = .addin_workspace_folders(files)) {
  files <- as.vector(files)
  .addin_workspace_columns_for(c(rep("folder", length(folders)), rep("file", length(files))),
                               c(folders, files))
}

.addin_workspace_columns_for <- function(kind, path) {
  base <- basename(sub("/$", "", path))
  # Matching runs on UTF-8 bytes (`useBytes`): marked-UTF-8 strings otherwise
  # get translated on every keystroke. A substring/subsequence of whole UTF-8
  # characters matches at character boundaries only, so results are the same.
  list(kind = kind, path = path, lpath = enc2utf8(tolower(path)), label = base,
       lbase = enc2utf8(tolower(base)), depth = nchar(gsub("[^/]", "", path)),
       folder_first = ifelse(kind == "folder", 0L, 1L), width = nchar(path))
}

# Regex for "needle is a subsequence of the text". Anchored, and each ASCII
# step is `[^c]*+c` (possessive: jump to the next `c`, never backtrack), which
# is the greedy leftmost walk of the old loop, so a miss costs one pass over
# the text. Lazy `.*?` steps (which backtrack) are kept only for non-ASCII
# characters, whose UTF-8 bytes cannot form a negated byte class.
.addin_subsequence_pattern <- function(needle) {
  chars <- strsplit(needle, "", fixed = TRUE)[[1L]]
  codes <- vapply(chars, function(ch) utf8ToInt(ch)[[1L]], integer(1))
  ascii <- codes <= 127L
  literal <- chars
  escape <- ascii & !grepl("^[A-Za-z0-9]$", chars)
  literal[escape] <- paste0("\\", chars[escape])
  steps <- ifelse(ascii, paste0("[^", literal, "]*+", literal), paste0(".*?", literal))
  paste0("(?s)^", paste(steps, collapse = ""))
}

.addin_workspace_search <- function(index, query = "", kinds = c("file", "folder"), limit = 50L,
                                    columns = NULL) {
  query <- enc2utf8(tolower(trimws(query %||% "")))
  kinds <- intersect(as.character(kinds %||% c("file", "folder")), c("file", "folder"))
  if (!length(kinds)) return(list())
  columns <- columns %||% .addin_workspace_columns(index)
  pool <- which(columns$kind %in% kinds)
  if (!length(pool)) return(list())
  lbase <- columns$lbase[pool]
  lpath <- columns$lpath[pool]
  score <- rep(NA_integer_, length(pool))
  if (!nzchar(query)) {
    score[] <- 0L
  } else {
    score[startsWith(lbase, query)] <- 0L
    rem <- is.na(score); rem[rem] <- grepl(query, lbase[rem], fixed = TRUE, useBytes = TRUE); score[rem] <- 1L
    rem <- is.na(score); rem[rem] <- startsWith(lpath[rem], query); score[rem] <- 2L
    rem <- is.na(score); rem[rem] <- grepl(query, lpath[rem], fixed = TRUE, useBytes = TRUE); score[rem] <- 3L
    pattern <- .addin_subsequence_pattern(query)
    rem <- is.na(score); rem[rem] <- grepl(pattern, lbase[rem], perl = TRUE, useBytes = TRUE); score[rem] <- 4L
    rem <- is.na(score); rem[rem] <- grepl(pattern, lpath[rem], perl = TRUE, useBytes = TRUE); score[rem] <- 5L
  }
  keep <- which(!is.na(score))
  if (!length(keep)) return(list())
  rows <- pool[keep]
  ord <- order(score[keep], columns$depth[rows], columns$folder_first[rows],
               columns$width[rows], columns$lpath[rows])
  cap <- max(1L, min(100L, as.integer(limit %||% 50L)))
  sel <- rows[ord][seq_len(min(length(ord), cap))]
  lapply(sel, function(i) {
    list(
      kind = columns$kind[[i]],
      path = columns$path[[i]],
      label = columns$label[[i]],
      insertText = .addin_mention_insert_text(columns$path[[i]])
    )
  })
}

.make_addin_workspace_search_provider <- function(project, cache_path = NULL) {
  cache_dir <- cache_path %||% .aui_storage_path("workspace_index")
  # project 可为字符串（固定）或函数（动态当前工作目录）。每次查询按当前目录取带缓存的索引，
  # 从而工作目录切换后 @mention 搜索自动跟随。
  dir_provider <- if (is.function(project)) project else function() project
  # Q1 优化 A：内存级 memo。同一目录 head_ttl 秒内的连续按键直接复用内存索引，
  # 跳过每键的 git rev-parse 子进程 + readRDS 磁盘反序列化（重项目的主要卡顿源）。
  # 0.5.8.9025: the memo keeps the file vector and its search columns; the
  # list-shaped index is built only when `peek_index` asks. While a background
  # rebuild runs, each call checks the worker (no git) and re-reads the cache
  # once it has exited.
  memo <- new.env(parent = emptyenv())
  head_ttl <- 5
  get_entry <- function(dir) {
    now <- as.numeric(Sys.time())
    entry <- get0(dir, envir = memo, inherits = FALSE)
    if (is.list(entry) && isTRUE(entry$pending)) {
      if (.addin_workspace_job_running(entry$job_file)) return(entry)
      entry$checked_at <- -Inf   # worker done: take its result now
    }
    if (is.list(entry) && (now - entry$checked_at) < head_ttl) return(entry)  # 纯内存命中
    head <- .addin_git_head(dir)
    if (is.list(entry) && !isTRUE(entry$pending) && identical(entry$head, head)) {  # HEAD 未变 → 复用
      entry$checked_at <- now
      assign(dir, entry, envir = memo)
      return(entry)
    }
    files <- .addin_workspace_files_cached(dir, cache_dir) %||% character()   # 读盘/增量/少见的冷建
    job_file <- if (is.null(head)) NA_character_ else
      .addin_workspace_cache_file(cache_dir, .addin_workspace_key(dir))
    pending <- !is.na(job_file) && .addin_workspace_job_running(job_file)
    if (is.list(entry) && identical(entry$files, files)) {
      columns <- entry$columns
      index <- entry$index
    } else {
      folders <- .addin_workspace_folders(files)
      columns <- .addin_workspace_columns_from_files(files, folders)
      index <- NULL
    }
    entry <- list(files = files, columns = columns, index = index, head = head,
                  checked_at = now, pending = pending, job_file = job_file,
                  indexing = pending && isTRUE(attr(files, "indexing")))
    assign(dir, entry, envir = memo)
    entry
  }
  provider <- function(query = "", kinds = c("file", "folder"), limit = 50L) {
    entry <- get_entry(dir_provider())
    items <- .addin_workspace_search(NULL, query = query, kinds = kinds, limit = limit,
                                     columns = entry$columns)
    # 0.5.8.9042: no list yet (first build in the worker): the caller shows
    # "Indexing…" and asks again through `when_ready` once the worker exits.
    if (isTRUE(entry$indexing)) {
      job_file <- entry$job_file
      attr(items, "indexing") <- TRUE
      attr(items, "when_ready") <- function(callback) {
        .addin_workspace_when_built(job_file, callback)
      }
    }
    items
  }
  # Plan 58：文件点击只能“蹭”已经热过的 @mention 内存索引。这个 accessor
  # 绝不调用 get_index()/git/readRDS/BFS；冷 cwd 返回 NULL，避免文件夹黑洞负优化。
  attr(provider, "peek_index") <- function() {
    dir <- dir_provider()
    if (is.null(dir) || length(dir) != 1L || !nzchar(dir)) return(NULL)
    entry <- get0(dir, envir = memo, inherits = FALSE)
    if (!is.list(entry) || !is.character(entry$files)) return(NULL)
    if (is.null(entry$index)) {
      files <- entry$files
      entry$index <- .addin_workspace_index_from_files(
        files, incomplete = isTRUE(attr(files, "incomplete")),
        folders = entry$columns$path[entry$columns$kind == "folder"]
      )
      assign(dir, entry, envir = memo)
    }
    entry$index
  }
  provider
}

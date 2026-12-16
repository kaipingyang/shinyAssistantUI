# 0.5.8.9011: the inspector's Project tab (file tree of the conversation's project).
#
# The page asks for one directory level at a time (`<id>_project_tree`, op
# "list") or for a filename filter (op "search"). Listing reads only that level:
# names plus one stat per entry (size and modification time), never file
# contents. Paths stay inside the project root; symlinks that point outside are
# listed but not followed. By default heavy dependency/cache directories (the
# same list the `@` mention index skips), dot entries other than a few project
# files, and in git repos entries ignored by .gitignore are hidden;
# `show_hidden = TRUE` lists everything and marks ignored entries. Files that
# commonly hold credentials are marked with the file preview's rule and are
# never previewed.

.project_tree_config <- function(reader, preview_reader) {
  if (is.function(reader) && is.function(preview_reader)) 1L else NULL
}

# Dot entries that belong to the project and stay visible by default.
.project_tree_dot_keep <- c(
  ".gitignore", ".gitattributes", ".Rbuildignore", ".Rprofile", ".Renviron",
  ".lintr", ".editorconfig", ".github", ".gitlab-ci.yml"
)

.project_tree_page_size <- 2000L

.project_tree_fail <- function(error, path = NULL, detail = NULL) {
  list(ok = FALSE, error = error, path = path, detail = detail)
}

.project_tree_block_re <- function() {
  paste0("(^|/)(",
         paste(gsub(".", "\\.", .WORKSPACE_BLOCK_DIRS, fixed = TRUE), collapse = "|"),
         ")$")
}

# A project-relative directory: "" for the root, no absolute paths, no "." or ".." segments.
.project_tree_valid_rel <- function(path) {
  if (is.null(path)) return(TRUE)
  if (!is.character(path) || length(path) != 1L || is.na(path)) return(FALSE)
  if (!nzchar(path)) return(TRUE)
  if (nchar(path, type = "bytes") > 4096L || grepl("[\001-\037]", path)) return(FALSE)
  if (startsWith(path, "/") || grepl("^[A-Za-z]:", path) || grepl("\\\\", path)) return(FALSE)
  segments <- strsplit(path, "/", fixed = TRUE)[[1L]]
  !any(segments %in% c("", ".", ".."))
}

.project_tree_root <- function(project) {
  if (!is.character(project) || length(project) != 1L || is.na(project) || !nzchar(project)) return(NULL)
  root <- tryCatch(normalizePath(project, winslash = "/", mustWork = TRUE), error = function(e) NULL)
  if (is.null(root) || !isTRUE(dir.exists(root))) NULL else sub("(.)/+$", "\\1", root)
}

.project_tree_inside <- function(real, root) {
  prefix <- if (endsWith(root, "/")) root else paste0(root, "/")
  real == root | startsWith(real, prefix)
}

# Paths (relative to `root`) that git ignores, or NULL when git is missing, the
# root is not in a repository, or git fails or times out (then nothing is filtered).
.project_tree_git_ignored <- function(root, rel, is_dir, timeout = 2) {
  if (!length(rel)) return(character(0))
  if (!nzchar(Sys.which("git"))) return(NULL)
  input <- tempfile("aui-tree-", fileext = ".in")
  out <- tempfile("aui-tree-", fileext = ".out")
  on.exit(unlink(c(input, out)), add = TRUE)
  query <- paste0(rel, ifelse(is_dir, "/", ""))
  writeBin(unlist(lapply(query, function(x) c(charToRaw(enc2utf8(x)), as.raw(0L))), use.names = FALSE), input)
  status <- suppressWarnings(tryCatch(.aui_timed("git_check_ignore",
    system2("git", c("-C", shQuote(root), "-c", shQuote("safe.directory=*"),
                     "-c", shQuote("core.fsmonitor=false"),
                     "check-ignore", "-z", "--stdin"),
            stdin = input, stdout = out, stderr = FALSE, timeout = timeout)),
    error = function(e) 128L
  ))
  # 0: some paths ignored; 1: none ignored; anything else (128 not a repo, 124 timeout): unknown.
  if (!as.integer(status) %in% c(0L, 1L)) return(NULL)
  sub("/$", "", .read_nul_paths(out))
}

#' @noRd
.project_tree_list <- function(project, path = "", cursor = NULL, show_hidden = FALSE,
                               page_size = .project_tree_page_size, git_timeout = 2) {
  if (!.project_tree_valid_rel(path)) return(.project_tree_fail("invalid_path", path))
  path <- path %||% ""
  root <- .project_tree_root(project)
  if (is.null(root)) return(.project_tree_fail("no_project", path))
  offset <- 0L
  if (!is.null(cursor)) {
    offset <- suppressWarnings(as.integer(cursor))
    if (length(offset) != 1L || is.na(offset) || offset < 0L) return(.project_tree_fail("invalid_cursor", path))
  }
  target <- if (nzchar(path)) file.path(root, path) else root
  real <- tryCatch(normalizePath(target, winslash = "/", mustWork = TRUE), error = function(e) NULL)
  if (is.null(real)) return(.project_tree_fail("not_found", path))
  if (!.project_tree_inside(real, root)) return(.project_tree_fail("outside_project", path))
  if (!isTRUE(dir.exists(real))) return(.project_tree_fail("not_a_directory", path))
  names <- list.files(target, all.files = TRUE, no.. = TRUE)
  names <- names[!names %in% c(".", "..")]
  rel <- if (nzchar(path)) paste0(path, "/", names) else names
  full <- file.path(target, names)
  info <- file.info(full, extra_cols = FALSE)
  link_to <- Sys.readlink(full)
  is_link <- !is.na(link_to) & nzchar(link_to)
  broken <- is.na(info$isdir)
  outside <- rep(FALSE, length(names))
  link_real <- rep(NA_character_, length(names))
  if (any(is_link & !broken)) {
    idx <- which(is_link & !broken)
    link_real[idx] <- vapply(full[idx], function(p) tryCatch(
      normalizePath(p, winslash = "/", mustWork = TRUE), error = function(e) NA_character_), character(1))
    outside[idx] <- is.na(link_real[idx]) | !.project_tree_inside(link_real[idx], root)
  }
  is_dir <- !broken & !outside & info$isdir %in% TRUE

  heavy <- grepl(.project_tree_block_re(), rel) & (is_dir | is_link)
  dot <- startsWith(names, ".") & !names %in% .project_tree_dot_keep
  candidates <- if (isTRUE(show_hidden)) seq_along(names) else which(!heavy & !dot)
  ignored <- rep(FALSE, length(names))
  git_ignored <- .project_tree_git_ignored(root, rel[candidates], is_dir[candidates], timeout = git_timeout)
  if (!is.null(git_ignored)) ignored[candidates] <- rel[candidates] %in% git_ignored
  hidden <- heavy | dot | ignored
  keep <- if (isTRUE(show_hidden)) rep(TRUE, length(names)) else !hidden
  hidden_count <- if (isTRUE(show_hidden)) 0L else sum(hidden)

  ord <- which(keep)
  ord <- ord[order(!is_dir[ord], tolower(names[ord]), names[ord])]
  total <- length(ord)
  page <- ord[seq_len(max(0L, min(page_size, total - offset))) + offset]
  sensitive <- vapply(page, function(i) {
    .file_preview_sensitive(file.path(real, names[[i]])) ||
      (!is.na(link_real[[i]]) && .file_preview_sensitive(link_real[[i]]))
  }, logical(1))
  entries <- lapply(seq_along(page), function(k) {
    i <- page[[k]]
    entry <- list(name = names[[i]], path = rel[[i]], type = if (is_dir[[i]]) "dir" else "file")
    if (!is_dir[[i]] && !broken[[i]] && !outside[[i]]) entry$size <- as.numeric(info$size[[i]])
    if (is_link[[i]]) entry$link <- TRUE
    if (outside[[i]]) entry$outside <- TRUE
    if (broken[[i]]) entry$broken <- TRUE
    if (sensitive[[k]]) entry$sensitive <- TRUE
    if (isTRUE(show_hidden) && hidden[[i]]) entry$hidden <- TRUE
    if (ignored[[i]]) entry$ignored <- TRUE
    entry
  })
  # 0.5.8.9055: modification times (ms) from the same file.info() call, no extra read.
  # One numeric vector parallel to `entries` (null where unknown, e.g. links outside the
  # project): a field per entry made the JSON of a 2000-entry page ~40% slower.
  mtimes <- round(as.numeric(info$mtime[page]) * 1000)
  mtimes[outside[page] | !is.finite(mtimes)] <- NA_real_
  next_offset <- offset + length(page)
  list(ok = TRUE, root = root, path = path, entries = entries, mtimes = I(mtimes),
       total = total, offset = offset,
       nextCursor = if (next_offset < total) next_offset else NULL,
       hiddenCount = hidden_count, gitFiltered = !is.null(git_ignored))
}

# Filename filter: a flat list from the `@` mention index (`search` is that
# provider, `peek` its memo). Hidden and git-ignored files are dropped unless
# `show_hidden`; `incomplete` says the index stopped at its cap or time budget.
#' @noRd
.project_tree_search <- function(project, query, search, peek = NULL, show_hidden = FALSE,
                                 limit = 100L, git_timeout = 2) {
  root <- .project_tree_root(project)
  if (is.null(root)) return(.project_tree_fail("no_project"))
  if (!is.character(query) || length(query) != 1L || is.na(query) || nchar(query) > 200L) {
    return(.project_tree_fail("invalid_query"))
  }
  query <- trimws(query)
  if (!nzchar(query)) return(list(ok = TRUE, root = root, query = query, entries = list(),
                                  incomplete = FALSE, truncated = FALSE))
  if (!is.function(search)) return(.project_tree_fail("unavailable"))
  hits <- search(query = query, kinds = "file", limit = limit)
  index <- if (is.function(peek)) tryCatch(peek(), error = function(e) NULL) else NULL
  # 0.5.8.9042: no hits yet while the first index build runs in its worker.
  incomplete <- isTRUE(attr(index, "incomplete")) || isTRUE(attr(hits, "indexing"))
  paths <- vapply(hits, function(x) as.character(x$path %||% ""), character(1))
  paths <- paths[nzchar(paths) & !startsWith(paths, "/") & !grepl("(^|/)\\.\\.(/|$)", paths)]
  truncated <- length(hits) >= limit
  if (!isTRUE(show_hidden) && length(paths)) {
    segments <- strsplit(paths, "/", fixed = TRUE)
    dot <- vapply(segments, function(s) any(startsWith(s, ".") & !s %in% .project_tree_dot_keep), logical(1))
    paths <- paths[!dot]
    ignored <- .project_tree_git_ignored(root, paths, rep(FALSE, length(paths)), timeout = git_timeout)
    if (length(ignored)) paths <- paths[!paths %in% ignored]
  }
  entries <- lapply(paths, function(p) {
    entry <- list(name = basename(p), path = p, dir = if (grepl("/", p, fixed = TRUE)) dirname(p) else "")
    if (.file_preview_sensitive(file.path(root, p))) entry$sensitive <- TRUE
    entry
  })
  result <- list(ok = TRUE, root = root, query = query, entries = entries,
                 incomplete = incomplete, truncated = truncated)
  # 0.5.8.9044: while the first index build runs in its worker, the caller
  # answers once the build ends instead of with an empty list (the page keeps
  # the first reply only, so an early empty answer stayed on screen).
  if (isTRUE(attr(hits, "indexing")) && is.function(attr(hits, "when_ready"))) {
    attr(result, "when_ready") <- attr(hits, "when_ready")
  }
  result
}

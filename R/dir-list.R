# 0.5.8.9050: one level of a folder for the Files tab (the eye on a folder reference
# outside the project). Stat only: names, sizes and modification times; no file is
# opened. Folders that hold credentials (`.file_preview_sensitive()`: .ssh, .gnupg,
# .aws, ...) are refused, and files that commonly hold credentials are listed but
# marked `sensitive` so the page never asks to preview them. Hidden (dot) entries
# are left out, as in RStudio's Files pane. Entries are sorted by name (case-insensitive)
# and capped at `max_entries`; `total` and `truncated` tell the page there were more.
#
# Absolute and `~/` folders may be anywhere; a relative folder must stay inside
# `project` after normalising (symlinks followed). Every failure is an `error` code.

.dir_list_read <- function(path, project = NULL, max_entries = 500L) {
  if (!is.character(path) || length(path) != 1L || is.na(path) || !nzchar(path) ||
      nchar(path, type = "bytes") > 4096L || grepl("[\r\n\001-\037]", path)) {
    return(.file_preview_fail("invalid_path"))
  }
  stall_token <- .aui_stall_enter("dir_list")
  on.exit(.aui_stall_leave(stall_token), add = TRUE)
  candidate <- gsub("\\\\", "/", path)
  if (startsWith(candidate, "~/") || identical(candidate, "~")) candidate <- path.expand(candidate)
  absolute <- startsWith(candidate, "/") || grepl("^[A-Za-z]:", candidate)
  root <- NULL
  if (!absolute) {
    if (!is.character(project) || length(project) != 1L || is.na(project) || !nzchar(project)) {
      return(.file_preview_fail("no_project", path))
    }
    root <- tryCatch(normalizePath(project, winslash = "/", mustWork = TRUE), error = function(e) NULL)
    if (is.null(root)) return(.file_preview_fail("no_project", path))
    candidate <- file.path(root, candidate)
  }
  candidate <- sub("(.)/+$", "\\1", candidate)
  real <- tryCatch(normalizePath(candidate, winslash = "/", mustWork = TRUE), error = function(e) NULL)
  if (is.null(real)) return(.file_preview_fail("not_found", path))
  if (!is.null(root) && !identical(real, root) &&
      !startsWith(real, paste0(sub("/+$", "", root), "/"))) {
    return(.file_preview_fail("outside_project", path))
  }
  if (!isTRUE(dir.exists(real))) return(.file_preview_fail("not_a_folder", path))
  if (.file_preview_sensitive(paste0(sub("/+$", "", real), "/"))) return(.file_preview_fail("sensitive", path))
  if (file.access(real, 4L) != 0L || file.access(real, 1L) != 0L) {
    return(.file_preview_fail("not_readable", path))
  }
  names <- tryCatch(list.files(real, all.files = FALSE, no.. = TRUE), error = function(e) NULL)
  if (is.null(names)) return(.file_preview_fail("not_readable", path))
  names <- names[order(tolower(names), names, method = "radix")]
  total <- length(names)
  shown <- names[seq_len(min(total, max(0L, as.integer(max_entries))))]
  full <- file.path(real, shown)
  info <- file.info(full, extra_cols = FALSE)
  entries <- lapply(seq_along(shown), function(i) {
    is_dir <- isTRUE(info$isdir[[i]])
    entry <- list(name = shown[[i]], dir = is_dir)
    if (!is_dir && is.finite(info$size[[i]])) entry$size <- as.numeric(info$size[[i]])
    mtime <- as.numeric(info$mtime[[i]])
    if (is.finite(mtime)) entry$mtime <- round(mtime * 1000)
    if (.file_preview_sensitive(if (is_dir) paste0(full[[i]], "/") else full[[i]])) entry$sensitive <- TRUE
    entry
  })
  list(ok = TRUE, kind = "dir", path = path, resolvedPath = real, entries = entries,
       total = total, truncated = total > length(shown))
}

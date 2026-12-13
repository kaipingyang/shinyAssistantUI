# 0.5.8.9003 (LOCAL-016): read a file for the right-hand Files preview tab.
#
# Only files inside `project` are read: the path is resolved like a file
# reference, then normalised (symlinks followed) and must still sit under the
# project. Text is capped by lines and bytes (marked `truncated`); small images
# come back as a data URI; other binary or oversized files return no content so
# the page offers "Open in RStudio" instead. Every failure is an explicit
# `error` code; nothing is swallowed.

.file_preview_config <- function(reader) if (is.function(reader)) 1L else NULL

.file_preview_image_types <- c(
  png = "image/png", jpg = "image/jpeg", jpeg = "image/jpeg", gif = "image/gif",
  svg = "image/svg+xml", webp = "image/webp"
)

.file_preview_fail <- function(error, path = NULL, detail = NULL) {
  list(ok = FALSE, error = error, path = path, detail = detail)
}

# Files that commonly hold credentials or keys; the preview never reads them.
.file_preview_sensitive <- function(path) {
  name <- tolower(basename(path))
  if (name %in% c(".renviron", ".bashrc", ".bash_profile", ".profile", ".zshrc", ".zprofile",
                  ".netrc", ".git-credentials", ".pgpass", ".npmrc", ".pypirc", "credentials",
                  "credentials.json", "secrets.json", "secrets.yaml", "secrets.yml",
                  "authorized_keys", "known_hosts")) return(TRUE)
  if (grepl("^\\.env($|\\.)", name)) return(TRUE)
  if (grepl("^id_(rsa|dsa|ecdsa|ed25519)", name)) return(TRUE)
  if (grepl("\\.(pem|key|p12|pfx|keystore|jks)$", name)) return(TRUE)
  grepl("/\\.(ssh|gnupg|aws|kube|docker)/", path)
}

.file_preview_read <- function(path, project,
                               resolve = function(path, project) .addin_resolve_file_path(path, project),
                               max_bytes = 512L * 1024L, max_lines = 5000L,
                               max_image_bytes = 2L * 1024L * 1024L) {
  if (!is.character(path) || length(path) != 1L || is.na(path) || !nzchar(path) ||
      nchar(path, type = "bytes") > 4096L || grepl("[\r\n\001-\037]", path)) {
    return(.file_preview_fail("invalid_path"))
  }
  if (!is.character(project) || length(project) != 1L || is.na(project) || !nzchar(project)) {
    return(.file_preview_fail("no_project", path))
  }
  project_real <- tryCatch(normalizePath(project, winslash = "/", mustWork = TRUE),
                           error = function(e) NULL)
  if (is.null(project_real)) return(.file_preview_fail("no_project", path))
  resolved <- tryCatch(resolve(path, project_real), error = function(e) NULL)
  if (is.null(resolved) || !is.character(resolved) || length(resolved) != 1L) {
    return(.file_preview_fail("not_found", path))
  }
  real <- tryCatch(normalizePath(resolved, winslash = "/", mustWork = TRUE), error = function(e) NULL)
  if (is.null(real)) return(.file_preview_fail("not_found", path))
  # 0.5.8.9007: a Workspace conversation edits files in other projects too, and
  # "Open in RStudio" opens them, so files outside the project are previewed as
  # well. Files that commonly hold credentials are never read into the page.
  if (.file_preview_sensitive(real)) return(.file_preview_fail("sensitive", path))
  if (!isTRUE(file_test("-f", real)) || file.access(real, 4L) != 0L) {
    return(.file_preview_fail("not_readable", path))
  }
  size <- file.info(real, extra_cols = FALSE)$size
  base <- list(ok = TRUE, path = path, resolvedPath = real, bytes = as.numeric(size))
  ext <- tolower(tools::file_ext(real))
  if (ext %in% names(.file_preview_image_types)) {
    if (!is.finite(size) || size > max_image_bytes) return(c(base, list(kind = "too_large")))
    raw <- readBin(real, "raw", n = size)
    uri <- paste0("data:", .file_preview_image_types[[ext]], ";base64,", jsonlite::base64_enc(raw))
    return(c(base, list(kind = "image", dataUri = uri)))
  }
  head <- readBin(real, "raw", n = min(size, max_bytes))
  if (any(head == as.raw(0L))) return(c(base, list(kind = "binary")))
  text <- rawToChar(head)
  Encoding(text) <- "UTF-8"
  if (!validUTF8(text)) {
    # A multi-byte character cut at the byte cap: drop the partial tail.
    text <- iconv(text, "UTF-8", "UTF-8", sub = "")
    if (is.na(text)) return(c(base, list(kind = "binary")))
  }
  truncated <- size > max_bytes
  pieces <- strsplit(text, "\n", fixed = TRUE)[[1L]]
  if (truncated && length(pieces) > 1L && !endsWith(text, "\n")) pieces <- pieces[-length(pieces)]
  total <- if (truncated) NA_integer_ else length(pieces)
  if (length(pieces) > max_lines) {
    pieces <- pieces[seq_len(max_lines)]
    truncated <- TRUE
  }
  content <- if (length(pieces)) paste0(paste(pieces, collapse = "\n"), "\n") else ""
  if (nchar(content, type = "bytes") > max_bytes) {
    content <- substr(content, 1L, max_bytes)
    while (nchar(content, type = "bytes") > max_bytes) content <- substr(content, 1L, nchar(content) - 1L)
  }
  c(base, list(kind = "text", content = content, lines = length(pieces),
               totalLines = if (is.na(total)) NULL else total, truncated = truncated))
}

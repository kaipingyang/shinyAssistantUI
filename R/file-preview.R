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

# 0.5.8.9030: types the Files tab renders rather than showing as source.
.file_preview_render_types <- c(html = "html", htm = "html", md = "markdown", markdown = "markdown",
                                csv = "csv", tsv = "csv")

# Number of lines in a file (a missing final newline counts), or NULL when the file
# is bigger than `max_bytes`, so the count stays cheap (read in raw chunks, no parse).
.file_preview_count_lines <- function(path, size, max_bytes = 32L * 1024L * 1024L, chunk = 1024L * 1024L) {
  if (!is.finite(size) || size > max_bytes) return(NULL)
  con <- file(path, "rb")
  on.exit(close(con))
  newline <- as.raw(10L)
  count <- 0
  last <- NULL
  repeat {
    bytes <- readBin(con, "raw", n = chunk)
    if (!length(bytes)) break
    count <- count + sum(bytes == newline)
    last <- bytes[[length(bytes)]]
  }
  if (!is.null(last) && last != newline) count <- count + 1
  as.integer(count)
}

# UTF-8 text from raw bytes; NULL for binary (NUL bytes). A multi-byte character cut
# at a byte cap loses its partial tail.
.file_preview_decode <- function(bytes) {
  if (any(bytes == as.raw(0L))) return(NULL)
  text <- rawToChar(bytes)
  Encoding(text) <- "UTF-8"
  if (!validUTF8(text)) {
    text <- iconv(text, "UTF-8", "UTF-8", sub = "")
    if (is.na(text)) return(NULL)
  }
  text
}

# Source text: the first `max_bytes` / `max_lines` of the file (marked `truncated`).
.file_preview_source <- function(real, size, max_bytes, max_lines) {
  text <- .file_preview_decode(readBin(real, "raw", n = min(size, max_bytes)))
  if (is.null(text)) return(NULL)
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
  list(kind = "text", content = content, lines = length(pieces),
       totalLines = if (is.na(total)) NULL else total, truncated = truncated)
}

# CSV/TSV grid: header plus the first `max_rows` rows, read from at most `max_bytes`
# of the file (a row cut by that limit is dropped). Every cell stays a string.
# `totalRows` is exact when the whole file was parsed, a line count when that is
# cheap, otherwise NULL (the page then says "first N rows").
.file_preview_table <- function(real, size, sep, max_rows, max_bytes, max_count_bytes) {
  text <- .file_preview_decode(readBin(real, "raw", n = min(size, max_bytes)))
  if (is.null(text)) return(NULL)
  whole <- size <= max_bytes
  lines <- strsplit(text, "\n", fixed = TRUE)[[1L]]
  if (!whole && length(lines) > 1L && !endsWith(text, "\n")) lines <- lines[-length(lines)]
  lines <- sub("\r$", "", lines)
  lines <- lines[nzchar(lines)]
  if (!length(lines)) return(list(columns = character(), rows = matrix(character(), 0L, 0L), shown = 0L, totalRows = 0L))
  lines <- lines[seq_len(min(length(lines), max_rows + 1L))]
  parsed <- tryCatch({
    widths <- utils::count.fields(textConnection(lines), sep = sep, quote = "\"", comment.char = "",
                                  blank.lines.skip = TRUE)
    width <- max(widths, na.rm = TRUE)
    if (!is.finite(width) || width < 1L) stop("no columns")
    utils::read.table(text = lines, sep = sep, quote = "\"", header = FALSE, comment.char = "",
                      colClasses = "character", na.strings = character(), fill = TRUE,
                      strip.white = FALSE, blank.lines.skip = TRUE, check.names = FALSE,
                      col.names = paste0("V", seq_len(width)), nrows = max_rows + 1L,
                      stringsAsFactors = FALSE, encoding = "UTF-8")
  }, error = function(e) NULL, warning = function(w) NULL)
  if (is.null(parsed) || !nrow(parsed)) return(NULL)
  columns <- unname(unlist(parsed[1L, , drop = TRUE], use.names = FALSE))
  body <- parsed[-1L, , drop = FALSE]
  if (nrow(body) > max_rows) body <- body[seq_len(max_rows), , drop = FALSE]
  rows <- unname(as.matrix(body))
  shown <- nrow(rows)
  total <- shown
  if (!whole || length(lines) > max_rows) {
    n <- .file_preview_count_lines(real, size, max_bytes = max_count_bytes)
    total <- if (is.null(n)) NULL else max(shown, n - 1L)
  }
  list(columns = columns, rows = rows, shown = shown, totalRows = total)
}

.file_preview_read <- function(path, project,
                               resolve = function(path, project) .addin_resolve_file_path(path, project),
                               max_bytes = 512L * 1024L, max_lines = 5000L,
                               max_image_bytes = 2L * 1024L * 1024L,
                               max_render_bytes = 2L * 1024L * 1024L,
                               max_csv_rows = 2000L,
                               max_count_bytes = 32L * 1024L * 1024L) {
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
  render <- unname(.file_preview_render_types[ext])
  if (is.na(render)) render <- NULL
  large <- !is.finite(size) || size > max_render_bytes
  if (identical(render, "csv")) {
    table <- .file_preview_table(real, size, if (ext == "tsv") "\t" else ",", max_csv_rows,
                                 max_render_bytes, max_count_bytes)
    source <- .file_preview_source(real, size, max_bytes, max_lines)
    if (is.null(source)) return(c(base, list(kind = "binary")))
    if (is.null(table)) return(c(base, source))
    return(c(base, source, list(render = "csv", table = table)))
  }
  if (!is.null(render) && !large) {
    # Rendered HTML / Markdown need the whole file, so only the byte limit applies.
    text <- .file_preview_decode(readBin(real, "raw", n = size))
    if (is.null(text)) return(c(base, list(kind = "binary")))
    lines <- length(strsplit(text, "\n", fixed = TRUE)[[1L]])
    return(c(base, list(kind = "text", content = text, lines = lines, totalLines = lines,
                        truncated = FALSE, render = render)))
  }
  source <- .file_preview_source(real, size, max_bytes, max_lines)
  if (is.null(source)) return(c(base, list(kind = "binary")))
  if (large) {
    # Over the render limit: never rendered; the page shows this head as source.
    source$large <- TRUE
    source$totalLines <- .file_preview_count_lines(real, size, max_bytes = max_count_bytes)
  }
  c(base, source)
}

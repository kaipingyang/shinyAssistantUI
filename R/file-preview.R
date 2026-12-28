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
# 0.5.9.9022: `encoding` / `skip` from `.file_sniff()` (NULL = UTF-8; BOM bytes).
.file_preview_source <- function(real, size, max_bytes, max_lines, encoding = NULL, skip = 0L) {
  text <- .file_sniff_decode(readBin(real, "raw", n = min(size, max_bytes)), encoding, skip)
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
    truncated <- TRUE
    content <- substr(content, 1L, max_bytes)
    while (nchar(content, type = "bytes") > max_bytes) content <- substr(content, 1L, nchar(content) - 1L)
  }
  list(kind = "text", content = content, lines = length(pieces),
       totalLines = if (is.na(total)) NULL else total, truncated = truncated)
}

# 0.5.8.9032: CSV/TSV is read in pages of rows. A cursor is the byte offset where a
# record starts; a page reads at most `max_bytes` from it (in growing steps) and
# splits records at newlines outside double quotes, so a quoted field may hold
# newlines. A record cut by the byte limit is not used: the next cursor goes back to
# the end of the last whole record. Returns the record texts (no line ending) and the
# next cursor (NULL at the end of the file), `too_long` when one record does not fit
# in `max_bytes`, or NULL for binary data.
.file_preview_csv_records <- function(real, size, cursor, want, max_bytes, first_step = 64L * 1024L) {
  con <- file(real, "rb")
  on.exit(close(con))
  if (cursor > 0) seek(con, cursor, origin = "start")
  buf <- raw()
  step <- first_step
  repeat {
    room <- max_bytes - length(buf)
    chunk <- if (room > 0) readBin(con, "raw", n = min(step, room)) else raw()
    buf <- c(buf, chunk)
    eof <- cursor + length(buf) >= size || (room > 0 && !length(chunk))
    nl <- which(buf == as.raw(10L))
    quotes <- cumsum(buf == as.raw(34L))
    ends <- nl[quotes[nl] %% 2L == 0L]
    if (length(ends) >= want || eof || length(buf) >= max_bytes) break
    step <- step * 2L
  }
  if (eof && length(buf) && (!length(ends) || ends[[length(ends)]] < length(buf))) {
    ends <- c(ends, length(buf))
  }
  ends <- ends[seq_len(min(length(ends), want))]
  if (!length(ends)) {
    return(list(records = character(), next_cursor = NULL, too_long = !eof && length(buf) > 0L))
  }
  used <- buf[seq_len(ends[[length(ends)]])]
  if (any(used == as.raw(0L))) return(NULL)
  starts <- c(1L, ends[-length(ends)] + 1L)
  records <- vapply(seq_along(ends), function(i) {
    text <- rawToChar(used[starts[[i]]:ends[[i]]])
    Encoding(text) <- "UTF-8"
    if (!validUTF8(text)) text <- iconv(text, "UTF-8", "UTF-8", sub = "")
    sub("\r?\n$", "", text)
  }, character(1L))
  next_cursor <- cursor + length(used)
  list(records = records[!is.na(records) & nzchar(records)],
       next_cursor = if (next_cursor >= size) NULL else next_cursor, too_long = FALSE)
}

# Cells of CSV/TSV records (each may hold quoted newlines), all kept as strings; ragged
# records are padded to the widest one. NULL when they cannot be parsed.
.file_preview_csv_cells <- function(records, sep) {
  if (!length(records)) return(matrix(character(), 0L, 0L))
  tryCatch({
    widths <- utils::count.fields(textConnection(records), sep = sep, quote = "\"", comment.char = "",
                                  blank.lines.skip = TRUE)
    width <- max(widths, na.rm = TRUE)
    if (!is.finite(width) || width < 1L) stop("no columns")
    parsed <- utils::read.table(text = records, sep = sep, quote = "\"", header = FALSE, comment.char = "",
                                colClasses = "character", na.strings = character(), fill = TRUE,
                                strip.white = FALSE, blank.lines.skip = TRUE, check.names = FALSE,
                                col.names = paste0("V", seq_len(width)), stringsAsFactors = FALSE,
                                encoding = "UTF-8")
    unname(as.matrix(parsed))
  }, error = function(e) NULL, warning = function(w) NULL)
}

.file_preview_bad_cursor <- function(real, size, cursor) {
  if (!is.numeric(cursor) || length(cursor) != 1L || is.na(cursor) || !is.finite(cursor) ||
      cursor < 1 || cursor >= size || cursor != floor(cursor)) return(TRUE)
  # A cursor this reader handed out starts a record, so the byte before it is a newline.
  con <- file(real, "rb")
  on.exit(close(con))
  seek(con, cursor - 1, origin = "start")
  !identical(readBin(con, "raw", n = 1L), as.raw(10L))
}

# CSV/TSV grid: header plus the first `max_rows` rows. Every cell stays a string.
# `totalRows` is exact when the whole file fit in the first page, a line count when
# that is cheap (files up to `max_count_bytes`), otherwise NULL (the page then says
# "first N rows"). `nextCursor` asks for the following rows.
.file_preview_table <- function(real, size, sep, max_rows, max_bytes, max_count_bytes) {
  page <- .file_preview_csv_records(real, size, 0, max_rows + 1L, max_bytes)
  if (is.null(page) || isTRUE(page$too_long)) return(NULL)
  if (!length(page$records)) {
    return(list(columns = character(), rows = matrix(character(), 0L, 0L), shown = 0L, totalRows = 0L))
  }
  cells <- .file_preview_csv_cells(page$records, sep)
  if (is.null(cells) || !nrow(cells)) return(NULL)
  columns <- cells[1L, ]
  rows <- cells[-1L, , drop = FALSE]
  shown <- nrow(rows)
  total <- shown
  if (!is.null(page$next_cursor)) {
    n <- .file_preview_count_lines(real, size, max_bytes = max_count_bytes)
    total <- if (is.null(n)) NULL else max(shown, n - 1L)
  }
  list(columns = columns, rows = rows, shown = shown, totalRows = total, nextCursor = page$next_cursor)
}

# One later page of rows from `cursor` (a `nextCursor` from an earlier reply).
.file_preview_table_page <- function(real, size, sep, cursor, max_rows, max_bytes) {
  page <- .file_preview_csv_records(real, size, cursor, max_rows, max_bytes)
  if (is.null(page)) return(NULL)
  cells <- .file_preview_csv_cells(page$records, sep)
  if (is.null(cells)) return(NULL)
  list(rows = cells, shown = nrow(cells), cursor = cursor, nextCursor = page$next_cursor,
       tooLong = if (isTRUE(page$too_long)) TRUE else NULL)
}

.file_preview_read <- function(path, project,
                               resolve = function(path, project) .addin_resolve_file_path(path, project),
                               max_bytes = 512L * 1024L, max_lines = 5000L,
                               max_image_bytes = 2L * 1024L * 1024L,
                               max_render_bytes = 2L * 1024L * 1024L,
                               max_csv_rows = 100L,
                               max_csv_batch_bytes = 1024L * 1024L,
                               max_count_bytes = 32L * 1024L * 1024L,
                               cursor = NULL, documents = FALSE, datasets = FALSE) {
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
  # 0.5.9.9014: RTF / DOCX / DOC / PDF offer converted views (R/document-preview.R).
  if (isTRUE(documents) && is.null(cursor) && ext %in% .document_formats) {
    return(.document_preview_read(base, real, size, ext, max_bytes, max_lines))
  }
  # 0.5.9.9021: SAS datasets as a table (R/dataset-preview.R); read later in a worker.
  if (isTRUE(datasets) && is.null(cursor) && ext %in% .dataset_formats) {
    return(.dataset_preview_read(base, ext))
  }
  if (ext %in% names(.file_preview_image_types)) {
    if (!is.finite(size) || size > max_image_bytes) return(c(base, list(kind = "too_large")))
    raw <- readBin(real, "raw", n = size)
    uri <- paste0("data:", .file_preview_image_types[[ext]], ";base64,", jsonlite::base64_enc(raw))
    return(c(base, list(kind = "image", dataUri = uri)))
  }
  # 0.5.9.9021: text or binary from the first 8 KB (R/file-sniff.R), whatever the extension.
  # 0.5.9.9022: only NUL bytes make it binary; other text keeps the sniffed encoding.
  sniff <- if (is.null(cursor)) .file_sniff(real, size) else list(kind = "text", encoding = NULL, skip = 0L)
  if (identical(sniff$kind, "binary")) return(c(base, list(kind = "binary")))
  encoding <- sniff$encoding
  if (!is.null(encoding)) base$encoding <- encoding
  render <- unname(.file_preview_render_types[ext])
  if (is.na(render)) render <- NULL
  # The CSV grid reads UTF-8 pages; other encodings show the decoded source only.
  if (!is.null(encoding) && identical(render, "csv")) render <- NULL
  large <- !is.finite(size) || size > max_render_bytes
  if (!is.null(cursor)) {
    # 0.5.8.9032: a later page of a CSV/TSV grid.
    if (!identical(render, "csv") || .file_preview_bad_cursor(real, size, cursor)) {
      return(.file_preview_fail("invalid_cursor", path))
    }
    page <- .file_preview_table_page(real, size, if (ext == "tsv") "\t" else ",", cursor,
                                     max_csv_rows, max_csv_batch_bytes)
    if (is.null(page)) return(.file_preview_fail("parse_failed", path))
    return(c(base, list(kind = "page", render = "csv", table = page)))
  }
  if (identical(render, "csv")) {
    table <- .file_preview_table(real, size, if (ext == "tsv") "\t" else ",", max_csv_rows,
                                 max_csv_batch_bytes, max_count_bytes)
    source <- .file_preview_source(real, size, max_bytes, max_lines)
    if (is.null(source)) return(c(base, list(kind = "binary")))
    if (is.null(table)) return(c(base, source))
    return(c(base, source, list(render = "csv", table = table)))
  }
  if (!is.null(render) && !large) {
    # Rendered HTML / Markdown need the whole file, so only the byte limit applies.
    text <- .file_sniff_decode(readBin(real, "raw", n = size), encoding, sniff$skip)
    if (is.null(text)) return(c(base, list(kind = "binary")))
    lines <- length(strsplit(text, "\n", fixed = TRUE)[[1L]])
    return(c(base, list(kind = "text", content = text, lines = lines, totalLines = lines,
                        truncated = FALSE, render = render)))
  }
  source <- .file_preview_source(real, size, max_bytes, max_lines, encoding, sniff$skip)
  if (is.null(source)) return(c(base, list(kind = "binary")))
  if (large) {
    # Over the render limit: never rendered; the page shows this head as source.
    source$large <- TRUE
    # Newline bytes are not lines in UTF-16.
    source$totalLines <- if (grepl("^UTF-16", encoding %||% "")) NULL else
      .file_preview_count_lines(real, size, max_bytes = max_count_bytes)
  }
  c(base, source)
}

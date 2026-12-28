# 0.5.9.9021: text or binary, decided from a file's first bytes (not its extension).
#
# The Files tab previews any confirmed file. Before reading it as text, the reader
# looks at the first 8 KB (one `readBin()`, timed for the stall recorder): no NUL
# byte and valid UTF-8 means text; anything else is binary, shown as the Binary view
# ("Open in RStudio" / "Show in Files pane"). A UTF-8 character cut by the 8 KB limit
# is not counted as invalid. An empty file is text.

.file_sniff_max_bytes <- 8192L

# Drop the bytes of a UTF-8 character that a byte limit cut at the end of `bytes`.
.file_sniff_trim_partial <- function(bytes) {
  n <- length(bytes)
  if (!n) return(bytes)
  values <- as.integer(bytes[max(1L, n - 3L):n])
  # Position (from the end, 1 = last byte) of the last lead byte.
  for (back in seq_along(values)) {
    value <- values[[length(values) - back + 1L]]
    if (value < 0x80L) return(bytes)             # ASCII: nothing cut
    if (value >= 0xC0L) {                        # lead byte
      need <- if (value >= 0xF0L) 4L else if (value >= 0xE0L) 3L else 2L
      if (back < need) return(bytes[seq_len(n - back)])
      return(bytes)
    }
  }
  bytes
}

# "text" or "binary" for raw `bytes`; `cut` is TRUE when the file goes on past them.
.file_sniff_kind <- function(bytes, cut = FALSE) {
  if (!length(bytes)) return("text")
  if (any(bytes == as.raw(0L))) return("binary")
  if (isTRUE(cut)) bytes <- .file_sniff_trim_partial(bytes)
  if (!length(bytes)) return("text")
  text <- rawToChar(bytes)
  Encoding(text) <- "UTF-8"
  if (isTRUE(validUTF8(text))) "text" else "binary"
}

# Sniff the file at `real` (already resolved and checked by the caller).
.file_sniff <- function(real, size = NA_real_, max_bytes = .file_sniff_max_bytes) {
  bytes <- .aui_timed("file_sniff", tryCatch(
    readBin(real, "raw", n = max_bytes), error = function(e) NULL
  ))
  if (is.null(bytes)) return("binary")
  .file_sniff_kind(bytes, cut = isTRUE(is.finite(size) && size > length(bytes)))
}

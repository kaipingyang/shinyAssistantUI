# 0.5.9.9021: text or binary, decided from a file's first bytes (not its extension).
#
# The Files tab previews any confirmed file. Before reading it as text, the reader
# looks at the first 8 KB (one `readBin()`, timed for the stall recorder). Only a NUL
# byte makes a file binary (shown as the Binary view: "Open in RStudio" / "Show in
# Files pane"); a UTF-16 file with a BOM is text. 0.5.9.9022: text that is not valid
# UTF-8 is still text, decoded from (1) its BOM, (2) `stringi::stri_enc_detect()`
# (when installed) if the top guess is a known legacy encoding with confidence
# >= 0.5, (3) the session's native encoding when that is not UTF-8, (4) latin1. The
# chosen encoding is used for the whole preview read and sent to the page, which
# says "Shown as <encoding>". A UTF-8 character cut by the 8 KB limit is not counted
# as invalid. An empty file is text.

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

.file_sniff_legacy <- "^(GB18030|GBK|GB2312|Big5|Big5-HKSCS|Shift_JIS|EUC-.+|windows-125[0-8]|ISO-8859-[0-9]+)$"

# Encoding of non-UTF-8 text without a BOM.
.file_sniff_guess <- function(bytes) {
  if (requireNamespace("stringi", quietly = TRUE)) {
    guess <- tryCatch(stringi::stri_enc_detect(bytes)[[1L]], error = function(e) NULL)
    if (is.data.frame(guess) && nrow(guess) && isTRUE(guess$Confidence[[1L]] >= 0.5) &&
        grepl(.file_sniff_legacy, guess$Encoding[[1L]], ignore.case = TRUE)) {
      return(guess$Encoding[[1L]])
    }
  }
  info <- l10n_info()
  codeset <- info$codeset
  if (!isTRUE(info[["UTF-8"]]) && is.character(codeset) && length(codeset) == 1L &&
      !is.na(codeset) && nzchar(codeset) && !grepl("^(UTF-?8|ANSI_X3\\.4-1968|ASCII|C|POSIX)$", codeset, ignore.case = TRUE)) {
    return(codeset)
  }
  "latin1"
}

# What raw `bytes` hold; `cut` is TRUE when the file goes on past them. A list:
# kind ("text" / "binary"), encoding (NULL = UTF-8) and skip (BOM bytes to drop).
.file_sniff_bytes <- function(bytes, cut = FALSE) {
  text <- list(kind = "text", encoding = NULL, skip = 0L)
  if (!length(bytes)) return(text)
  head <- as.integer(bytes[seq_len(min(3L, length(bytes)))])
  if (length(head) >= 3L && identical(head[1:3], c(0xEFL, 0xBBL, 0xBFL))) {
    bytes <- bytes[-(1:3)]
    text$skip <- 3L
  } else if (length(head) >= 2L && identical(head[1:2], c(0xFFL, 0xFEL))) {
    return(list(kind = "text", encoding = "UTF-16LE", skip = 2L))
  } else if (length(head) >= 2L && identical(head[1:2], c(0xFEL, 0xFFL))) {
    return(list(kind = "text", encoding = "UTF-16BE", skip = 2L))
  }
  if (any(bytes == as.raw(0L))) return(list(kind = "binary", encoding = NULL, skip = 0L))
  if (text$skip) return(text)   # UTF-8 BOM: UTF-8 by declaration
  check <- if (isTRUE(cut)) .file_sniff_trim_partial(bytes) else bytes
  if (!length(check)) return(text)
  utf8 <- rawToChar(check)
  Encoding(utf8) <- "UTF-8"
  if (isTRUE(validUTF8(utf8))) return(text)
  text$encoding <- .file_sniff_guess(bytes)
  text
}

# "text" or "binary" for raw `bytes` (see `.file_sniff_bytes()`).
.file_sniff_kind <- function(bytes, cut = FALSE) .file_sniff_bytes(bytes, cut)$kind

# Sniff the file at `real` (already resolved and checked by the caller).
.file_sniff <- function(real, size = NA_real_, max_bytes = .file_sniff_max_bytes) {
  .aui_timed("file_sniff", {
    bytes <- tryCatch(readBin(real, "raw", n = max_bytes), error = function(e) NULL)
    if (is.null(bytes)) return(list(kind = "binary", encoding = NULL, skip = 0L))
    .file_sniff_bytes(bytes, cut = isTRUE(is.finite(size) && size > length(bytes)))
  })
}

# Text of raw `bytes` in `encoding` (NULL = UTF-8, invalid bytes dropped as before),
# without the first `skip` (BOM) bytes; NULL when it cannot be decoded.
.file_sniff_decode <- function(bytes, encoding = NULL, skip = 0L) {
  if (skip > 0L) bytes <- if (length(bytes) > skip) bytes[-seq_len(skip)] else raw()
  if (is.null(encoding)) return(.file_preview_decode(bytes))
  if (grepl("^UTF-16", encoding) && length(bytes) %% 2L) bytes <- bytes[-length(bytes)]
  if (!length(bytes)) return("")
  text <- iconv(list(bytes), from = encoding, to = "UTF-8", sub = "?")[[1L]]
  if (is.na(text)) return(NULL)
  Encoding(text) <- "UTF-8"
  text
}

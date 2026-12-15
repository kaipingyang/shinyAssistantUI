# 0.5.8.9035: download the file shown in the Files tab.
#
# Only a path the file preview reader resolved and returned (`ok = TRUE`,
# `resolvedPath`) gets a download link. Each link carries a random token that maps
# to that path inside one Shiny session's store; the URL itself comes from
# `session$registerDataObj()`, so it is served by that session only. The file is
# streamed by httpuv from disk (`list(file = , owned = FALSE)`): it is never read
# into R, sent through the WebSocket or turned into base64, and has no size cap.
# Each request checks again that the path is a readable regular file and not one
# `.file_preview_sensitive()` refuses.

.file_download_token_ok <- function(token) {
  is.character(token) && length(token) == 1L && !is.na(token) && grepl("^[0-9a-f]{32}$", token)
}

# The real path when `path` may be downloaded, else NULL (missing, directory,
# unreadable, or sensitive).
.file_download_check <- function(path) {
  if (!is.character(path) || length(path) != 1L || is.na(path) || !nzchar(path)) return(NULL)
  real <- tryCatch(normalizePath(path, winslash = "/", mustWork = TRUE), error = function(e) NULL)
  if (is.null(real) || .file_preview_sensitive(real)) return(NULL)
  if (!isTRUE(file_test("-f", real)) || file.access(real, 4L) != 0L) return(NULL)
  real
}

.file_download_response <- function(status, content = "", content_type = "text/plain; charset=UTF-8",
                                    headers = list()) {
  headers$`X-Content-Type-Options` <- "nosniff"
  headers$`Cache-Control` <- "no-store"
  structure(list(status = as.integer(status), content_type = content_type, content = content,
                 headers = headers), class = "httpResponse")
}

# Content-Disposition with an ASCII fallback name and the UTF-8 name (RFC 6266).
.file_download_disposition <- function(name) {
  ascii <- iconv(name, "UTF-8", "ASCII", sub = "_")
  if (is.na(ascii) || !nzchar(ascii)) ascii <- "download"
  ascii <- gsub("[\"\\\\\r\n;]", "_", ascii)
  encoded <- utils::URLencode(enc2utf8(name), reserved = TRUE)
  sprintf("attachment; filename=\"%s\"; filename*=UTF-8''%s", ascii, encoded)
}

.file_download_query_token <- function(query) {
  if (!is.character(query) || length(query) != 1L || is.na(query)) return(NULL)
  pairs <- strsplit(sub("^\\?", "", query), "&", fixed = TRUE)[[1L]]
  hit <- pairs[startsWith(pairs, "token=")]
  if (length(hit) != 1L) return(NULL)
  sub("^token=", "", hit)
}

# One store per Shiny session. `register(path)` returns a token or NULL; the
# oldest tokens are dropped past `max_entries`. `respond(req)` serves a request.
.new_file_download_store <- function(max_entries = 64L, token = .diagnostics_hex_token) {
  paths <- new.env(parent = emptyenv())
  order <- character()
  closed <- FALSE
  register <- function(path) {
    if (closed) return(NULL)
    real <- .file_download_check(path)
    if (is.null(real)) return(NULL)
    value <- token()
    if (!.file_download_token_ok(value)) return(NULL)
    assign(value, real, envir = paths)
    order <<- c(order, value)
    while (length(order) > max_entries) {
      rm(list = order[[1L]], envir = paths)
      order <<- order[-1L]
    }
    value
  }
  respond <- function(req) {
    if (closed) return(.file_download_response(410L, "Gone"))
    method <- req$REQUEST_METHOD %||% "GET"
    if (!method %in% c("GET", "HEAD")) return(.file_download_response(405L, "Method not allowed"))
    value <- .file_download_query_token(req$QUERY_STRING)
    if (!.file_download_token_ok(value) || !exists(value, envir = paths, inherits = FALSE)) {
      return(.file_download_response(404L, "Not found"))
    }
    real <- .file_download_check(get(value, envir = paths, inherits = FALSE))
    if (is.null(real)) return(.file_download_response(404L, "Not found"))
    .file_download_response(
      200L, list(file = real, owned = FALSE), "application/octet-stream",
      list(`Content-Disposition` = .file_download_disposition(basename(real)))
    )
  }
  close <- function() {
    closed <<- TRUE
    rm(list = ls(paths, all.names = TRUE), envir = paths)
    order <<- character()
    invisible(TRUE)
  }
  list(register = register, respond = respond, close = close,
       size = function() length(order))
}

# Wire the store to a session: `link(path)` returns a relative URL, or NULL when the
# path may not be downloaded or the session cannot serve data objects (e.g.
# MockShinySession). The data object is registered on the first link.
.file_download_binding <- function(session, name, store = .new_file_download_store()) {
  base <- NULL
  link <- function(path) {
    if (is.null(base) && !is.function(session$registerDataObj)) return(NULL)
    value <- store$register(path)
    if (is.null(value)) return(NULL)
    if (is.null(base)) {
      base <<- tryCatch(
        session$registerDataObj(name, store, function(data, req) data$respond(req)),
        error = function(e) NULL
      )
      if (!is.character(base) || length(base) != 1L) {
        base <<- NULL
        return(NULL)
      }
    }
    paste0(base, "&token=", value)
  }
  list(link = link, close = store$close)
}

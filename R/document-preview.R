# 0.5.9.9014: document preview (RTF / DOCX / DOC / PDF) in the Files tab.
#
# The Files tab reads a document like any file (`.file_preview_read(documents =
# TRUE)` answers `kind = "document"` with the views it can offer). Only when the
# page asks for a view (`op = "document"`) is anything converted:
#   pdf   LibreOffice → PDF (a .pdf is copied as is), shown by PDF.js in the page;
#   page  one PNG per page (pdftools), the fallback when PDF.js cannot load;
#   html  LibreOffice → HTML with embedded images, sanitized here, shown in the
#         sandboxed iframe of the HTML preview.
# All work (RTF preprocessing, LibreOffice, page count, PNG, HTML clean-up, cache
# eviction) runs in a child R process (`.aui_worker_run()`, woken by its exit, no
# timer); the main loop only stats the source and the cache. One job runs at a
# time per process; equal requests share it and a newer request from the same page
# supersedes that page's older one. Results live in the storage cache folder
# (`cache/documents/<key>/`), keyed by path, size, mtime and converter, and are
# served to the page through a session-scoped data object that only knows that
# folder and only the keys this session was given.

.document_formats <- c("rtf", "docx", "doc", "pdf")
.document_converter_version <- 1L

.document_max_bytes <- function() {
  value <- suppressWarnings(as.numeric(getOption("shinyAssistantUI.document_max_bytes", 50 * 1024^2))[[1L]])
  if (length(value) != 1L || is.na(value) || value <= 0) 50 * 1024^2 else value
}
.document_timeout_secs <- function() {
  value <- suppressWarnings(as.numeric(getOption("shinyAssistantUI.document_timeout_secs", 90))[[1L]])
  if (length(value) != 1L || is.na(value) || value <= 0) 90 else value
}
.document_cache_max_bytes <- function() {
  value <- suppressWarnings(as.numeric(getOption("shinyAssistantUI.document_cache_max_bytes", 500 * 1024^2))[[1L]])
  if (length(value) != 1L || is.na(value) || value <= 0) 500 * 1024^2 else value
}
.document_cache_max_entries <- 200L
.document_html_max_bytes <- 20 * 1024^2

# ── tools ────────────────────────────────────────────────────────────────────
.document_env <- new.env(parent = emptyenv())

# The LibreOffice binary (option `shinyAssistantUI.soffice`, else `soffice` /
# `libreoffice` on PATH, found by stat, no child process) and whether pdftools is
# installed (not loaded). Looked up once per process.
.document_find_soffice <- function() {
  forced <- getOption("shinyAssistantUI.soffice")
  if (is.character(forced) && length(forced) == 1L) {
    return(if (nzchar(forced) && isTRUE(file.access(forced, 1L) == 0L)) forced else NULL)
  }
  dirs <- strsplit(Sys.getenv("PATH"), .Platform$path.sep, fixed = TRUE)[[1L]]
  for (name in c("soffice", "libreoffice")) {
    for (dir in dirs[nzchar(dirs)]) {
      path <- file.path(dir, name)
      if (isTRUE(file_test("-f", path)) && isTRUE(file.access(path, 1L) == 0L)) return(path)
    }
  }
  NULL
}

.document_tools <- function() {
  cached <- .document_env$tools
  if (is.list(cached)) return(cached)
  tools <- .aui_timed("document_tools", {
    soffice <- .document_find_soffice()
    stamp <- if (is.null(soffice)) "none" else {
      real <- tryCatch(normalizePath(soffice, mustWork = TRUE), error = function(e) soffice)
      paste(real, format(as.numeric(file.mtime(real)), nsmall = 0))
    }
    list(soffice = soffice, pdftools = nzchar(system.file(package = "pdftools")),
         id = paste0("v", .document_converter_version, ":", stamp))
  })
  .document_env$tools <- tools
  tools
}

# ── RTF preprocessing (on a temporary copy; the file itself is never changed) ──

# Raw UTF-8 text in an RTF file (some writers emit it) is read by LibreOffice as
# cp1252 ("±" becomes "Â±"). When the file is valid UTF-8 with non-ASCII bytes and
# has no `\bin` (raw binary) data, every non-ASCII character becomes `\uN?` (N a
# signed 16-bit value; characters past U+FFFF as a surrogate pair). Hex picture data
# (`\pict`) is ASCII and is not touched. Anything else is left as it is.
.document_rtf_utf8_escape <- function(text) {
  bytes <- charToRaw(text)
  if (!any(bytes > as.raw(0x7f))) return(text)
  if (grepl("\\\\bin-?[0-9]", text, useBytes = TRUE)) return(text)
  utf <- text
  Encoding(utf) <- "UTF-8"
  if (!validUTF8(utf)) return(text)
  group <- grepl("\\\\uc0(?![0-9])", text, perl = TRUE, useBytes = TRUE)
  runs <- gregexpr("[^\\x01-\\x7F]+", utf, perl = TRUE)
  regmatches(utf, runs) <- list(vapply(regmatches(utf, runs)[[1L]], function(run) {
    codes <- utf8ToInt(run)
    units <- unlist(lapply(codes, function(code) {
      if (code <= 0xFFFF) return(code)
      code <- code - 0x10000
      c(0xD800 + code %/% 0x400, 0xDC00 + code %% 0x400)
    }))
    units <- ifelse(units > 32767, units - 65536, units)
    out <- paste0("\\u", units, "?", collapse = "")
    if (group) out <- paste0("{\\uc1", out, "}")
    out
  }, character(1L), USE.NAMES = FALSE))
  out <- enc2native(utf)
  Encoding(out) <- "unknown"
  out
}

# Adapted from the team's RTF→PDF conversion helper. LibreOffice (a) breaks pages
# early at the `{\pard\fs2\par}\page{\pard\fs2\par}` blocks some writers use, and
# (b) pushes the body down by about one header block, so the last lines of a full
# page overflow. Step 1 turns those blocks into `{\fs2\pagebb\par}` (page break
# before). Step 2, only when every `\margt`, `\headery` and `\margb` value is the
# same throughout and the header has no room of its own (`\headery >= \margt`),
# gives 0.75" back at the bottom: `\margb` = max(180, margb - 1080). Top margin,
# header position and side margins stay as they are.
.document_rtf_fix <- function(text) {
  pat_page <- "{\\pard\\fs2\\par}\\page{\\pard\\fs2\\par}"
  hits <- gregexpr(pat_page, text, fixed = TRUE, useBytes = TRUE)[[1L]]
  n_page <- if (hits[[1L]] == -1L) 0L else length(hits)
  if (n_page > 0L) text <- gsub(pat_page, "{\\fs2\\pagebb\\par}", text, fixed = TRUE, useBytes = TRUE)
  values <- function(word) {
    unique(regmatches(text, gregexpr(paste0("\\\\", word, "[0-9]+"), text, useBytes = TRUE))[[1L]])
  }
  m_margt <- values("margt")
  m_hdry <- values("headery")
  m_margb <- values("margb")
  n_margb <- 0L
  if (length(m_margt) == 1L && length(m_hdry) == 1L && length(m_margb) == 1L) {
    margt <- suppressWarnings(as.integer(sub("\\\\margt", "", m_margt)))
    hdry <- suppressWarnings(as.integer(sub("\\\\headery", "", m_hdry)))
    margb <- suppressWarnings(as.integer(sub("\\\\margb", "", m_margb)))
    if (!is.na(margt) && !is.na(hdry) && !is.na(margb) && hdry >= margt) {
      n_margb <- max(180L, margb - 1080L)
      text <- gsub("\\\\margb[0-9]+", paste0("\\\\margb", n_margb), text, useBytes = TRUE)
    }
  }
  list(text = text, n_page = n_page, n_margb = n_margb)
}

# Pages the RTF asks for: one plus each `\page` / `\pagebb` control word.
.document_rtf_expected_pages <- function(text) {
  hits <- gregexpr("(?<!\\\\)\\\\page(bb)?(?![A-Za-z])", text, perl = TRUE, useBytes = TRUE)[[1L]]
  1L + if (hits[[1L]] == -1L) 0L else length(hits)
}

# ── HTML clean-up ─────────────────────────────────────────────────────────────
# LibreOffice output only, shown in a sandboxed iframe (no scripts, no same-origin);
# this is a second line: scripts, frames, plugins, <base>/<link>/refresh, event
# handler attributes and script / non-image data URLs are removed.
.document_sanitize_html <- function(html) {
  html <- gsub("(?is)<script\\b[^>]*>.*?</script\\s*>", "", html, perl = TRUE)
  html <- gsub("(?is)<(iframe|object|embed|applet|frameset|frame|noscript)\\b[^>]*>.*?</\\1\\s*>", "",
               html, perl = TRUE)
  html <- gsub("(?is)</?(script|iframe|object|embed|applet|frameset|frame|base|link|noscript)\\b[^>]*>", "",
               html, perl = TRUE)
  html <- gsub("(?is)<meta\\b[^>]*http-equiv[^>]*>", "", html, perl = TRUE)
  tags <- gregexpr("<[A-Za-z][^>]*>", html, perl = TRUE)
  regmatches(html, tags) <- list(vapply(regmatches(html, tags)[[1L]], function(tag) {
    tag <- gsub("(?is)\\s+on[a-z]+\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)", "", tag, perl = TRUE)
    attr_re <- "(?is)\\s+(href|src|action|formaction|xlink:href|background|poster|data)\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)"
    hits <- gregexpr(attr_re, tag, perl = TRUE)
    parts <- regmatches(tag, hits)[[1L]]
    if (length(parts)) {
      keep <- vapply(parts, function(part) {
        value <- sub("(?is)^\\s+[^=]+=\\s*", "", part, perl = TRUE)
        value <- gsub("^[\"']|[\"']$", "", value)
        value <- tolower(gsub("[\\s\\x00-\\x1f]+", "", value, perl = TRUE))
        !(grepl("^(javascript|vbscript):", value) || (startsWith(value, "data:") && !startsWith(value, "data:image/")))
      }, logical(1L))
      parts[!keep] <- ""
      regmatches(tag, hits) <- list(parts)
    }
    tag
  }, character(1L), USE.NAMES = FALSE))
  html
}

# ── cache ─────────────────────────────────────────────────────────────────────
.document_cache_dir <- function() .aui_storage_path("document_cache")

.document_cache_key <- function(real, size, mtime, tools_id) {
  text <- paste(enc2utf8(real), format(as.numeric(size), scientific = FALSE),
                format(as.numeric(mtime), nsmall = 3), tools_id, sep = "\n")
  hash <- .native_sha256(charToRaw(text))
  if (is.null(hash)) {
    hash <- sub("^md5:", "", .aui_hash_bytes(charToRaw(text)))
  }
  substr(hash, 1L, 32L)
}

# Keeps at most `max_entries` result folders and `max_bytes` in total; the least
# recently used (folder mtime, touched on every hit) go first; `keep` stays.
.document_cache_evict <- function(cache_root, max_bytes = .document_cache_max_bytes(),
                                  max_entries = .document_cache_max_entries, keep = NULL) {
  if (!dir.exists(cache_root)) return(character())
  names <- list.files(cache_root)
  names <- names[grepl("^[0-9a-f]{32}$", names)]
  if (!length(names)) return(character())
  dirs <- file.path(cache_root, names)
  sizes <- vapply(dirs, function(dir) {
    files <- list.files(dir, full.names = TRUE, all.files = TRUE, no.. = TRUE)
    sum(file.info(files, extra_cols = FALSE)$size, na.rm = TRUE)
  }, numeric(1L))
  when <- file.info(dirs, extra_cols = FALSE)$mtime
  kept <- names %in% keep
  order <- order(kept, as.numeric(when), decreasing = TRUE)
  total <- 0
  count <- 0L
  removed <- character()
  for (i in order) {
    if (kept[[i]] || (count < max_entries && total + sizes[[i]] <= max_bytes)) {
      total <- total + sizes[[i]]
      count <- count + 1L
    } else {
      unlink(dirs[[i]], recursive = TRUE, force = TRUE)
      removed <- c(removed, names[[i]])
    }
  }
  removed
}

.document_result_file <- function(task, page = NULL) {
  switch(task, pdf = "document.pdf", html = "document.html",
         page = sprintf("page-%d.png", as.integer(page)))
}

.document_read_meta <- function(dir) {
  path <- file.path(dir, "meta.json")
  if (!file.exists(path)) return(NULL)
  tryCatch(jsonlite::read_json(path), error = function(e) NULL)
}

# ── worker (child R process) ──────────────────────────────────────────────────
.document_soffice <- function(soffice, profile, args, outdir, timeout) {
  dir.create(profile, recursive = TRUE, showWarnings = FALSE)
  url <- paste0("file://", utils::URLencode(normalizePath(profile, winslash = "/", mustWork = FALSE)))
  dir.create(outdir, recursive = TRUE, showWarnings = FALSE)
  processx::run(soffice, c("--headless", "--norestore", "--nolockcheck", paste0("-env:UserInstallation=", url),
                           args, "--outdir", outdir),
                timeout = timeout, error_on_status = FALSE, cleanup_tree = TRUE,
                stdout = NULL, stderr = NULL)
}

# A temporary input for LibreOffice: RTF preprocessed, others copied as is.
.document_prepare_input <- function(src, format, work) {
  input <- file.path(work, paste0("input.", format))
  expected <- NULL
  if (identical(format, "rtf")) {
    text <- readChar(src, file.info(src)$size, useBytes = TRUE)
    text <- .document_rtf_utf8_escape(text)
    text <- .document_rtf_fix(text)$text
    expected <- .document_rtf_expected_pages(text)
    writeChar(text, input, eos = NULL, useBytes = TRUE)
  } else if (!file.copy(src, input, overwrite = TRUE)) stop("copy failed")
  list(input = input, expected = expected)
}

.document_write_meta <- function(out_dir, fields) {
  meta <- .document_read_meta(out_dir) %||% list()
  for (name in names(fields)) meta[[name]] <- fields[[name]]
  tmp <- file.path(out_dir, paste0(".meta-", Sys.getpid(), ".json"))
  jsonlite::write_json(meta, tmp, auto_unbox = TRUE, null = "null")
  file.rename(tmp, file.path(out_dir, "meta.json"))
  meta
}

# One conversion step; returns list(ok, pages, expectedPages, ms) or list(ok = FALSE,
# error, detail). Runs in a worker, but also works in-process (tests).
.document_worker_job <- function(src, format, task, page = NULL, out_dir, soffice = NULL, profile,
                                 cache_root = dirname(out_dir), timeout = 80,
                                 max_bytes = .document_cache_max_bytes(),
                                 max_entries = .document_cache_max_entries) {
  started <- Sys.time()
  fail <- function(error, detail = NULL) list(ok = FALSE, error = error, detail = detail)
  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
  work <- tempfile("aui-doc-")
  dir.create(work)
  on.exit(unlink(work, recursive = TRUE, force = TRUE), add = TRUE)
  pdf <- file.path(out_dir, "document.pdf")
  meta <- .document_read_meta(out_dir) %||% list()
  convert <- function(target, filter) {
    if (is.null(soffice)) return(fail("no_libreoffice"))
    prepared <- .document_prepare_input(src, format, work)
    args <- c(if (identical(format, "rtf")) "--infilter=Rich Text Format", "--convert-to", filter, prepared$input)
    run <- .document_soffice(soffice, profile, args, file.path(work, "out"), timeout)
    if (isTRUE(run$timeout)) return(fail("timeout"))
    produced <- list.files(file.path(work, "out"), full.names = TRUE)
    produced <- produced[grepl(paste0("\\.", if (startsWith(filter, "html")) "html" else "pdf", "$"), produced)]
    if (!length(produced)) return(fail("convert_failed", sprintf("LibreOffice exit status %s", run$status)))
    list(ok = TRUE, path = produced[[1L]], expected = prepared$expected)
  }
  if (task %in% c("pdf", "page") && !file.exists(pdf)) {
    expected <- NULL
    if (identical(format, "pdf")) {
      tmp <- file.path(out_dir, ".document.pdf.tmp")
      if (!file.copy(src, tmp, overwrite = TRUE)) return(fail("copy_failed"))
    } else {
      made <- convert(pdf, "pdf")
      if (!isTRUE(made$ok)) return(made)
      tmp <- file.path(out_dir, ".document.pdf.tmp")
      if (!file.copy(made$path, tmp, overwrite = TRUE)) return(fail("copy_failed"))
      expected <- made$expected
    }
    file.rename(tmp, pdf)
    pages <- if (nzchar(system.file(package = "pdftools")))
      tryCatch(as.integer(pdftools::pdf_info(pdf)$pages), error = function(e) NA_integer_) else NA_integer_
    meta <- .document_write_meta(out_dir, list(pages = if (is.na(pages)) NULL else pages, expectedPages = expected,
                                               format = format,
                                               pdfMs = round(as.numeric(difftime(Sys.time(), started, units = "secs")) * 1000)))
  }
  if (identical(task, "page")) {
    if (!nzchar(system.file(package = "pdftools"))) return(fail("no_pdftools"))
    pages <- as.integer(meta$pages %||% NA_integer_)
    page <- as.integer(page)
    if (is.na(page) || page < 1L || (!is.na(pages) && page > pages)) return(fail("bad_page"))
    target <- file.path(out_dir, sprintf("page-%d.png", page))
    tmp <- file.path(work, sprintf("page-%d.png", page))
    ok <- tryCatch({
      # `filenames` is a sprintf() format: a literal name (with % doubled) is fine.
      suppressWarnings(pdftools::pdf_convert(pdf, format = "png", pages = page, dpi = 110, verbose = FALSE,
                                             filenames = gsub("%", "%%", tmp, fixed = TRUE)))
      file.exists(tmp)
    }, error = function(e) FALSE)
    if (!ok || !file.copy(tmp, target, overwrite = TRUE)) return(fail("render_failed"))
  }
  if (identical(task, "html")) {
    made <- convert(NULL, "html:HTML (StarWriter):EmbedImages")
    if (!isTRUE(made$ok)) return(made)
    html <- readChar(made$path, file.info(made$path)$size, useBytes = TRUE)
    html <- .document_sanitize_html(html)
    tmp <- file.path(out_dir, ".document.html.tmp")
    writeChar(html, tmp, eos = NULL, useBytes = TRUE)
    file.rename(tmp, file.path(out_dir, "document.html"))
    if (is.null(meta$expectedPages) && !is.null(made$expected)) {
      meta <- .document_write_meta(out_dir, list(expectedPages = made$expected, format = format))
    } else if (!file.exists(file.path(out_dir, "meta.json"))) {
      meta <- .document_write_meta(out_dir, list(format = format))
    }
  }
  tryCatch(.document_cache_evict(cache_root, max_bytes, max_entries, keep = basename(out_dir)),
           error = function(e) NULL)
  list(ok = TRUE, pages = meta$pages, expectedPages = meta$expectedPages,
       ms = round(as.numeric(difftime(Sys.time(), started, units = "secs")) * 1000))
}

# ── converter (process level) ─────────────────────────────────────────────────
.document_profile_dir <- function() file.path(tempdir(), "aui-libreoffice-profile")

.new_document_converter <- function(cache_dir = NULL, run = .aui_worker_run, tools = .document_tools,
                                    max_queue = 4L, timeout = .document_timeout_secs) {
  state <- new.env(parent = emptyenv())
  state$queue <- list()   # jobs waiting: list(id, key, task, page, args, waiters)
  state$running <- NULL
  state$serial <- 0L
  cache <- function() cache_dir %||% .document_cache_dir()
  reply <- function(waiters, value) {
    for (w in waiters) tryCatch(w$on_done(value), error = function(e) NULL)
  }
  job_of <- function(job) paste(job$key, job$task, job$page %||% "")
  hit <- function(dir, task, page) {
    file <- .document_result_file(task, page)
    if (!file.exists(file.path(dir, file))) return(NULL)
    meta <- .document_read_meta(dir)
    if (is.null(meta)) return(NULL)
    tryCatch(Sys.setFileTime(dir, Sys.time()), error = function(e) NULL)
    meta
  }
  success <- function(key, task, page, meta) {
    list(ok = TRUE, key = key, file = .document_result_file(task, page), task = task,
         page = if (identical(task, "page")) as.integer(page) else NULL,
         pages = if (is.null(meta$pages)) NULL else as.integer(meta$pages),
         expectedPages = if (is.null(meta$expectedPages)) NULL else as.integer(meta$expectedPages),
         ms = meta$ms)
  }
  pump <- function() {
    if (!is.null(state$running) || !length(state$queue)) return(invisible(NULL))
    job <- state$queue[[1L]]
    state$queue <- state$queue[-1L]
    state$running <- job
    job$cancel <- run(".document_worker_job", job$args, on_done = function(result) {
      if (!identical(state$running$id, job$id)) return(invisible(NULL))
      waiters <- state$running$waiters
      state$running <- NULL
      value <- if (isTRUE(result$ok) && isTRUE(result$value$ok)) {
        success(job$key, job$task, job$page, c(result$value, list(ms = result$value$ms)))
      } else if (isTRUE(result$ok)) {
        list(ok = FALSE, error = result$value$error %||% "convert_failed", detail = result$value$detail)
      } else {
        list(ok = FALSE, error = if (isTRUE(result$timeout)) "timeout" else "worker_failed",
             detail = result$error)
      }
      reply(waiters, value)
      pump()
    }, timeout = timeout())
    if (identical(state$running$id, job$id)) state$running$cancel <- job$cancel
    invisible(NULL)
  }
  # Drops `owner`'s waiters from every job but `except`; jobs left without waiters
  # are removed (the running one is cancelled).
  supersede <- function(owner, except = NULL, error = "superseded") {
    dropped <- list()
    keep <- list()
    for (job in state$queue) {
      if (identical(job$id, except)) { keep[[length(keep) + 1L]] <- job; next }
      mine <- vapply(job$waiters, function(w) identical(w$owner, owner), logical(1L))
      dropped <- c(dropped, job$waiters[mine])
      job$waiters <- job$waiters[!mine]
      if (length(job$waiters)) keep[[length(keep) + 1L]] <- job
    }
    state$queue <- keep
    running <- state$running
    if (!is.null(running) && !identical(running$id, except)) {
      mine <- vapply(running$waiters, function(w) identical(w$owner, owner), logical(1L))
      dropped <- c(dropped, running$waiters[mine])
      state$running$waiters <- running$waiters[!mine]
      if (!length(state$running$waiters)) {
        if (is.function(running$cancel)) tryCatch(running$cancel(), error = function(e) NULL)
        state$running <- NULL
      }
    }
    reply(dropped, list(ok = FALSE, error = error))
  }
  submit <- function(real, format, task, page = NULL, owner, on_done) {
    tools_now <- tools()
    info <- .aui_timed("document_stat", file.info(real, extra_cols = FALSE))
    if (is.na(info$size)) return(on_done(list(ok = FALSE, error = "not_found")))
    key <- .document_cache_key(real, info$size, info$mtime, tools_now$id)
    dir <- file.path(cache(), key)
    meta <- .aui_timed("document_cache_hit", hit(dir, task, page))
    if (!is.null(meta)) {
      supersede(owner)
      return(on_done(success(key, task, page, meta)))
    }
    waiter <- list(owner = owner, on_done = on_done)
    job <- list(key = key, task = task, page = page)
    id <- job_of(job)
    if (!is.null(state$running) && identical(state$running$id, id)) {
      supersede(owner, except = id)
      state$running$waiters <- c(state$running$waiters, list(waiter))
      return(invisible(NULL))
    }
    for (i in seq_along(state$queue)) {
      if (identical(state$queue[[i]]$id, id)) {
        supersede(owner, except = id)
        # `supersede` may have dropped jobs: find it again.
        for (j in seq_along(state$queue)) if (identical(state$queue[[j]]$id, id))
          state$queue[[j]]$waiters <- c(state$queue[[j]]$waiters, list(waiter))
        return(invisible(NULL))
      }
    }
    supersede(owner)
    if (length(state$queue) >= max_queue) {
      oldest <- state$queue[[1L]]
      state$queue <- state$queue[-1L]
      reply(oldest$waiters, list(ok = FALSE, error = "busy"))
    }
    job$id <- id
    job$waiters <- list(waiter)
    job$args <- list(src = real, format = format, task = task, page = page, out_dir = dir,
                     soffice = tools_now$soffice, profile = .document_profile_dir(),
                     cache_root = cache(), timeout = max(10, timeout() - 10))
    state$queue[[length(state$queue) + 1L]] <- job
    pump()
    invisible(NULL)
  }
  list(submit = submit, drop_owner = function(owner) supersede(owner, error = "closed"),
       queued = function() length(state$queue), running = function() !is.null(state$running))
}

.document_converter <- function() {
  conv <- .document_env$converter
  if (is.null(conv)) {
    conv <- .new_document_converter(run = function(fn, args, on_done, timeout) {
      if (!isTRUE(.aui_worker_available())) {
        later::later(function() on_done(list(ok = FALSE, error = "callr/processx not installed")), 0)
        return(function() invisible(NULL))
      }
      .aui_worker_run(fn, args, on_done = on_done, timeout = timeout, tree = TRUE)
    })
    .document_env$converter <- conv
  }
  conv
}

# ── per-session grants and data object ───────────────────────────────────────
# Document ids: random tokens for the paths the preview reader confirmed in this
# session (the page sends the id back, never a path to convert).
.new_document_grants <- function(max_entries = 64L, token = .diagnostics_hex_token) {
  paths <- new.env(parent = emptyenv())
  order <- character()
  grant <- function(path) {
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
  path <- function(id) {
    if (!.file_download_token_ok(id) || !exists(id, envir = paths, inherits = FALSE)) return(NULL)
    .file_download_check(get(id, envir = paths, inherits = FALSE))
  }
  list(grant = grant, path = path)
}

.document_process_token <- function() {
  token <- .document_env$token
  if (is.null(token)) {
    token <- .diagnostics_hex_token()
    .document_env$token <- token
  }
  token
}

.document_query <- function(query) {
  if (!is.character(query) || length(query) != 1L || is.na(query)) return(list())
  pairs <- strsplit(sub("^\\?", "", query), "&", fixed = TRUE)[[1L]]
  keys <- sub("=.*$", "", pairs)
  values <- sub("^[^=]*=?", "", pairs)
  out <- list()
  for (name in c("token", "key", "file")) {
    hit <- values[keys == name]
    out[[name]] <- if (length(hit) == 1L) hit else NA_character_
  }
  out
}

# Serves `<cache_dir>/<key>/<file>` for keys granted to this session; `file` is
# document.pdf or page-N.png. GET/HEAD only; the per-process token must match.
.new_document_store <- function(cache_dir, token = .document_process_token()) {
  keys <- new.env(parent = emptyenv())
  closed <- FALSE
  answer <- function(status, text = "") .file_download_response(status, text)
  respond <- function(req) {
    if (closed) return(answer(410L, "Gone"))
    method <- req$REQUEST_METHOD %||% "GET"
    if (!method %in% c("GET", "HEAD")) return(answer(405L, "Method not allowed"))
    q <- .document_query(req$QUERY_STRING)
    if (!is.character(token) || is.na(q$token) || !.viewer_restore_same_secret(q$token, token)) {
      return(answer(403L, "Forbidden"))
    }
    if (is.na(q$key) || !grepl("^[0-9a-f]{32}$", q$key) || !exists(q$key, envir = keys, inherits = FALSE) ||
        is.na(q$file) || !grepl("^(document\\.pdf|page-[0-9]{1,5}\\.png)$", q$file)) {
      return(answer(404L, "Not found"))
    }
    path <- file.path(cache_dir, q$key, q$file)
    if (!isTRUE(file_test("-f", path))) return(answer(404L, "Not found"))
    real <- normalizePath(path, winslash = "/")
    structure(list(
      status = 200L, content_type = if (endsWith(q$file, ".pdf")) "application/pdf" else "image/png",
      content = list(file = real, owned = FALSE),
      headers = list(`X-Content-Type-Options` = "nosniff", `Cache-Control` = "private, max-age=600",
                     `Content-Disposition` = paste0("inline; filename=\"", q$file, "\""))
    ), class = "httpResponse")
  }
  list(grant = function(key) if (is.character(key) && grepl("^[0-9a-f]{32}$", key)) assign(key, TRUE, envir = keys),
       respond = respond,
       close = function() { closed <<- TRUE; rm(list = ls(keys), envir = keys); invisible(TRUE) },
       token = function() token)
}

# Wires grants, store and converter to one Shiny session.
.document_binding <- function(session, name, converter = .document_converter(), cache_dir = NULL) {
  grants <- .new_document_grants()
  store <- NULL
  base <- NULL
  owner <- paste0("s-", as.character(session$token %||% name)[[1L]])
  ensure <- function() {
    if (!is.null(base)) return(TRUE)
    if (!is.function(session$registerDataObj)) return(FALSE)
    store <<- .new_document_store(cache_dir %||% .document_cache_dir())
    base <<- tryCatch(session$registerDataObj(name, store, function(data, req) data$respond(req)),
                      error = function(e) NULL)
    if (!is.character(base) || length(base) != 1L) { base <<- NULL; return(FALSE) }
    TRUE
  }
  link <- function(key, file) {
    if (!ensure()) return(NULL)
    store$grant(key)
    paste0(base, "&token=", store$token(), "&key=", key, "&file=", file)
  }
  convert <- function(id, view, page, on_done) {
    real <- grants$path(id)
    if (is.null(real)) return(on_done(list(ok = FALSE, error = "not_found")))
    format <- tolower(tools::file_ext(real))
    if (!format %in% .document_formats) return(on_done(list(ok = FALSE, error = "unsupported")))
    task <- switch(view, pdf = "pdf", pages = "page", html = "html", NULL)
    if (is.null(task) || (identical(task, "html") && identical(format, "pdf"))) {
      return(on_done(list(ok = FALSE, error = "unsupported")))
    }
    converter$submit(real, format, task, page = if (identical(task, "page")) page else NULL,
                     owner = owner, on_done = function(result) {
      if (!isTRUE(result$ok)) return(on_done(result))
      out <- list(ok = TRUE, kind = "document-view", view = view, pages = result$pages,
                  expectedPages = result$expectedPages, ms = result$ms)
      if (identical(task, "html")) {
        path <- file.path(cache_dir %||% .document_cache_dir(), result$key, result$file)
        size <- file.info(path)$size
        if (is.na(size)) return(on_done(list(ok = FALSE, error = "convert_failed")))
        if (size > .document_html_max_bytes) return(on_done(list(ok = FALSE, error = "html_too_large")))
        content <- .aui_timed("document_html_read", readChar(path, size, useBytes = TRUE))
        Encoding(content) <- "UTF-8"
        out$content <- content
      } else {
        out$url <- link(result$key, result$file)
        if (is.null(out$url)) return(on_done(list(ok = FALSE, error = "unavailable")))
        if (identical(task, "page")) out$page <- result$page
      }
      on_done(out)
    })
  }
  list(grant = grants$grant, convert = convert,
       close = function() {
         tryCatch(converter$drop_owner(owner), error = function(e) NULL)
         if (!is.null(store)) store$close()
         invisible(TRUE)
       })
}

# PDF.js files (vendored in inst/www/pdfjs), served from a resource path named by
# its version; registered the first time a page enables document preview.
.document_pdfjs_version <- "6.5.438"
.document_pdfjs_config <- function() {
  dir <- system.file("www", "pdfjs", package = "shinyAssistantUI")
  if (!nzchar(dir)) return(NULL)
  prefix <- paste0("aui-pdfjs-", .document_pdfjs_version)
  ok <- tryCatch({ shiny::addResourcePath(prefix, dir); TRUE }, error = function(e) FALSE)
  if (!ok) return(NULL)
  list(module = paste0(prefix, "/pdf.min.mjs"), worker = paste0(prefix, "/pdf.worker.min.mjs"))
}

# What the reader answers for a document (`.file_preview_read(documents = TRUE)`).
.document_preview_read <- function(base, real, size, ext, max_bytes, max_lines) {
  tools <- .document_tools()
  source <- if (identical(ext, "rtf")) .file_preview_source(real, size, max_bytes, max_lines) else NULL
  if (!is.finite(size) || size > .document_max_bytes()) {
    note <- sprintf("This document is too large to convert (over %s MB).", round(.document_max_bytes() / 1024^2))
    if (!is.null(source)) return(c(base, source, list(note = note)))
    return(c(base, list(kind = "too_large", note = note)))
  }
  if (identical(ext, "pdf")) {
    views <- c("pdf", if (isTRUE(tools$pdftools)) "pages")
  } else if (is.null(tools$soffice)) {
    note <- "LibreOffice is not installed, so this document cannot be converted."
    if (!is.null(source)) return(c(base, source, list(note = "LibreOffice is not installed; showing the RTF source.")))
    return(c(base, list(kind = "binary", note = note)))
  } else {
    views <- c("pdf", if (isTRUE(tools$pdftools)) "pages", "html", if (!is.null(source)) "source")
  }
  c(base, source[setdiff(names(source), "kind")],
    list(kind = "document", document = list(format = ext, views = views)))
}

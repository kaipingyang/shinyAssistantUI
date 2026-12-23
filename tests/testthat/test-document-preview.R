# 0.5.9.9014: document preview (RTF / DOCX / DOC / PDF) in the Files tab.

bytes_text <- function(...) {
  text <- rawToChar(c(...))
  Encoding(text) <- "bytes"
  text
}
utf8 <- function(x) bytes_text(charToRaw(enc2utf8(x)))

test_that("raw UTF-8 in RTF becomes \\uN? escapes (signed 16-bit, surrogate pairs)", {
  input <- utf8("{\\rtf1\\ansi Age \u00b1 SD x\u00b2 \u2265 65 \u03b1 \u4e2d\u6587\\par}")
  out <- .document_rtf_utf8_escape(input)
  expect_identical(out, "{\\rtf1\\ansi Age \\u177? SD x\\u178? \\u8805? 65 \\u945? \\u20013?\\u25991?\\par}")
  # Above U+7FFF: negative; above U+FFFF: a surrogate pair.
  expect_identical(.document_rtf_utf8_escape(utf8("\uac00")), "\\u-21504?")
  expect_identical(.document_rtf_utf8_escape(utf8("\U0001F600")), "\\u-10179?\\u-8704?")
  # ASCII only: unchanged.
  expect_identical(.document_rtf_utf8_escape("{\\rtf1 plain}"), "{\\rtf1 plain}")
})

test_that("UTF-8 escaping leaves PNG \\pict hex, cp1252 bytes and \\bin data alone", {
  png_hex <- paste(format(as.raw(c(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a))), collapse = "")
  input <- utf8(paste0("{\\rtf1 {\\pict\\pngblip\\picw10\\pich10 ", png_hex, "}\u00b1}"))
  expect_identical(.document_rtf_utf8_escape(input),
                   paste0("{\\rtf1 {\\pict\\pngblip\\picw10\\pich10 ", png_hex, "}\\u177?}"))
  # A lone 0xB1 (cp1252 "±") is not valid UTF-8: the file is left as it is.
  cp1252 <- bytes_text(charToRaw("{\\rtf1 Age "), as.raw(0xb1), charToRaw(" SD}"))
  expect_identical(.document_rtf_utf8_escape(cp1252), cp1252)
  # \bin carries raw bytes: never rewritten.
  binary <- bytes_text(charToRaw("{\\rtf1 {\\pict\\bin4 "), as.raw(c(0xc2, 0xb1, 0x01, 0x02)), charToRaw("}}"))
  expect_identical(.document_rtf_utf8_escape(binary), binary)
  # \uc0 in the file: the escape sets its own fallback count.
  expect_identical(.document_rtf_utf8_escape(utf8("{\\rtf1\\uc0 \u00b1}")), "{\\rtf1\\uc0 {\\uc1\\u177?}}")
})

test_that("the team's RTF fix: \\page blocks become \\pagebb, \\margb gives room for the header", {
  page <- "{\\pard\\fs2\\par}\\page{\\pard\\fs2\\par}"
  sect <- "\\margt1800\\headery2160\\margb1440"
  text <- paste0("{\\rtf1", sect, " A", page, sect, " B", page, sect, " C}")
  fixed <- .document_rtf_fix(text)
  expect_identical(fixed$n_page, 2L)
  expect_identical(fixed$n_margb, 360L)
  expect_false(grepl(page, fixed$text, fixed = TRUE))
  expect_identical(lengths(regmatches(fixed$text, gregexpr("{\\fs2\\pagebb\\par}", fixed$text, fixed = TRUE))), 2L)
  expect_identical(lengths(regmatches(fixed$text, gregexpr("\\margb360", fixed$text, fixed = TRUE))), 3L)
  # margb - 1080 below 180 → 180.
  expect_identical(.document_rtf_fix("\\margt1800\\headery1800\\margb1000")$n_margb, 180L)
  # The header has its own room (\headery < \margt): no change.
  low <- .document_rtf_fix("\\margt1800\\headery720\\margb1440")
  expect_identical(low$n_margb, 0L)
  expect_match(low$text, "\\margb1440", fixed = TRUE)
  # Two different \margb values: no change.
  mixed <- .document_rtf_fix("\\margt1800\\headery2160\\margb1440 \\margt1800\\headery2160\\margb1000")
  expect_identical(mixed$n_margb, 0L)
  expect_identical(.document_rtf_fix("{\\rtf1 none}")$n_page, 0L)
})

test_that("expected pages count \\page and \\pagebb, not \\pagebreak-like words", {
  expect_identical(.document_rtf_expected_pages("{\\rtf1 a}"), 1L)
  expect_identical(.document_rtf_expected_pages("a\\page b\\page\nc{\\fs2\\pagebb\\par}d"), 4L)
  expect_identical(.document_rtf_expected_pages("\\pagex \\pagebbx \\pgwsxn12240"), 1L)
  # An escaped backslash is literal text.
  expect_identical(.document_rtf_expected_pages("a \\\\page b"), 1L)
})

test_that("converted HTML is sanitized: no scripts, frames, handlers or script URLs", {
  html <- paste0(
    "<html><head><script>alert(1)</script><meta http-equiv=\"refresh\" content=\"0;url=x\">",
    "<link rel=\"stylesheet\" href=\"http://example.invalid/a.css\"><style>p{color:red}</style></head>",
    "<body onload=\"x()\"><table><tr><td ONCLICK='y()'>cell</td></tr></table>",
    "<a href=\"javascript:alert(1)\">j</a><a href=' JaVaScript:evil'>k</a>",
    "<a href=\"data:text/html;base64,PHNjcmlwdD4=\">d</a><a href=\"https://example.invalid/\">ok</a>",
    "<iframe src=\"x\"></iframe><object data=\"x\"></object><embed src=\"x\">",
    "<img src=\"data:image/png;base64,iVBORw0KGgo=\" onerror=\"z()\"><SCRIPT type=x>bad()</SCRIPT></body></html>"
  )
  out <- .document_sanitize_html(html)
  expect_false(grepl("<script|alert\\(|bad\\(\\)", out, ignore.case = TRUE))
  expect_false(grepl("<iframe|<object|<embed|<link|http-equiv", out, ignore.case = TRUE))
  expect_false(grepl("\\son[a-z]+\\s*=", out, ignore.case = TRUE))
  expect_false(grepl("javascript:|data:text", out, ignore.case = TRUE))
  expect_match(out, "<table><tr><td>cell</td></tr></table>", fixed = TRUE)
  expect_match(out, "<style>p{color:red}</style>", fixed = TRUE)
  expect_match(out, "href=\"https://example.invalid/\"", fixed = TRUE)
  expect_match(out, "src=\"data:image/png;base64,iVBORw0KGgo=\"", fixed = TRUE)
})

test_that("the cache key follows path, size, mtime and converter; eviction keeps the newest", {
  root <- withr::local_tempdir()
  file <- file.path(root, "a.rtf")
  writeLines("{\\rtf1 a}", file)
  info <- file.info(file)
  key <- .document_cache_key(file, info$size, info$mtime, "lo-1")
  expect_match(key, "^[0-9a-f]{32}$")
  expect_identical(.document_cache_key(file, info$size, info$mtime, "lo-1"), key)
  expect_false(identical(.document_cache_key(file, info$size + 1, info$mtime, "lo-1"), key))
  expect_false(identical(.document_cache_key(file, info$size, info$mtime + 1, "lo-1"), key))
  expect_false(identical(.document_cache_key(file, info$size, info$mtime, "lo-2"), key))
  expect_false(identical(.document_cache_key(file.path(root, "b.rtf"), info$size, info$mtime, "lo-1"), key))

  cache <- file.path(root, "cache")
  make <- function(name, bytes, age) {
    dir <- file.path(cache, name)
    dir.create(dir, recursive = TRUE)
    writeBin(raw(bytes), file.path(dir, "document.pdf"))
    Sys.setFileTime(dir, Sys.time() - age)
    dir
  }
  make(strrep("1", 32), 400, 300)
  make(strrep("2", 32), 400, 200)
  make(strrep("3", 32), 400, 100)
  make(strrep("4", 32), 400, 1)
  dir.create(file.path(cache, "not-a-key"))
  # Over 1,200 bytes: the oldest go first; `keep` is never removed.
  removed <- .document_cache_evict(cache, max_bytes = 1200, max_entries = 10, keep = strrep("1", 32))
  expect_setequal(removed, strrep("2", 32))
  expect_setequal(list.files(cache), c(strrep(c("1", "3", "4"), 32), "not-a-key"))
  removed <- .document_cache_evict(cache, max_bytes = 1e6, max_entries = 2)
  expect_setequal(removed, strrep("1", 32))
  expect_true(dir.exists(file.path(cache, strrep("4", 32))))
})

test_that("the document store serves cache files only: token, key, name and method checked", {
  root <- withr::local_tempdir()
  key <- strrep("a", 32)
  dir.create(file.path(root, key))
  writeBin(charToRaw("%PDF-1.4"), file.path(root, key, "document.pdf"))
  writeBin(as.raw(1:4), file.path(root, key, "page-2.png"))
  writeLines("{}", file.path(root, key, "meta.json"))
  other <- strrep("b", 32)
  dir.create(file.path(root, other))
  writeBin(charToRaw("%PDF"), file.path(root, other, "document.pdf"))
  token <- strrep("f", 32)
  store <- .new_document_store(root, token = token)
  ask <- function(query, method = "GET") store$respond(list(REQUEST_METHOD = method, QUERY_STRING = query))
  q <- function(k = key, file = "document.pdf", t = token) sprintf("?w=&nonce=x&token=%s&key=%s&file=%s", t, k, file)
  expect_identical(ask(q())$status, 404L) # not granted to this session yet
  store$grant(key)
  pdf <- ask(q())
  expect_identical(pdf$status, 200L)
  expect_identical(pdf$content_type, "application/pdf")
  expect_identical(pdf$content, list(file = normalizePath(file.path(root, key, "document.pdf"), winslash = "/"),
                                     owned = FALSE))
  expect_identical(pdf$headers$`X-Content-Type-Options`, "nosniff")
  expect_match(pdf$headers$`Content-Disposition`, "^inline")
  expect_identical(ask(q(file = "page-2.png"))$content_type, "image/png")
  expect_identical(ask(q(), "HEAD")$status, 200L)
  expect_identical(ask(q(), "POST")$status, 405L)
  expect_identical(ask(q(t = strrep("e", 32)))$status, 403L)
  expect_identical(ask(sprintf("?key=%s&file=document.pdf", key))$status, 403L)
  expect_identical(ask(q(file = "meta.json"))$status, 404L)
  expect_identical(ask(q(file = "..%2Fx"))$status, 404L)
  expect_identical(ask(q(file = "page-9.png"))$status, 404L)
  expect_identical(ask(q(k = other))$status, 404L) # another session's conversion
  expect_identical(ask(q(k = "../etc"))$status, 404L)
  expect_identical(ask(paste0(q(), "&file=page-2.png"))$status, 404L) # repeated name
  store$close()
  expect_identical(ask(q())$status, 410L)
})

test_that("per-session document ids map only to paths the preview confirmed", {
  root <- withr::local_tempdir()
  file <- file.path(root, "t.rtf")
  writeLines("{\\rtf1 a}", file)
  writeLines("k", file.path(root, "id_rsa"))
  grants <- .new_document_grants(max_entries = 2L)
  id <- grants$grant(file)
  expect_match(id, "^[0-9a-f]{32}$")
  expect_identical(grants$path(id), normalizePath(file, winslash = "/"))
  expect_null(grants$grant(file.path(root, "id_rsa")))
  expect_null(grants$grant(file.path(root, "missing.rtf")))
  expect_null(grants$path("nope"))
  expect_null(grants$path(strrep("0", 32)))
  grants$grant(file); grants$grant(file)
  expect_null(grants$path(id)) # dropped past max_entries
})

test_that("the reader offers document views by format and tools", {
  root <- withr::local_tempdir()
  rtf <- file.path(root, "t.rtf")
  writeLines("{\\rtf1 hello\\par}", rtf)
  pdf <- file.path(root, "t.pdf")
  writeBin(c(charToRaw("%PDF-1.4\n"), as.raw(0)), pdf)
  docx <- file.path(root, "t.docx")
  writeBin(as.raw(c(0x50, 0x4b, 3, 4, 0)), docx)
  read <- function(path, tools) {
    testthat::local_mocked_bindings(.document_tools = function(...) tools)
    .file_preview_read(path, root, resolve = function(path, project) path, documents = TRUE)
  }
  all <- list(soffice = "/x/soffice", pdftools = TRUE, id = "t")
  r <- read(rtf, all)
  expect_identical(r$kind, "document")
  expect_identical(r$document$format, "rtf")
  expect_identical(r$document$views, c("pdf", "pages", "html", "source"))
  expect_match(r$content, "hello", fixed = TRUE)
  expect_identical(read(pdf, all)$document$views, c("pdf", "pages"))
  expect_identical(read(docx, all)$document$views, c("pdf", "pages", "html"))
  expect_identical(read(pdf, list(soffice = NULL, pdftools = FALSE, id = "t"))$document$views, "pdf")
  # No LibreOffice: RTF falls back to its source with a note; DOCX cannot be shown.
  none <- list(soffice = NULL, pdftools = TRUE, id = "t")
  r <- read(rtf, none)
  expect_identical(r$kind, "text")
  expect_match(r$note, "LibreOffice", fixed = TRUE)
  d <- read(docx, none)
  expect_identical(d$kind, "binary")
  expect_match(d$note, "LibreOffice", fixed = TRUE)
  # Without `documents` the reader behaves as before.
  expect_identical(.file_preview_read(pdf, root, resolve = function(path, project) path)$kind, "binary")
  # Over the size limit: Source only.
  testthat::local_mocked_bindings(.document_max_bytes = function() 4)
  r <- read(rtf, all)
  expect_identical(r$kind, "text")
  expect_match(r$note, "too large", fixed = TRUE)
  expect_identical(read(pdf, all)$kind, "too_large")
})

fake_runner <- function() {
  calls <- list()
  run <- function(fn, args = list(), on_done, timeout = 300, ...) {
    entry <- new.env()
    entry$fn <- fn; entry$args <- args; entry$on_done <- on_done; entry$timeout <- timeout
    entry$cancelled <- FALSE
    calls[[length(calls) + 1L]] <<- entry
    function() entry$cancelled <- TRUE
  }
  list(run = run, calls = function() calls)
}

test_that("the converter runs one job at a time, shares equal jobs and supersedes per owner", {
  root <- withr::local_tempdir()
  cache <- file.path(root, "cache")
  files <- vapply(c("a", "b", "c"), function(n) {
    f <- file.path(root, paste0(n, ".rtf")); writeLines(n, f); normalizePath(f)
  }, character(1L))
  runner <- fake_runner()
  conv <- .new_document_converter(cache, run = runner$run,
                                  tools = function() list(soffice = "/x/soffice", pdftools = TRUE, id = "t"))
  got <- list()
  done <- function(tag) function(result) got[[tag]] <<- result
  conv$submit(files[["a"]], "rtf", "pdf", owner = "s1", on_done = done("a1"))
  conv$submit(files[["a"]], "rtf", "pdf", owner = "s2", on_done = done("a2"))
  conv$submit(files[["b"]], "rtf", "pdf", owner = "s2", on_done = done("b2"))
  expect_length(runner$calls(), 1L) # one at a time
  expect_identical(runner$calls()[[1]]$fn, ".document_worker_job")
  expect_identical(runner$calls()[[1]]$args$task, "pdf")
  expect_identical(conv$queued(), 1L)
  # s2 asks for c: its queued b is superseded; its share of the running a is dropped.
  conv$submit(files[["c"]], "rtf", "pdf", owner = "s2", on_done = done("c2"))
  expect_identical(got$b2$error, "superseded")
  expect_identical(got$a2$error, "superseded")
  expect_null(got$a1)
  expect_identical(conv$queued(), 1L)
  first <- runner$calls()[[1]]
  first$on_done(list(ok = TRUE, value = list(ok = TRUE, pages = 3L)))
  expect_true(isTRUE(got$a1$ok))
  expect_identical(got$a1$pages, 3L)
  expect_match(got$a1$key, "^[0-9a-f]{32}$")
  expect_length(runner$calls(), 2L) # the queue moves on
  second <- runner$calls()[[2]]
  expect_identical(second$args$src, files[["c"]])
  second$on_done(list(ok = FALSE, error = "timed out", timeout = TRUE))
  expect_identical(got$c2$error, "timeout")
  # A running job whose only waiter is superseded is cancelled.
  conv$submit(files[["a"]], "rtf", "html", owner = "s3", on_done = done("h3"))
  conv$submit(files[["b"]], "rtf", "html", owner = "s3", on_done = done("h3b"))
  expect_true(runner$calls()[[3]]$cancelled)
  expect_identical(got$h3$error, "superseded")
  expect_length(runner$calls(), 4L)
  conv$drop_owner("s3")
  expect_true(runner$calls()[[4]]$cancelled)
  expect_identical(conv$queued(), 0L)
})

test_that("a cached result answers at once without a worker", {
  root <- withr::local_tempdir()
  cache <- file.path(root, "cache")
  file <- normalizePath({f <- file.path(root, "a.pdf"); writeBin(charToRaw("%PDF"), f); f})
  runner <- fake_runner()
  tools <- function() list(soffice = NULL, pdftools = TRUE, id = "t")
  conv <- .new_document_converter(cache, run = runner$run, tools = tools)
  info <- file.info(file)
  key <- .document_cache_key(file, info$size, info$mtime, "t")
  dir.create(file.path(cache, key), recursive = TRUE)
  writeBin(charToRaw("%PDF"), file.path(cache, key, "document.pdf"))
  jsonlite::write_json(list(pages = 2L), file.path(cache, key, "meta.json"), auto_unbox = TRUE)
  got <- NULL
  conv$submit(file, "pdf", "pdf", owner = "s", on_done = function(r) got <<- r)
  expect_length(runner$calls(), 0L)
  expect_true(got$ok)
  expect_identical(got$pages, 2L)
  expect_identical(got$file, "document.pdf")
  # A page not rendered yet needs the worker.
  conv$submit(file, "pdf", "page", page = 2L, owner = "s", on_done = function(r) got <<- r)
  expect_length(runner$calls(), 1L)
  expect_identical(runner$calls()[[1]]$args$page, 2L)
})

test_that("the worker converts a real RTF with LibreOffice (escape + fix, pages, PNG, HTML)", {
  skip_on_cran()
  tools <- .document_tools()
  skip_if(is.null(tools$soffice), "LibreOffice not installed")
  skip_if_not(isTRUE(tools$pdftools), "pdftools not installed")
  root <- withr::local_tempdir()
  rtf <- file.path(root, "t.rtf")
  writeBin(charToRaw(enc2utf8(paste0(
    "{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Arial;}}\\f0\\fs24 Age \u00b1 SD \u2265 65\\par",
    "\\trowd\\cellx2000\\cellx4000 A\\cell B\\cell\\row\\pard First\\par\\page Second\\par}"
  ))), rtf)
  out <- file.path(root, "cache", strrep("c", 32))
  args <- list(src = rtf, format = "rtf", task = "pdf", page = NULL, out_dir = out,
               soffice = tools$soffice, profile = file.path(root, "profile"),
               cache_root = file.path(root, "cache"))
  res <- do.call(.document_worker_job, args)
  expect_true(res$ok)
  expect_identical(res$pages, 2L)
  expect_identical(res$expectedPages, 2L)
  text <- pdftools::pdf_text(file.path(out, "document.pdf"))
  expect_match(text[[1]], "Age \u00b1 SD \u2265 65", fixed = TRUE)
  args$task <- "page"; args$page <- 2L
  res <- do.call(.document_worker_job, args)
  expect_true(res$ok)
  expect_true(file.size(file.path(out, "page-2.png")) > 100)
  args$task <- "html"; args$page <- NULL
  res <- do.call(.document_worker_job, args)
  expect_true(res$ok)
  html <- readChar(file.path(out, "document.html"), file.size(file.path(out, "document.html")), useBytes = TRUE)
  expect_match(html, "<table", fixed = TRUE)
})

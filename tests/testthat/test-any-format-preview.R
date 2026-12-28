# 0.5.9.9021: any confirmed file previews; text vs binary from content; SAS datasets.

local_project <- function(env = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = env)
  normalizePath(dir, winslash = "/", mustWork = TRUE)
}

test_that("sniffing: UTF-8 text, NUL bytes, invalid bytes, empty", {
  sniff <- shinyAssistantUI:::.file_sniff_bytes
  kind <- shinyAssistantUI:::.file_sniff_kind
  expect_identical(kind(charToRaw("plain ascii\n")), "text")
  expect_null(sniff(charToRaw(enc2utf8("caf\u00e9 \u5e74\u9f84\n")))$encoding)
  expect_identical(kind(raw()), "text")
  expect_identical(kind(as.raw(c(0x61, 0x00, 0x62))), "binary")
  # 0.5.9.9022: invalid UTF-8 without NUL is text in a guessed encoding.
  latin <- sniff(as.raw(c(0x41, 0xe9, 0x42)))
  expect_identical(latin$kind, "text")
  expect_identical(latin$encoding, "latin1")
  # A UTF-8 character cut by the byte limit stays UTF-8 only when the file goes on.
  cut <- charToRaw(enc2utf8("ab\u5e74"))[1:4]
  expect_null(sniff(cut, cut = TRUE)$encoding)
  expect_false(is.null(sniff(cut, cut = FALSE)$encoding))
  # BOMs.
  expect_identical(sniff(as.raw(c(0xff, 0xfe, 0x41, 0x00)))[c("kind", "encoding", "skip")],
                   list(kind = "text", encoding = "UTF-16LE", skip = 2L))
  expect_identical(sniff(as.raw(c(0xfe, 0xff, 0x00, 0x41)))$encoding, "UTF-16BE")
  bom8 <- sniff(c(as.raw(c(0xef, 0xbb, 0xbf)), charToRaw("x")))
  expect_null(bom8$encoding)
  expect_identical(bom8$skip, 3L)
  expect_identical(kind(c(as.raw(c(0xef, 0xbb, 0xbf)), as.raw(0))), "binary")
})

gbk_bytes <- function(text) iconv(enc2utf8(text), "UTF-8", "GBK", toRaw = TRUE)[[1L]]
gbk_log <- paste(rep("\u4e0d\u826f\u4e8b\u4ef6\u6c47\u603b\u8868 \u53d7\u8bd5\u8005 \u5e74\u9f84 \u6cbb\u7597\u7ec4 \u5b89\u6170\u5242", 3),
                 collapse = "\n")

test_that("legacy encodings are guessed: stringi first, then native, then latin1", {
  skip_if_not_installed("stringi")
  expect_identical(shinyAssistantUI:::.file_sniff_bytes(gbk_bytes(gbk_log))$encoding, "GB18030")
  # A low-confidence guess falls back to latin1 in a UTF-8 session.
  low <- iconv("Caf\u00e9 r\u00e9sum\u00e9", "UTF-8", "latin1", toRaw = TRUE)[[1L]]
  if (isTRUE(l10n_info()[["UTF-8"]])) expect_identical(shinyAssistantUI:::.file_sniff_bytes(low)$encoding, "latin1")
})

test_that("GBK .log, latin1 .lst and UTF-16LE preview as decoded text with the encoding", {
  project <- local_project()
  writeBin(gbk_bytes(paste0(gbk_log, "\n")), file.path(project, "run.log"))
  writeBin(iconv("Caf\u00e9 table \u00b1 SD\n", "UTF-8", "latin1", toRaw = TRUE)[[1L]], file.path(project, "t_ae.lst"))
  writeBin(c(as.raw(c(0xff, 0xfe)), iconv("Hello \u4e16\u754c\nline 2\n", "UTF-8", "UTF-16LE", toRaw = TRUE)[[1L]]),
           file.path(project, "notes.txt"))
  writeLines("plain utf8 \u00e9", file.path(project, "plain.log"), useBytes = TRUE)
  writeBin(c(charToRaw("abc"), as.raw(0), charToRaw("def")), file.path(project, "nul.lst"))
  if (requireNamespace("stringi", quietly = TRUE)) {
    gbk <- shinyAssistantUI:::.file_preview_read("run.log", project)
    expect_identical(gbk$kind, "text")
    expect_identical(gbk$encoding, "GB18030")
    expect_identical(gbk$content, paste0(enc2utf8(gbk_log), "\n"))
  }
  lst <- shinyAssistantUI:::.file_preview_read("t_ae.lst", project)
  expect_identical(lst$kind, "text")
  expect_identical(lst$encoding, "latin1")
  expect_identical(lst$content, enc2utf8("Caf\u00e9 table \u00b1 SD\n"))
  u16 <- shinyAssistantUI:::.file_preview_read("notes.txt", project)
  expect_identical(u16$kind, "text")
  expect_identical(u16$encoding, "UTF-16LE")
  expect_identical(u16$content, enc2utf8("Hello \u4e16\u754c\nline 2\n"))
  plain <- shinyAssistantUI:::.file_preview_read("plain.log", project)
  expect_null(plain$encoding)
  expect_identical(plain$content, enc2utf8("plain utf8 \u00e9\n"))
  expect_identical(shinyAssistantUI:::.file_preview_read("nul.lst", project)$kind, "binary")
  # A latin1 CSV shows decoded source, not the UTF-8 grid.
  writeBin(iconv("a,b\n\u00e9,1\n", "UTF-8", "latin1", toRaw = TRUE)[[1L]], file.path(project, "x.csv"))
  csv <- shinyAssistantUI:::.file_preview_read("x.csv", project)
  expect_identical(csv$encoding, "latin1")
  expect_null(csv$table)
  expect_identical(csv$content, enc2utf8("a,b\n\u00e9,1\n"))
})

test_that("the sniff reads at most 8 KB and handles files of any extension", {
  project <- local_project()
  text <- file.path(project, "t_ae.lst")
  writeLines(rep("Adverse events table line", 2000), text)  # > 8 KB
  expect_identical(shinyAssistantUI:::.file_sniff(text, file.size(text))$kind, "text")
  bin <- file.path(project, "blob")
  writeBin(c(charToRaw(strrep("a", 9000)), as.raw(0)), bin)  # NUL past 8 KB
  expect_identical(shinyAssistantUI:::.file_sniff(bin, file.size(bin))$kind, "text")
  writeBin(c(as.raw(0), charToRaw("a")), bin)
  expect_identical(shinyAssistantUI:::.file_sniff(bin, file.size(bin))$kind, "binary")
})

test_that(".lst, .log and extensionless files preview as text; binary as binary", {
  project <- local_project()
  dir.create(file.path(project, "out"))
  writeLines(c("Table 14.3.1", "AE  n  %"), file.path(project, "out", "t_ae.lst"))
  writeLines("NOTE: done", file.path(project, "run.log"))
  writeLines("read me", file.path(project, "README"))
  writeBin(as.raw(c(0x01, 0x02, 0x00, 0xff)), file.path(project, "out", "image.dat"))
  file.create(file.path(project, "empty.out"))
  for (name in c("out/t_ae.lst", "run.log", "README")) {
    out <- shinyAssistantUI:::.file_preview_read(name, project)
    expect_true(out$ok, info = name)
    expect_identical(out$kind, "text", info = name)
  }
  expect_identical(shinyAssistantUI:::.file_preview_read("out/t_ae.lst", project)$content,
                   "Table 14.3.1\nAE  n  %\n")
  expect_identical(shinyAssistantUI:::.file_preview_read("out/image.dat", project)$kind, "binary")
  empty <- shinyAssistantUI:::.file_preview_read("empty.out", project)
  expect_identical(empty$kind, "text")
  expect_identical(empty$content, "")
})

test_that("references of any extension (or none) are confirmed by R", {
  project <- local_project()
  dir.create(file.path(project, "out"))
  writeLines("x", file.path(project, "out", "t_ae.lst"))
  writeLines("x", file.path(project, "out", "RUNME"))
  resolve <- shinyAssistantUI:::.addin_resolve_reference
  expect_identical(resolve("out/t_ae.lst", project), file.path(project, "out", "t_ae.lst"))
  expect_identical(resolve("out/RUNME", project), file.path(project, "out", "RUNME"))
  expect_identical(resolve(file.path(project, "out", "RUNME"), project), file.path(project, "out", "RUNME"))
  expect_null(resolve("out/missing.lst", project))
  expect_null(resolve("../outside.lst", project))
})

test_that("SAS datasets answer kind dataset when haven is usable, else binary with a note", {
  project <- local_project()
  writeBin(as.raw(0:9), file.path(project, "adsl.xpt"))
  base <- list(ok = TRUE, path = "adsl.xpt")
  ok <- shinyAssistantUI:::.dataset_preview_read(base, "xpt", status = list(ok = TRUE))
  expect_identical(ok$kind, "dataset")
  expect_identical(ok$dataset$format, "xpt")
  missing <- shinyAssistantUI:::.dataset_preview_read(base, "xpt",
                                                      status = list(ok = FALSE, reason = "haven is not installed."))
  expect_identical(missing$kind, "binary")
  expect_match(missing$note, "haven is not installed", fixed = TRUE)
  # Through the reader: never reads the file on the main loop.
  local_mocked_bindings(.dataset_haven_status = function() list(ok = FALSE, reason = "haven 2.5.0 is installed; the table needs 2.6.1 or later."),
                        .package = "shinyAssistantUI")
  out <- shinyAssistantUI:::.file_preview_read("adsl.xpt", project, datasets = TRUE)
  expect_identical(out$kind, "binary")
  expect_match(out$note, "2.6.1", fixed = TRUE)
  # Without `datasets` an .xpt is sniffed like any file.
  expect_identical(shinyAssistantUI:::.file_preview_read("adsl.xpt", project)$kind, "binary")
})

test_that("haven status reports missing or old haven", {
  status <- shinyAssistantUI:::.dataset_haven_status()
  expect_true(is.logical(status$ok))
  if (!isTRUE(status$ok)) expect_true(nzchar(status$reason))
})

test_that("the dataset worker reads xpt with labels, formats, types and dates", {
  skip_if_not_installed("haven", "2.6.1")
  path <- withr::local_tempfile(fileext = ".xpt")
  data <- data.frame(USUBJID = c("S-001", "S-002", "S-003"), AGE = c(34, NA, 61.5),
                     TRTSDT = as.Date(c("2024-01-02", NA, "2024-03-04")), stringsAsFactors = FALSE)
  attr(data$USUBJID, "label") <- "Unique Subject Identifier"
  attr(data$AGE, "label") <- "Age"
  attr(data$TRTSDT, "label") <- "Date of First Exposure"
  attr(data$TRTSDT, "format.sas") <- "DATE9."
  haven::write_xpt(data, path)
  out <- shinyAssistantUI:::.dataset_worker_read(path, "xpt", n_max = 2L)
  expect_true(out$ok)
  expect_identical(out$rows, 2L)
  expect_identical(out$maxRows, 2L)
  expect_identical(out$totalColumns, 3L)
  expect_identical(vapply(out$columns, `[[`, "", "name"), c("USUBJID", "AGE", "TRTSDT"))
  expect_identical(out$columns[[1L]]$label, "Unique Subject Identifier")
  expect_identical(out$columns[[1L]]$type, "character")
  expect_identical(out$columns[[2L]]$type, "numeric")
  expect_identical(out$columns[[3L]]$type, "date")
  expect_identical(out$columns[[3L]]$format, "DATE9.")
  expect_identical(out$values[[1L]], c("S-001", "S-002"))
  expect_identical(out$values[[2L]], c("34", NA))
  expect_identical(out$values[[3L]], c("2024-01-02", NA))
})

test_that("the dataset worker reads haven's bundled sas7bdat and reports read errors", {
  skip_if_not_installed("haven", "2.6.1")
  path <- system.file("examples", "iris.sas7bdat", package = "haven")
  skip_if(!nzchar(path))
  out <- shinyAssistantUI:::.dataset_worker_read(path, "sas7bdat")
  expect_true(out$ok)
  expect_identical(out$rows, 150L)
  expect_identical(out$columns[[1L]]$name, "Sepal_Length")
  expect_identical(out$columns[[1L]]$format, "BEST12.")
  expect_identical(out$columns[[5L]]$type, "character")
  expect_identical(out$values[[5L]][[1L]], "setosa")
  bad <- withr::local_tempfile(fileext = ".sas7bdat")
  writeBin(as.raw(1:64), bad)
  failed <- shinyAssistantUI:::.dataset_worker_read(bad, "sas7bdat")
  expect_false(failed$ok)
  expect_identical(failed$error, "read_failed")
})

test_that("cell text keeps times, datetimes and NA", {
  text <- shinyAssistantUI:::.dataset_column_text
  expect_identical(text(as.POSIXct("2024-01-02 03:04:05", tz = "UTC")), "2024-01-02 03:04:05")
  expect_identical(text(structure(3725, class = c("hms", "difftime"), units = "secs")), "01:02:05")
  expect_identical(text(c(TRUE, NA)), c("TRUE", NA))
})

test_that("the reader queue runs one read, replaces the same owner's older read, cancels on close", {
  runs <- list()
  cancelled <- character()
  run <- function(fn, args, on_done, timeout) {
    id <- args$path
    runs[[id]] <<- on_done
    function() cancelled <<- c(cancelled, id)
  }
  reader <- shinyAssistantUI:::.new_dataset_reader(run = run, timeout = function() 5)
  replies <- list()
  reply <- function(tag) function(value) replies[[tag]] <<- value
  reader$submit("a.xpt", "xpt", owner = "p1", on_done = reply("a"))
  reader$submit("b.xpt", "xpt", owner = "p2", on_done = reply("b"))
  expect_true(reader$running())
  expect_identical(reader$queued(), 1L)
  # p1 asks again: its running read is killed and answered "superseded".
  reader$submit("c.xpt", "xpt", owner = "p1", on_done = reply("c"))
  expect_identical(replies$a$error, "superseded")
  expect_true("a.xpt" %in% cancelled)
  runs[["b.xpt"]](list(ok = TRUE, value = list(ok = TRUE, rows = 1L)))
  expect_identical(replies$b$rows, 1L)
  expect_true(reader$running())
  reader$drop_owner("p1")
  expect_identical(replies$c$error, "closed")
  expect_false(reader$running())
  # A late answer of a cancelled read is ignored.
  runs[["a.xpt"]](list(ok = TRUE, value = list(ok = TRUE, rows = 9L)))
  expect_identical(replies$a$error, "superseded")
})

test_that("the session binding answers dataset-view rows through grants", {
  project <- local_project()
  file <- file.path(project, "adae.xpt")
  writeBin(as.raw(1:10), file)
  reader <- list(submit = function(path, format, owner, on_done) {
    on_done(list(ok = TRUE, columns = list(list(name = "X", type = "numeric")), values = list("1"),
                 rows = 1L, totalColumns = 1L, maxRows = 200L))
  }, drop_owner = function(owner) NULL)
  binding <- shinyAssistantUI:::.dataset_binding(list(token = "tok"), reader = reader)
  attached <- shinyAssistantUI:::.dataset_preview_attach(
    list(ok = TRUE, kind = "dataset", resolvedPath = file, dataset = list(format = "xpt")), binding)
  expect_true(is.character(attached$dataset$id))
  got <- NULL
  binding$read(attached$dataset$id, function(value) got <<- value)
  expect_identical(got$kind, "dataset-view")
  expect_s3_class(got$values[[1L]], "AsIs")
  expect_identical(jsonlite::toJSON(got$values, auto_unbox = TRUE), jsonlite::toJSON(list(list("1")), auto_unbox = TRUE))
  binding$read("nope", function(value) got <<- value)
  expect_identical(got$error, "not_found")
  # No binding: the reply falls back to binary.
  plain <- shinyAssistantUI:::.dataset_preview_attach(
    list(ok = TRUE, kind = "dataset", resolvedPath = file, dataset = list(format = "xpt")), NULL)
  expect_identical(plain$kind, "binary")
  expect_null(plain$dataset)
})

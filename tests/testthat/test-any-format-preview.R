# 0.5.9.9021: any confirmed file previews; text vs binary from content; SAS datasets.

local_project <- function(env = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = env)
  normalizePath(dir, winslash = "/", mustWork = TRUE)
}

test_that("sniffing: UTF-8 text, NUL bytes, invalid bytes, empty", {
  kind <- shinyAssistantUI:::.file_sniff_kind
  expect_identical(kind(charToRaw("plain ascii\n")), "text")
  expect_identical(kind(charToRaw(enc2utf8("caf\u00e9 \u5e74\u9f84\n"))), "text")
  expect_identical(kind(raw()), "text")
  expect_identical(kind(as.raw(c(0x61, 0x00, 0x62))), "binary")
  expect_identical(kind(as.raw(c(0x61, 0xff, 0xfe, 0x62))), "binary")
  expect_identical(kind(as.raw(c(0x41, 0xe9, 0x42))), "binary")  # latin-1 byte
  # A UTF-8 character cut by the byte limit counts as text only when the file goes on.
  cut <- charToRaw(enc2utf8("ab\u5e74"))[1:4]
  expect_identical(kind(cut, cut = TRUE), "text")
  expect_identical(kind(cut, cut = FALSE), "binary")
})

test_that("the sniff reads at most 8 KB and handles files of any extension", {
  project <- local_project()
  text <- file.path(project, "t_ae.lst")
  writeLines(rep("Adverse events table line", 2000), text)  # > 8 KB
  expect_identical(shinyAssistantUI:::.file_sniff(text, file.size(text)), "text")
  bin <- file.path(project, "blob")
  writeBin(c(charToRaw(strrep("a", 9000)), as.raw(0)), bin)  # NUL past 8 KB
  expect_identical(shinyAssistantUI:::.file_sniff(bin, file.size(bin)), "text")
  writeBin(c(as.raw(0), charToRaw("a")), bin)
  expect_identical(shinyAssistantUI:::.file_sniff(bin, file.size(bin)), "binary")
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

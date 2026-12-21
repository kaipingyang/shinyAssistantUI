# 0.5.8.9030: the Files tab renders HTML, Markdown, images and CSV/TSV; each type's
# read limit is applied here in R, never left to the page.

local_project <- function(env = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = env)
  normalizePath(dir, winslash = "/", mustWork = TRUE)
}
read_preview <- function(...) shinyAssistantUI:::.file_preview_read(...)

test_that("HTML and Markdown come back whole with a render hint", {
  project <- local_project()
  html <- paste0("<html><body>", strrep("<p>row</p>", 20000L), "</body></html>")
  writeLines(html, file.path(project, "report.html"))
  out <- read_preview("report.html", project)
  expect_true(out$ok)
  expect_identical(out$kind, "text")
  expect_identical(out$render, "html")
  expect_identical(out$content, paste0(html, "\n"))
  expect_false(isTRUE(out$truncated))
  expect_null(out$large)
  writeLines(c("# Title", "", "text"), file.path(project, "README.md"))
  md <- read_preview("README.md", project)
  expect_identical(md$render, "markdown")
  expect_identical(md$content, "# Title\n\ntext\n")
  writeLines("x", file.path(project, "page.HTM"))
  expect_identical(read_preview("page.HTM", project)$render, "html")
  writeLines("x <- 1", file.path(project, "app.R"))
  expect_null(read_preview("app.R", project)$render)
})

test_that("HTML is not line-capped like source (a rendered page must be whole)", {
  project <- local_project()
  writeLines(sprintf("<p>%d</p>", 1:8000), file.path(project, "long.html"))
  out <- read_preview("long.html", project, max_lines = 100L)
  expect_identical(out$render, "html")
  expect_identical(out$lines, 8000L)
  expect_false(isTRUE(out$truncated))
})

test_that("files over the render limit are not rendered; the head is shown as source", {
  project <- local_project()
  lines <- sprintf("<p>line %d</p>", 1:400)
  writeLines(lines, file.path(project, "big.html"))
  size <- file.size(file.path(project, "big.html"))
  out <- read_preview("big.html", project, max_render_bytes = 1000L, max_bytes = 600L)
  expect_true(out$ok)
  expect_identical(out$kind, "text")
  expect_null(out$render)
  expect_true(out$large)
  expect_true(out$truncated)
  expect_lte(nchar(out$content, type = "bytes"), 600L)
  expect_identical(out$totalLines, 400L)
  expect_identical(out$bytes, as.numeric(size))
  writeLines(sprintf("%d", 1:400), file.path(project, "big.txt"))
  txt <- read_preview("big.txt", project, max_render_bytes = 1000L, max_bytes = 600L)
  expect_true(txt$large)
  expect_identical(txt$totalLines, 400L)
})

test_that("the total line count is skipped when the file is too big to count cheaply", {
  project <- local_project()
  writeLines(sprintf("%d", 1:400), file.path(project, "big.txt"))
  out <- read_preview("big.txt", project, max_render_bytes = 100L, max_bytes = 100L, max_count_bytes = 500L)
  expect_true(out$large)
  expect_null(out$totalLines)
})

test_that("count_lines counts a missing final newline", {
  path <- withr::local_tempfile()
  writeBin(charToRaw("a\nb\nc"), path)
  expect_identical(shinyAssistantUI:::.file_preview_count_lines(path, 5, chunk = 2L), 3L)
  writeBin(charToRaw("a\nb\n"), path)
  expect_identical(shinyAssistantUI:::.file_preview_count_lines(path, 4), 2L)
  expect_null(shinyAssistantUI:::.file_preview_count_lines(path, 4, max_bytes = 3))
})

test_that("CSV comes back as a table: header, the first 100 rows, cheap total, a cursor", {
  project <- local_project()
  rows <- sprintf('S%04d,"a, b",%d', 1:2500, 1:2500)
  writeLines(c("USUBJID,LABEL,N", rows), file.path(project, "diff.csv"))
  out <- read_preview("diff.csv", project)
  expect_true(out$ok)
  expect_identical(out$render, "csv")
  expect_identical(out$table$columns, c("USUBJID", "LABEL", "N"))
  expect_identical(nrow(out$table$rows), 100L)
  expect_identical(out$table$rows[1, ], c("S0001", "a, b", "1"))
  expect_identical(out$table$shown, 100L)
  expect_identical(out$table$totalRows, 2500L)
  # The cursor is the byte offset just after row 100.
  head <- paste0(paste(c("USUBJID,LABEL,N", rows[1:100]), collapse = "\n"), "\n")
  expect_identical(out$table$nextCursor, as.numeric(nchar(head, type = "bytes")))
  # Source view still gets the text head.
  expect_match(out$content, "^USUBJID,LABEL,N\n")
})

test_that("pages follow the cursor to the end of the file, 100 rows each", {
  project <- local_project()
  writeLines(c("a,b", sprintf("%d,%d", 1:250, 1:250)), file.path(project, "x.csv"))
  first <- read_preview("x.csv", project)
  p2 <- read_preview("x.csv", project, cursor = first$table$nextCursor)
  expect_true(p2$ok)
  expect_identical(p2$kind, "page")
  expect_identical(p2$table$cursor, first$table$nextCursor)
  expect_identical(p2$table$shown, 100L)
  expect_identical(p2$table$rows[1, ], c("101", "101"))
  expect_null(p2$table$columns)
  p3 <- read_preview("x.csv", project, cursor = p2$table$nextCursor)
  expect_identical(p3$table$shown, 50L)
  expect_identical(p3$table$rows[50, ], c("250", "250"))
  expect_null(p3$table$nextCursor)
})

test_that("a quoted field with newlines is never split across pages", {
  project <- local_project()
  rows <- sprintf('%d,"line one\nline two, %d"', 1:30, 1:30)
  writeLines(c("id,note", rows), file.path(project, "q.csv"))
  first <- read_preview("q.csv", project, max_csv_rows = 7L)
  expect_identical(first$table$rows[7, ], c("7", "line one\nline two, 7"))
  seen <- first$table$rows
  cursor <- first$table$nextCursor
  while (!is.null(cursor)) {
    page <- read_preview("q.csv", project, cursor = cursor, max_csv_rows = 7L)
    seen <- rbind(seen, page$table$rows)
    cursor <- page$table$nextCursor
  }
  expect_identical(seen[, 1], as.character(1:30))
  expect_identical(seen[30, 2], "line one\nline two, 30")
})

test_that("a record cut by the batch byte limit moves the cursor back to its start", {
  project <- local_project()
  long <- strrep("x", 300L)
  writeLines(c("id,note", sprintf('%d,"%s\n%s"', 1:20, long, long)), file.path(project, "cut.csv"))
  # Each record is ~606 bytes; a 2000-byte batch holds the header and 3 whole rows.
  first <- read_preview("cut.csv", project, max_csv_batch_bytes = 2000L)
  expect_identical(first$table$shown, 3L)
  page <- read_preview("cut.csv", project, cursor = first$table$nextCursor, max_csv_batch_bytes = 2000L)
  expect_identical(page$table$rows[, 1], c("4", "5", "6"))
  expect_identical(page$table$rows[1, 2], paste0(long, "\n", long))
  # A single record bigger than the batch limit ends the paging with `tooLong`.
  tiny <- read_preview("cut.csv", project, cursor = first$table$nextCursor, max_csv_batch_bytes = 100L)
  expect_identical(tiny$table$shown, 0L)
  expect_true(tiny$table$tooLong)
  expect_null(tiny$table$nextCursor)
})

test_that("a short CSV reports its exact row count; TSV uses tabs and pages too", {
  project <- local_project()
  writeLines(c("a\tb", "1\t2", "3\t4"), file.path(project, "x.tsv"))
  out <- read_preview("x.tsv", project)
  expect_identical(out$render, "csv")
  expect_identical(out$table$columns, c("a", "b"))
  expect_identical(out$table$totalRows, 2L)
  expect_identical(out$table$rows[2, ], c("3", "4"))
  expect_null(out$table$nextCursor)
  writeLines(c("a\tb", sprintf("%d\tv, %d", 1:150, 1:150)), file.path(project, "y.tsv"))
  first <- read_preview("y.tsv", project)
  page <- read_preview("y.tsv", project, cursor = first$table$nextCursor)
  expect_identical(page$table$rows[1, ], c("101", "v, 101"))
  expect_identical(page$table$shown, 50L)
})

test_that("CSV total rows are left out when counting would be expensive", {
  project <- local_project()
  writeLines(c("a,b", sprintf("%d,%d", 1:300, 1:300)), file.path(project, "x.csv"))
  out <- read_preview("x.csv", project, max_csv_rows = 10L, max_count_bytes = 100L)
  expect_identical(out$table$shown, 10L)
  expect_null(out$table$totalRows)
})

test_that("a large CSV pages past the old 2 MB head, reading at most 1 MB per batch", {
  project <- local_project()
  path <- file.path(project, "big.csv")
  rows <- sprintf("%07d,%s", 1:60000, strrep("v", 40L))
  writeLines(c("id,value", rows), path)
  expect_gt(file.size(path), 2 * 1024^2)
  # Seek to a record start beyond 2 MB.
  offset <- nchar("id,value\n", type = "bytes") + 55000 * nchar(paste0(rows[[1]], "\n"), type = "bytes")
  expect_gt(offset, 2 * 1024^2)
  started <- proc.time()[["elapsed"]]
  page <- read_preview("big.csv", project, cursor = offset)
  elapsed <- proc.time()[["elapsed"]] - started
  expect_identical(page$table$rows[1, 1], "0055001")
  expect_identical(page$table$shown, 100L)
  expect_lt(elapsed, 1)
  first <- read_preview("big.csv", project, max_count_bytes = 1024L)
  expect_null(first$table$totalRows)
  expect_identical(first$table$shown, 100L)
})

test_that("a cursor that does not start a record, or a cursor on a non-CSV file, is refused", {
  project <- local_project()
  writeLines(c("a,b", "1,2", "3,4"), file.path(project, "x.csv"))
  writeLines("x <- 1", file.path(project, "app.R"))
  for (bad in list(5, 0, -1, 1e9, 4.5, NA_real_, "4")) {
    expect_identical(read_preview("x.csv", project, cursor = bad)$error, "invalid_cursor", info = format(bad))
  }
  expect_identical(read_preview("x.csv", project, cursor = 4)$table$rows[1, ], c("1", "2"))
  expect_identical(read_preview("app.R", project, cursor = 7)$error, "invalid_cursor")
})

test_that("ragged CSV rows are padded to the widest row, never wrapped", {
  project <- local_project()
  writeLines(c("a,b", "1,2", "3,4", "5,6", "7,8", "9,10", "11,12,13"), file.path(project, "r.csv"))
  out <- read_preview("r.csv", project)
  expect_identical(length(out$table$columns), 3L)
  expect_identical(nrow(out$table$rows), 6L)
  expect_identical(out$table$rows[6, ], c("11", "12", "13"))
})

test_that("images, including SVG, come back as data URIs within the image cap", {
  project <- local_project()
  svg <- '<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4"><script>alert(1)</script></svg>'
  writeLines(svg, file.path(project, "plot.svg"))
  out <- read_preview("plot.svg", project)
  expect_identical(out$kind, "image")
  expect_match(out$dataUri, "^data:image/svg\\+xml;base64,")
  expect_null(out$content)
  for (ext in c("gif", "webp", "jpg")) {
    writeBin(as.raw(1:10), file.path(project, paste0("p.", ext)))
    expect_identical(read_preview(paste0("p.", ext), project)$kind, "image", info = ext)
  }
  expect_identical(read_preview("plot.svg", project, max_image_bytes = 10L)$kind, "too_large")
})

test_that("sensitive files are refused before any type-specific read", {
  project <- local_project()
  writeLines("a,b", file.path(project, "secrets.json"))
  writeLines("<p>x</p>", file.path(project, "server.key"))
  expect_identical(read_preview("secrets.json", project)$error, "sensitive")
  expect_identical(read_preview("server.key", project)$error, "sensitive")
})

test_that("binary content with a render extension is not rendered", {
  project <- local_project()
  writeBin(as.raw(c(0x3c, 0x00, 0x3e)), file.path(project, "x.html"))
  expect_identical(read_preview("x.html", project)$kind, "binary")
  writeBin(as.raw(c(0x61, 0x00, 0x62)), file.path(project, "x.csv"))
  expect_identical(read_preview("x.csv", project)$kind, "binary")
})

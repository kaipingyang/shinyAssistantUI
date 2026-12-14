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

test_that("CSV comes back as a table: header, first rows only, cheap total", {
  project <- local_project()
  rows <- sprintf('S%04d,"a, b",%d', 1:2500, 1:2500)
  writeLines(c("USUBJID,LABEL,N", rows), file.path(project, "diff.csv"))
  out <- read_preview("diff.csv", project, max_csv_rows = 2000L)
  expect_true(out$ok)
  expect_identical(out$render, "csv")
  expect_identical(out$table$columns, c("USUBJID", "LABEL", "N"))
  expect_identical(nrow(out$table$rows), 2000L)
  expect_identical(out$table$rows[1, ], c("S0001", "a, b", "1"))
  expect_identical(out$table$shown, 2000L)
  expect_identical(out$table$totalRows, 2500L)
  # Source view still gets the text head.
  expect_match(out$content, "^USUBJID,LABEL,N\n")
})

test_that("a short CSV reports its exact row count; TSV uses tabs", {
  project <- local_project()
  writeLines(c("a\tb", "1\t2", "3\t4"), file.path(project, "x.tsv"))
  out <- read_preview("x.tsv", project)
  expect_identical(out$render, "csv")
  expect_identical(out$table$columns, c("a", "b"))
  expect_identical(out$table$totalRows, 2L)
  expect_identical(out$table$rows[2, ], c("3", "4"))
})

test_that("CSV total rows are left out when counting would be expensive", {
  project <- local_project()
  writeLines(c("a,b", sprintf("%d,%d", 1:300, 1:300)), file.path(project, "x.csv"))
  out <- read_preview("x.csv", project, max_csv_rows = 10L, max_count_bytes = 100L)
  expect_identical(out$table$shown, 10L)
  expect_null(out$table$totalRows)
})

test_that("a large CSV still previews its first rows, reading at most the render limit", {
  project <- local_project()
  writeLines(c("a,b", sprintf("%d,%d", 1:3000, 1:3000)), file.path(project, "x.csv"))
  out <- read_preview("x.csv", project, max_render_bytes = 200L, max_csv_rows = 2000L)
  expect_identical(out$render, "csv")
  expect_lt(out$table$shown, 2000L)
  expect_gt(out$table$shown, 0L)
  expect_identical(out$table$totalRows, 3000L)
  # No partial last row from the byte cut.
  last <- out$table$rows[out$table$shown, ]
  expect_identical(last[[1]], last[[2]])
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

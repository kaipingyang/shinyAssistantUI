# R CMD check --as-cran warns about non-ASCII characters in R code (outside
# comments). Strings and symbols must use \uxxxx escapes instead.
test_that("R code uses only ASCII outside comments", {
  skip_if_not_dev_tree("R")
  files <- list.files(testthat::test_path("..", "..", "R"), pattern = "[.]R$", full.names = TRUE)
  bad <- character()
  for (f in files) {
    pd <- utils::getParseData(parse(f, keep.source = TRUE), includeText = TRUE)
    pd <- pd[pd$terminal & pd$token != "COMMENT", , drop = FALSE]
    hit <- pd[grepl("[^\\x01-\\x7F]", pd$text, perl = TRUE), , drop = FALSE]
    if (nrow(hit)) bad <- c(bad, sprintf("%s:%d", basename(f), hit$line1))
  }
  expect_identical(bad, character())
})

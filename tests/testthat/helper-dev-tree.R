# Some tests read files that exist only in the development source tree
# (tests/verify/, srcjs/, the package root for load_all()). Those paths are
# excluded from the built package (.Rbuildignore), so under R CMD check the
# tests skip instead of failing.
skip_if_not_dev_tree <- function(...) {
  root <- testthat::test_path("..", "..")
  paths <- file.path(root, c(...))
  testthat::skip_if_not(all(file.exists(paths)), "needs the development source tree")
}

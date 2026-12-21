# Locate the source tree under test for the verification scripts.
#
# Every gate and app script in tests/verify sources this file first, so the tree they read
# (R sources, fixtures, apps, DESCRIPTION) is the one the script itself belongs to, not some
# other checkout. Order:
#   1. AUI_SOURCE_ROOT, when set (the release check points it at its exported source).
#   2. The directory above this file that holds the package DESCRIPTION.
# The result is exported as AUI_SOURCE_ROOT so R children (callr, Shiny apps) agree with the
# parent. The installed package under test still comes from AUI_VERIFY_LIB or .libPaths().
#
# Scripts load it with (the helper sits next to them; Rscript passes --file=):
#   source(Filter(file.exists, file.path(c(
#     dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
#     file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."
#   ), "verify_root.R"))[[1L]])
# Safe to source more than once.

.aui_is_source_root <- function(dir) {
  desc <- file.path(dir, "DESCRIPTION")
  file.exists(desc) &&
    identical(unname(read.dcf(desc, fields = "Package")[1L, 1L]), "shinyAssistantUI")
}

.aui_find_source_root <- function(start) {
  dir <- normalizePath(start, winslash = "/", mustWork = FALSE)
  repeat {
    if (.aui_is_source_root(dir)) return(dir)
    parent <- dirname(dir)
    if (identical(parent, dir)) return(NULL)
    dir <- parent
  }
}

local({
  root <- Sys.getenv("AUI_SOURCE_ROOT", "")
  if (nzchar(root)) {
    root <- normalizePath(root, winslash = "/", mustWork = FALSE)
    if (!.aui_is_source_root(root)) {
      stop("AUI_SOURCE_ROOT is not a shinyAssistantUI source tree: ", root, call. = FALSE)
    }
  } else {
    # source() keeps the file it is reading in `ofile`; use the innermost one naming this file.
    here <- NULL
    for (i in rev(seq_len(sys.nframe()))) {
      f <- sys.frame(i)$ofile
      if (is.character(f) && length(f) == 1L && identical(basename(f), "verify_root.R")) {
        here <- dirname(f)
        break
      }
    }
    root <- .aui_find_source_root(if (is.null(here)) getwd() else here)
    if (is.null(root)) {
      stop("cannot find the shinyAssistantUI source tree; set AUI_SOURCE_ROOT", call. = FALSE)
    }
  }
  Sys.setenv(AUI_SOURCE_ROOT = root)
  assign(".aui_verify_source_root", root, envir = globalenv())
})

# aui_source_root(...): the source tree under test, or a path inside it.
aui_source_root <- function(...) {
  root <- get(".aui_verify_source_root", envir = globalenv())
  if (...length()) file.path(root, ...) else root
}

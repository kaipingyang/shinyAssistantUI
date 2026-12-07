# LOCAL-011 (0.5.7.9055): which shinyAssistantUI the addin runs. One line in the Job
# pane after Shiny's "Listening on", and the `addinVersion` addon (Settings footer,
# Quit confirmation). Only a library *label* is ever shown, never the path:
#   "Home library"  the user library (first entry of R_LIBS_USER),
#   a configured label  option `shinyAssistantUI.library_labels` (named character,
#                   label = library path) or env var SHINYASSISTANTUI_LIBRARY_LABELS
#                   ("Dev shared=/path;Stable shared=/path"),
#   the LIBRARY_LABEL file  first line of <installed package>/LIBRARY_LABEL, written by
#                   a publish script after installing into a shared library (9056),
#   "other library" anything else.
# Order: configured label > LIBRARY_LABEL file > Home library > other library.

.aui_addin_mode_label <- function(backend, workspace) {
  kiro <- identical(backend, "kiro")
  if (isTRUE(workspace)) {
    if (kiro) "Kiro Workspace" else "Claude Code Workspace"
  } else {
    if (kiro) "Kiro Chat" else "Claude Code Chat"
  }
}

.aui_norm_dir <- function(path) {
  if (!is.character(path) || length(path) != 1L || is.na(path) || !nzchar(path)) return(NA_character_)
  out <- tryCatch(normalizePath(path.expand(path), winslash = "/", mustWork = FALSE),
                  error = function(e) NA_character_)
  sub("/+$", "", out)
}

.aui_library_labels <- function() {
  opt <- getOption("shinyAssistantUI.library_labels")
  if (is.character(opt) && length(opt) && !is.null(names(opt))) return(opt)
  env <- Sys.getenv("SHINYASSISTANTUI_LIBRARY_LABELS", "")
  if (!nzchar(env)) return(character())
  parts <- strsplit(strsplit(env, ";", fixed = TRUE)[[1L]], "=", fixed = TRUE)
  parts <- Filter(function(p) length(p) == 2L && nzchar(trimws(p[[1L]])) && nzchar(trimws(p[[2L]])), parts)
  stats::setNames(vapply(parts, function(p) trimws(p[[2L]]), ""),
                  vapply(parts, function(p) trimws(p[[1L]]), ""))
}

# First line of <package>/LIBRARY_LABEL, trimmed, at most 40 characters; NULL if absent/empty.
.aui_library_label_file <- function(package_path) {
  if (!is.character(package_path) || length(package_path) != 1L || is.na(package_path)) return(NULL)
  path <- file.path(package_path, "LIBRARY_LABEL")
  if (!file.exists(path)) return(NULL)
  first <- tryCatch(readLines(path, n = 1L, warn = FALSE), error = function(e) character())
  label <- if (length(first)) trimws(first[[1L]]) else ""
  if (!nzchar(label)) return(NULL)
  substr(label, 1L, 40L)
}

# `package_path`: the installed package directory (find.package()).
.aui_library_label <- function(package_path) {
  lib <- .aui_norm_dir(if (is.character(package_path) && length(package_path) == 1L &&
                             !is.na(package_path) && nzchar(package_path)) dirname(package_path) else "")
  if (is.na(lib) || !nzchar(lib)) return("other library")
  labels <- .aui_library_labels()
  for (label in names(labels)) {
    if (identical(.aui_norm_dir(labels[[label]]), lib)) return(label)
  }
  file_label <- .aui_library_label_file(package_path)
  if (!is.null(file_label)) return(file_label)
  user <- strsplit(Sys.getenv("R_LIBS_USER", ""), .Platform$path.sep, fixed = TRUE)[[1L]]
  if (length(user) && identical(.aui_norm_dir(user[[1L]]), lib)) return("Home library")
  "other library"
}

.aui_addin_version_info <- function(backend, workspace) {
  path <- tryCatch(find.package("shinyAssistantUI"), error = function(e) NA_character_)
  list(
    package = tryCatch(as.character(utils::packageVersion("shinyAssistantUI")),
                       error = function(e) "unknown"),
    mode = .aui_addin_mode_label(backend, workspace),
    library = .aui_library_label(path)
  )
}

.aui_addin_version_addon <- function(info) {
  list(version = 1L, package = info$package, mode = info$mode, library = info$library)
}

.aui_version_line <- function(info) {
  sprintf("[ADDIN] shinyAssistantUI %s \u00b7 %s \u00b7 %s", info$package, info$mode, info$library)
}

# Called just before shiny::runApp(): the callback runs on the first event-loop turn,
# after Shiny has printed "Listening on".
.aui_announce_version <- function(info, notify = message,
                                  schedule = function(callback, delay) later::later(callback, delay = delay)) {
  line <- .aui_version_line(info)
  schedule(function() tryCatch(notify(line), error = function(e) NULL), 0)
  invisible(line)
}

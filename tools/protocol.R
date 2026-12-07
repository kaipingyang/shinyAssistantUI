#!/usr/bin/env Rscript
# Protocol manifest tool (inst/protocol/manifest.json).
#
#   Rscript tools/protocol.R check    # exit 1 when the sources and the manifest differ
#   Rscript tools/protocol.R update   # rewrite the name lists from the sources,
#                                     # keeping every hand-written "note"/"addon" entry
#   Rscript tools/protocol.R fixtures # rewrite inst/protocol/fixtures from the R code
#
# Adding a message, input or addon: add it in R and JS, run `update`, write its
# note, commit the manifest. tests/testthat/test-protocol-manifest.R and
# srcjs/protocol-manifest.test.ts fail while the two sides and the manifest differ.
args <- commandArgs(trailingOnly = TRUE)
cmd <- if (length(args)) args[[1]] else "check"
here <- tryCatch(dirname(normalizePath(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[1]))),
                 error = function(e) "tools")
source(file.path(here, "protocol-helpers.R"))
root <- protocol_root(here)
if (is.null(root)) stop("Run from the shinyAssistantUI repository.")

owners <- function(pattern_for) {
  files <- list.files(file.path(root, "srcjs"), pattern = "\\.(ts|tsx)$", recursive = TRUE, full.names = TRUE)
  files <- files[!grepl("\\.test\\.|legacy", files)]
  function(name) {
    hit <- vapply(files, function(f) {
      text <- protocol_read(f)
      any(vapply(pattern_for(name), grepl, logical(1), x = text, fixed = TRUE))
    }, logical(1))
    sub(paste0("^", file.path(root, "srcjs"), "/"), "", files[hit])
  }
}

if (identical(cmd, "update")) {
  js <- protocol_js_names(root)
  path <- protocol_manifest_path(root)
  old <- if (file.exists(path)) protocol_read_manifest(root) else list()
  msg_owner <- owners(function(n) paste0("}:", n, "`"))
  inp_owner <- owners(function(n) c(paste0("}_", n, "`"), paste0("send(\"", n, "\"")))
  keep_note <- function(section, name) old[[section]][[name]]$note %||% ""
  `%||%` <- function(x, y) if (is.null(x)) y else x
  messages <- setNames(lapply(js$messages, function(n) {
    list(direction = "r_to_js", js = as.list(msg_owner(n)), note = keep_note("messages", n))
  }), js$messages)
  inputs <- setNames(lapply(js$inputs, function(n) {
    list(direction = "js_to_r", js = as.list(inp_owner(n)), note = keep_note("inputs", n))
  }), js$inputs)
  manifest <- list(
    version = 1L,
    about = paste("R <-> JS names of the assistantUI Shiny channel. Messages are",
                  "`<inputId>:<name>` (R -> JS), inputs `<inputId>_<name>` (JS -> R),",
                  "addons `config$addons$<key>`. Maintained with tools/protocol.R."),
    messages = messages, inputs = inputs,
    addons = old$addons %||% structure(list(), names = character()),
    r_non_input_literals = old$r_non_input_literals %||% list()
  )
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  writeLines(jsonlite::toJSON(manifest, auto_unbox = TRUE, pretty = TRUE, null = "null"), path)
  cat(sprintf("manifest: %d messages, %d inputs, %d addons -> %s\n",
              length(messages), length(inputs), length(manifest$addons), path))
} else if (identical(cmd, "fixtures")) {
  source(file.path(root, "tests", "testthat", "helper-protocol-fixtures.R"))
  suppressMessages(pkgload::load_all(root, quiet = TRUE, helpers = FALSE))
  written <- protocol_write_fixtures(root)
  cat(sprintf("fixtures: %d files in %s\n", length(written), file.path(root, "inst", "protocol", "fixtures")))
} else {
  problems <- protocol_problems(root)
  if (length(problems)) { cat(problems, sep = "\n"); quit(status = 1) }
  cat("protocol manifest matches the sources\n")
}


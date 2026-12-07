# Protocol manifest helpers (sourced by tools/protocol.R and the tests; not part
# of the package). The manifest lists every R <-> JS name of the widget's Shiny
# channel:
#   messages: `<inputId>:<name>` custom messages, R -> JS
#   inputs:   `<inputId>_<name>` Shiny inputs, JS -> R
#   addons:   `config$addons$<key>` blocks the addin sends at startup
# Names are found as literals in the sources: JS template literals
# `${...}:name` / `${...}_name`, R string literals ":name" / "_name" / "name".

protocol_root <- function(start = getwd()) {
  d <- normalizePath(start, mustWork = FALSE)
  for (i in 1:6) {
    if (file.exists(file.path(d, "DESCRIPTION")) && dir.exists(file.path(d, "srcjs"))) return(d)
    d <- dirname(d)
  }
  NULL
}

protocol_read <- function(files) {
  paste(unlist(lapply(files, readLines, warn = FALSE, encoding = "UTF-8")), collapse = "\n")
}

protocol_js_text <- function(root) {
  files <- list.files(file.path(root, "srcjs"), pattern = "\\.(ts|tsx)$", recursive = TRUE,
                      full.names = TRUE)
  files <- files[!grepl("\\.test\\.|legacy", files)]
  protocol_read(files)
}

protocol_r_text <- function(root) {
  protocol_read(list.files(file.path(root, "R"), pattern = "\\.R$", full.names = TRUE))
}

protocol_js_names <- function(root) {
  js <- protocol_js_text(root)
  grab <- function(pattern, strip) {
    hits <- regmatches(js, gregexpr(pattern, js))[[1]]
    sort(unique(gsub(strip, "", hits)))
  }
  list(
    messages = grab("\\}:[a-z][a-z0-9-]+`", "^\\}:|`$"),
    # `${id}_name` literals, plus suffixes handed to a local send("name") helper
    # (copilot-service-addon.ts builds `${inputId}_${suffix}`).
    inputs = sort(unique(c(grab("\\}_[a-z][a-z0-9_]+`", "^\\}_|`$"),
                           grab("\\bsend\\(\"[a-z][a-z0-9_]+\"", "^send\\(\"|\"$")))),
    addons = sort(unique(c(
      gsub("^addons\\.", "", regmatches(js, gregexpr("addons\\.[a-zA-Z]+", js))[[1]]),
      gsub("^.*\\)\\.", "", regmatches(js, gregexpr("addons as Record<string, unknown>\\)\\.[a-zA-Z]+", js))[[1]])
    )))
  )
}

protocol_r_names <- function(root) {
  r <- protocol_r_text(root)
  list(
    messages = sort(unique(gsub("[\":]", "", regmatches(r, gregexpr("\":[a-z][a-z0-9-]+\"", r))[[1]]))),
    # "_name" literals: input suffixes read by R (some are not inputs, see the
    # manifest's r_non_input_literals).
    input_literals = sort(unique(gsub("\"_|\"", "", regmatches(r, gregexpr("\"_[a-z][a-z0-9_]+\"", r))[[1]]))),
    addons = sort(unique(gsub("^ui_addons\\$", "", regmatches(r, gregexpr("ui_addons\\$[a-zA-Z]+", r))[[1]])))
  )
}

# TRUE when R mentions an input name as "_name" or "name" (inputs are read as
# input[[paste0(id, "_name")]] or built from a prefix).
protocol_r_has_input <- function(r_text, name) {
  grepl(paste0("\"_", name, "\""), r_text, fixed = TRUE) ||
    grepl(paste0("\"", name, "\""), r_text, fixed = TRUE)
}

protocol_manifest_path <- function(root) file.path(root, "inst", "protocol", "manifest.json")

protocol_read_manifest <- function(root) {
  jsonlite::fromJSON(protocol_manifest_path(root), simplifyVector = FALSE)
}

# Every mismatch between the sources and the manifest, as readable lines.
protocol_problems <- function(root, m = protocol_read_manifest(root)) {
  js <- protocol_js_names(root)
  r <- protocol_r_names(root)
  r_text <- protocol_r_text(root)
  ignored <- unlist(m$r_non_input_literals$names)
  live_addons <- names(Filter(function(a) !isTRUE(a$r_only), m$addons))
  c(
    sprintf("message in JS but not in manifest: %s", setdiff(js$messages, names(m$messages))),
    sprintf("message in manifest but not in JS: %s", setdiff(names(m$messages), js$messages)),
    sprintf("message sent by R but not in manifest: %s", setdiff(r$messages, names(m$messages))),
    sprintf("message in manifest but not in R: %s", setdiff(names(m$messages), r$messages)),
    sprintf("input in JS but not in manifest: %s", setdiff(js$inputs, names(m$inputs))),
    sprintf("input in manifest but not in JS: %s", setdiff(names(m$inputs), js$inputs)),
    sprintf("input in manifest but not read by R: %s",
            Filter(function(n) !protocol_r_has_input(r_text, n), names(m$inputs))),
    sprintf("input read by R but not in manifest: %s",
            setdiff(r$input_literals, c(names(m$inputs), ignored))),
    sprintf("addon in R but not in manifest: %s", setdiff(r$addons, names(m$addons))),
    sprintf("addon in manifest but not in R: %s", setdiff(names(m$addons), r$addons)),
    sprintf("addon read by JS but not in manifest: %s", setdiff(js$addons, names(m$addons))),
    sprintf("addon not read by JS (mark r_only or remove): %s", setdiff(live_addons, js$addons))
  )
}

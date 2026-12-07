# Kiro API key fallback for `kiro-cli acp`.
#
# kiro-cli reads only $KIRO_API_KEY (or its own `kiro-cli login`). A Workbench R
# session gets ~/.bashrc's environment when the session starts, so a key added
# later (e.g. by the claude-kiro installer) is missing from R and from the
# Background Job, while claude-kiro still works because it reads ~/.bashrc as
# text. Same rules as claude-kiro's find_kiro_key: the last
# `export KIRO_API_KEY=...` line wins and only literal values count (a value bash
# would expand, `$...`, `$(...)` or backticks, is skipped). The value is only
# handed to the child process; it is never logged or shown.

.kiro_literal_value <- function(raw) {
  raw <- trimws(raw)
  if (!nzchar(raw)) return(NULL)
  first <- substr(raw, 1L, 1L)
  if (first %in% c("'", "\"")) {
    rest <- substr(raw, 2L, nchar(raw))
    end <- regexpr(first, rest, fixed = TRUE)
    if (end < 0L) return(NULL)
    value <- substr(rest, 1L, end - 1L)
    if (identical(first, "\"") && grepl("[$`]", value)) return(NULL)
  } else {
    value <- strsplit(raw, "[[:space:]]+")[[1L]][[1L]]
    if (grepl("[$`]", value)) return(NULL)
  }
  if (nzchar(value)) value else NULL
}

#' Environment entry with the Kiro API key from ~/.bashrc, or NULL when the
#' environment already has one (the child inherits it) or none is found.
#' @noRd
.kiro_api_key_env <- function(home = Sys.getenv("HOME", unset = "~")) {
  if (nzchar(Sys.getenv("KIRO_API_KEY"))) return(NULL)
  path <- file.path(path.expand(home), ".bashrc")
  if (!file.exists(path)) return(NULL)
  lines <- tryCatch(suppressWarnings(readLines(path, warn = FALSE)), error = function(e) character())
  hits <- regmatches(lines, regexec("^[[:space:]]*(export[[:space:]]+)?KIRO_API_KEY=(.*)$", lines))
  hits <- Filter(function(m) length(m) == 3L, hits)
  if (!length(hits)) return(NULL)
  value <- .kiro_literal_value(hits[[length(hits)]][[3L]])
  if (is.null(value)) NULL else c(KIRO_API_KEY = value)
}

#' Environment for `kiro-cli acp`: the caller's entries plus the ~/.bashrc key
#' fallback, unless the caller already sets KIRO_API_KEY.
#' @noRd
.kiro_child_env <- function(env = NULL, home = Sys.getenv("HOME", unset = "~")) {
  if (!is.null(env) && "KIRO_API_KEY" %in% names(env)) return(env)
  extra <- .kiro_api_key_env(home)
  if (is.null(extra)) return(env)
  c(env, extra)
}

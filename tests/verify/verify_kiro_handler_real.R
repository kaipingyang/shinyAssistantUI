#!/usr/bin/env Rscript

# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
if (!nzchar(Sys.which("kiro-cli"))) {
  cat("SKIP: kiro-cli is not on PATH\n")
  quit(save = "no", status = 0L)
}
if (!requireNamespace("devtools", quietly = TRUE)) {
  cat("SKIP: devtools is not installed\n")
  quit(save = "no", status = 0L)
}

devtools::load_all(".", quiet = TRUE)
handler <- make_kiro_handler(cwd = getwd())
on.exit(attr(handler, "teardown")(), add = TRUE)

state <- new.env(parent = emptyenv())
state$started <- as.numeric(Sys.time())
state$chunks <- character()
state$arrivals <- numeric()
state$done <- FALSE
state$error <- NULL
state$settled <- FALSE

promise <- handler(
  message = "Reply with exactly OK and do not use tools.",
  thread_id = "kiro-real-smoke",
  attachments = list(),
  on_chunk = function(text) {
    state$chunks <- c(state$chunks, text)
    state$arrivals <- c(state$arrivals, as.numeric(Sys.time()) - state$started)
  },
  on_done = function(...) state$done <- TRUE,
  on_error = function(message) state$error <- message,
  on_tool_call = function(...) NULL,
  on_tool_result = function(...) NULL,
  on_thinking = function(...) NULL,
  is_cancelled = function() FALSE,
  wait_for_approval = function(id) promises::promise_resolve(list(approved = FALSE)),
  register_cancel = function(fn) state$cancel <- fn
)
promises::then(
  promise,
  function(value) state$settled <- TRUE,
  function(error) {
    state$error <- conditionMessage(error)
    state$settled <- TRUE
  }
)

deadline <- Sys.time() + 110
while (!isTRUE(state$settled) && Sys.time() < deadline) later::run_now(0.02)
if (!isTRUE(state$settled)) stop("Real Kiro smoke timed out before handler settlement.")
if (!is.null(state$error)) stop("Real Kiro smoke failed: ", state$error)
if (!isTRUE(state$done)) stop("Real Kiro smoke settled without on_done().")
if (!length(state$chunks)) stop("Real Kiro smoke returned no text chunks.")

cat(sprintf("chunk[%d] +%.3fs %s\n",
            seq_along(state$chunks), state$arrivals,
            encodeString(state$chunks, quote = '"')))
cat(sprintf("PASS: %d chunks, %.3fs total\n",
            length(state$chunks), as.numeric(Sys.time()) - state$started))

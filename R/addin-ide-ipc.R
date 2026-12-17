# 0.5.8.9056: rstudioapi calls from the addin's Background Job without long
# main-loop stalls.
#
# Inside a Background Job every rstudioapi call, `isAvailable(child_ok = TRUE)`
# included, is an IPC round trip to the main RStudio session (rstudioapi 0.19.0
# `callRemote()`): the Job writes a request file and checks for the response file
# every 0.1 s, for up to `rstudioapi.remote.timeout` (10 s). The main session only
# answers when it is idle, so a busy Console kept the Job's main thread (Shiny,
# heartbeats, streaming) waiting in `Sys.sleep()` for seconds on every Send.
#
# - `.addin_ide_available()` asks once per Job: the answer does not change while
#   the IPC files stay the same. Outside a Job it is a cheap local check.
# - `.addin_ide_call(label, fn, bounded = TRUE)` caps the wait at
#   `shinyAssistantUI.ide_timeout_secs` (0.4 s, so at most ~0.5 s with the 0.1 s
#   poll). After a timeout, bounded calls are skipped for
#   `shinyAssistantUI.ide_slow_cooldown_secs` (10 s) and return `default`, so one
#   send never waits more than one bound. User actions (open file, run in
#   Console) use `bounded = FALSE` and keep rstudioapi's own timeout.
# - A response that arrives after the Job stopped waiting would be read as the
#   answer to the next request; it is removed before each call.
# Every call is timed with `.aui_timed()` under a fixed label.

.addin_ide_state <- new.env(parent = emptyenv())

.addin_ide_in_job <- function() {
  !is.na(Sys.getenv("RSTUDIOAPI_IPC_REQUESTS_FILE", unset = NA))
}

.addin_ide_secs_option <- function(name, default, max = Inf) {
  value <- suppressWarnings(as.numeric(getOption(name, default))[1L])
  if (length(value) != 1L || !is.finite(value) || value < 0) return(default)
  min(value, max)
}

.addin_ide_timeout_secs <- function() {
  value <- .addin_ide_secs_option("shinyAssistantUI.ide_timeout_secs", 0.4, max = 10)
  if (value <= 0) 0.4 else value
}

.addin_ide_cooldown_secs <- function() {
  .addin_ide_secs_option("shinyAssistantUI.ide_slow_cooldown_secs", 10)
}

.addin_ide_clock <- function() as.numeric(Sys.time())

.addin_ide_reset <- function() {
  rm(list = ls(.addin_ide_state, all.names = TRUE), envir = .addin_ide_state)
  invisible(NULL)
}

.addin_ide_slow <- function(now = .addin_ide_clock()) {
  until <- .addin_ide_state$slow_until
  is.numeric(until) && now < until
}

# Remove a late answer to an earlier request that timed out. callRemote() removes
# both files when it returns, so a response file present before a new request
# can only be such a late answer.
.addin_ide_drop_stale_response <- function() {
  response <- Sys.getenv("RSTUDIOAPI_IPC_RESPONSE_FILE", unset = NA)
  if (!is.na(response) && nzchar(response) && file.exists(response)) unlink(response)
  invisible(NULL)
}

.addin_ide_timeout_error <- function(e) {
  grepl("did not respond", conditionMessage(e), fixed = TRUE)
}

# Run `fn()` (an rstudioapi call). Errors return `default`.
.addin_ide_call <- function(label, fn, default = NULL, bounded = TRUE) {
  if (!.addin_ide_in_job()) {
    return(.aui_timed(label, tryCatch(fn(), error = function(e) default)))
  }
  if (isTRUE(bounded) && .addin_ide_slow()) return(default)
  .addin_ide_drop_stale_response()
  if (isTRUE(bounded)) {
    old <- options(rstudioapi.remote.timeout = .addin_ide_timeout_secs())
    on.exit(options(old), add = TRUE)
  }
  .aui_timed(label, tryCatch({
    value <- fn()
    .addin_ide_state$slow_until <- NULL
    value
  }, error = function(e) {
    if (.addin_ide_timeout_error(e)) {
      .addin_ide_state$slow_until <- .addin_ide_clock() + .addin_ide_cooldown_secs()
    }
    default
  }))
}

# `rstudioapi::isAvailable(child_ok = TRUE)`, asked once per Job. A timeout is not
# an answer: the next call asks again (bounded calls wait for the cooldown).
.addin_ide_available <- function(bounded = FALSE) {
  if (!requireNamespace("rstudioapi", quietly = TRUE)) return(FALSE)
  if (!.addin_ide_in_job()) {
    return(isTRUE(tryCatch(rstudioapi::isAvailable(child_ok = TRUE), error = function(e) FALSE)))
  }
  key <- Sys.getenv("RSTUDIOAPI_IPC_REQUESTS_FILE")
  state <- .addin_ide_state
  if (identical(state$available_key, key)) return(isTRUE(state$available))
  answered <- FALSE
  value <- .addin_ide_call("ide_available", function() {
    answer <- rstudioapi::isAvailable(child_ok = TRUE)
    answered <<- TRUE
    answer
  }, default = FALSE, bounded = bounded)
  if (answered) {
    state$available_key <- key
    state$available <- isTRUE(value)
  }
  isTRUE(value)
}

# TRUE when the editor buffer equals the file on disk, so saving is not needed.
# Unknown (no file, large file, unreadable) is FALSE: the caller saves as before.
.addin_doc_matches_disk <- function(ctx, max_bytes = 4 * 1024^2) {
  path <- tryCatch(ctx$path, error = function(e) NULL)
  contents <- tryCatch(ctx$contents, error = function(e) NULL)
  if (!is.character(path) || length(path) != 1L || is.na(path) || !nzchar(path) ||
      !is.character(contents)) return(FALSE)
  size <- suppressWarnings(file.size(path))
  if (is.na(size) || size > max_bytes) return(FALSE)
  disk <- tryCatch(readLines(path, warn = FALSE, encoding = "UTF-8"), error = function(e) NULL)
  if (is.null(disk)) return(FALSE)
  contents <- enc2utf8(contents)
  disk <- enc2utf8(disk)
  identical(contents, disk) || identical(contents, c(disk, ""))
}

# Save the active document when it has a path and differs from disk.
.addin_save_doc_if_dirty <- function(ctx) {
  id <- .addin_savable_doc_id(ctx)
  if (is.null(id) || .addin_doc_matches_disk(ctx)) return(invisible(FALSE))
  .addin_ide_call("ide_save_dirty", function() rstudioapi::documentSave(id), default = NULL)
  invisible(TRUE)
}

# The addin's `ide_context_provider`: one editor-context round trip per call,
# save when dirty, build the context from the same reply. Calls for the same
# thread and project within `reuse_secs` share one reading: the composer asks for
# a preview and the submit samples again in the same moment.
.addin_ide_context_provider <- function(project_for = function(thread_id, project) project,
                                        reuse_secs = 1, clock = .addin_ide_clock) {
  last <- new.env(parent = emptyenv())
  function(thread_id = NULL, project = NULL) {
    project <- project_for(thread_id, project)
    key <- paste(as.character(thread_id %||% ""), as.character(project %||% ""), sep = "\r")
    now <- clock()
    if (identical(last$key, key) && is.numeric(last$at) && now - last$at <= reuse_secs) {
      return(last$value)
    }
    value <- NULL
    if (requireNamespace("rstudioapi", quietly = TRUE) && .addin_ide_available(bounded = TRUE)) {
      ctx <- .addin_ide_call("ide_context", function() rstudioapi::getSourceEditorContext())
      if (!is.null(ctx)) {
        .addin_save_doc_if_dirty(ctx)
        value <- .addin_editor_context_from(ctx, project)
      }
    }
    last$key <- key
    last$at <- clock()
    last$value <- value
    value
  }
}

# 0.5.9.9015: process-wide record of Claude CLI connections still initializing
# (`connect_async`). The connection is advanced by `later` callbacks on the
# main loop, so a long synchronous history read on the same loop leaves the
# CLI's initialize reply unread. History loaders ask
# `.aui_cold_connect_active()` and defer a blocking index read for a few
# seconds instead (`.request_claude_history_index(defer_during_connect =)`).

.aui_cold_connects <- new.env(parent = emptyenv())

.aui_cold_connect_clock <- function() proc.time()[["elapsed"]]

# Seconds after a connection started during which history reads defer to it
# (`shinyAssistantUI.history_defer_connect_secs`, default 5; 0 turns it off).
# A connection that takes longer stops deferring, so a history page never
# waits on a slow resume for more than this.
.aui_cold_connect_defer_secs <- function() {
  value <- suppressWarnings(as.numeric(getOption(
    "shinyAssistantUI.history_defer_connect_secs", 5
  ))[[1L]])
  if (!is.finite(value) || value < 0) value <- 5
  value
}

.aui_cold_connect_begin <- function(now = .aui_cold_connect_clock()) {
  serial <- (get0(".serial", envir = .aui_cold_connects, inherits = FALSE) %||% 0L) + 1L
  assign(".serial", serial, envir = .aui_cold_connects)
  token <- paste0("c", serial)
  assign(token, now, envir = .aui_cold_connects)
  token
}

.aui_cold_connect_end <- function(token) {
  if (is.character(token) && length(token) == 1L &&
      exists(token, envir = .aui_cold_connects, inherits = FALSE)) {
    rm(list = token, envir = .aui_cold_connects)
  }
  invisible(NULL)
}

# TRUE while a connection that started less than the defer window ago is
# still initializing.
.aui_cold_connect_active <- function(now = .aui_cold_connect_clock(),
                                     window = .aui_cold_connect_defer_secs()) {
  if (!(window > 0)) return(FALSE)
  tokens <- ls(.aui_cold_connects, all.names = FALSE)
  if (!length(tokens)) return(FALSE)
  started <- unlist(mget(tokens, envir = .aui_cold_connects), use.names = FALSE)
  any(now - started < window)
}

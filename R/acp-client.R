# Generic Agent Client Protocol (ACP) client: JSON-RPC 2.0, one message per line,
# over a child process's stdin/stdout. No Kiro- or Shiny-specific logic lives here, so
# this file can later move into its own package unchanged.
#
# Streaming rule (Plan 170 §3): output is read with non-blocking polls driven by
# `later`; every notification is dispatched as soon as its line is complete. A batch
# handles at most 32 lines or 8 ms, then yields, so a fast stream cannot starve Shiny.

.acp_condition <- function(class, message, ...) {
  structure(class = c(class, "error", "condition"),
            list(message = message, call = NULL, ...))
}

.acp_json <- function(x) {
  as.character(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null", na = "null", digits = NA))
}

.ACP_MAX_LINE_BYTES <- 32 * 1024 * 1024   # one JSON-RPC message (large tool output fits)

# JSON-RPC ids are compared with their type ("1" is not 1).
.acp_id_key <- function(id) {
  if (is.numeric(id) && length(id) == 1L && !is.na(id)) return(paste0("n:", format(id, scientific = FALSE)))
  if (is.character(id) && length(id) == 1L && !is.na(id)) return(paste0("s:", id))
  NULL
}

.acp_error_text <- function(e) {
  if (inherits(e, "condition")) return(conditionMessage(e))
  text <- tryCatch(paste(format(e), collapse = " "), error = function(error) "")
  if (nzchar(text)) text else "request handler failed"
}

#' @noRd
.acp_client <- function(command, args = character(), env = NULL, wd = NULL,
                        on_notification = NULL, on_request = NULL,
                        on_stderr = NULL, poll_interval = 0.02,
                        max_line_bytes = .ACP_MAX_LINE_BYTES,
                        process_factory = function(...) processx::process$new(...)) {
  for (pkg in c("processx", "later", "promises", "jsonlite")) {
    if (!requireNamespace(pkg, quietly = TRUE)) stop("The ACP client needs the '", pkg, "' package.", call. = FALSE)
  }
  proc <- process_factory(
    command, args,
    stdin = "|", stdout = "|", stderr = "|",
    env = if (length(env)) c("current", env) else NULL,
    wd = wd, cleanup = TRUE, cleanup_tree = TRUE, encoding = "UTF-8"
  )
  state <- new.env(parent = emptyenv())
  state$next_id <- 0L
  state$pending <- list()        # id (character) -> list(resolve, reject)
  state$buffer <- ""
  state$queue <- character()     # complete lines not yet dispatched
  state$head <- 1L               # next queue index (avoids O(n) removal per line)
  state$closed <- FALSE
  state$timer <- NULL

  write_message <- function(message) {
    if (state$closed || !proc$is_alive()) return(FALSE)
    tryCatch({ proc$write_input(paste0(.acp_json(message), "\n")); TRUE }, error = function(e) FALSE)
  }

  reject_all <- function(reason) {
    pending <- state$pending
    state$pending <- list()
    for (entry in pending) tryCatch(entry$reject(reason), error = function(e) NULL)
  }

  respond <- function(id, result = NULL, error = NULL) {
    message <- list(jsonrpc = "2.0", id = id)
    if (!is.null(error)) message$error <- error else message$result <- result %||% structure(list(), names = character())
    write_message(message)
  }

  handle_request <- function(message) {
    id <- message$id
    if (!is.function(on_request)) {
      respond(id, error = list(code = -32601L, message = paste("Method not found:", message$method)))
      return(invisible(NULL))
    }
    answer <- tryCatch(on_request(message$method, message$params), error = function(e) e)
    send_answer <- function(value) {
      if (inherits(value, "error") || inherits(value, "acp_rejection")) {
        respond(id, error = list(code = -32603L, message = .acp_error_text(value)))
      } else if (is.null(value)) {
        respond(id, error = list(code = -32601L, message = paste("Method not found:", message$method)))
      } else {
        respond(id, result = value)
      }
    }
    if (promises::is.promising(answer)) {
      promises::then(answer, send_answer, function(e) {
        send_answer(structure(list(message = .acp_error_text(e)), class = c("acp_rejection", "error", "condition")))
      })
    } else {
      send_answer(answer)
    }
    invisible(NULL)
  }

  dispatch <- function(line) {
    message <- tryCatch(jsonlite::fromJSON(line, simplifyVector = FALSE), error = function(e) NULL)
    if (!is.list(message) || is.null(names(message))) return(invisible(NULL))
    has_id <- !is.null(message$id)
    if (is.character(message$method) && length(message$method) == 1L) {
      if (has_id) handle_request(message)
      else if (is.function(on_notification)) {
        tryCatch(on_notification(message$method, message$params), error = function(e) NULL)
      }
      return(invisible(NULL))
    }
    if (!has_id) return(invisible(NULL))
    key <- .acp_id_key(message$id)
    entry <- if (is.null(key)) NULL else state$pending[[key]]
    if (is.null(entry)) return(invisible(NULL))
    state$pending[[key]] <- NULL
    # Synchronous hook, run before the promise settles: promise callbacks are
    # deferred, while later lines of the same read batch are dispatched now.
    if (is.function(entry$on_response)) tryCatch(entry$on_response(message), error = function(e) NULL)
    if (!is.null(message$error)) {
      err <- if (is.list(message$error)) message$error else list(message = as.character(message$error)[1L])
      code <- if (is.numeric(err$code) && length(err$code) == 1L) as.integer(err$code) else NA_integer_
      text <- if (is.character(err$message) && length(err$message) == 1L) err$message else "unknown"
      entry$reject(.acp_condition("acp_error", paste0("ACP error ", code, ": ", .acp_error_with_detail(text, err$data)), code = code, data = err$data))
    } else {
      entry$resolve(message$result)
    }
    invisible(NULL)
  }

  read_available <- function() {
    out <- tryCatch(proc$read_output(), error = function(e) "")
    if (nzchar(out)) {
      text <- paste0(state$buffer, out)
      parts <- strsplit(text, "\n", fixed = TRUE)[[1L]]
      if (endsWith(text, "\n")) {
        state$buffer <- ""
      } else {
        state$buffer <- parts[[length(parts)]]
        parts <- parts[-length(parts)]
      }
      parts <- parts[nzchar(trimws(parts))]
      too_long <- nchar(state$buffer, type = "bytes") > max_line_bytes ||
        (length(parts) && any(nchar(parts, type = "bytes") > max_line_bytes))
      if (too_long) {
        state$buffer <- ""
        protocol_failure(sprintf("ACP message exceeds %d bytes", max_line_bytes))
        return(invisible(NULL))
      }
      if (length(parts)) {
        # Compact the consumed prefix before appending.
        if (state$head > 1L) {
          state$queue <- state$queue[seq.int(state$head, length.out = max(0L, length(state$queue) - state$head + 1L))]
          state$head <- 1L
        }
        state$queue <- c(state$queue, parts)
      }
    }
    # Always drain stderr: an unread pipe fills and blocks the agent.
    err <- tryCatch(proc$read_error(), error = function(e) "")
    if (nzchar(err) && is.function(on_stderr)) tryCatch(on_stderr(err), error = function(e) NULL)
  }

  backlog <- function() length(state$queue) - state$head + 1L

  finish <- function(reason) {
    if (state$closed) return(invisible(NULL))
    state$closed <- TRUE
    reject_all(reason)
    invisible(NULL)
  }

  protocol_failure <- function(text) {
    if (proc$is_alive()) try(proc$kill_tree(), silent = TRUE)
    finish(.acp_condition("acp_protocol", text))
  }

  tick <- function() {
    state$timer <- NULL
    if (state$closed) return(invisible(NULL))
    alive <- proc$is_alive()
    read_available()
    if (state$closed) return(invisible(NULL))
    started <- proc.time()[["elapsed"]]
    handled <- 0L
    while (backlog() > 0L && handled < 32L && proc.time()[["elapsed"]] - started < 0.008) {
      line <- state$queue[[state$head]]
      state$head <- state$head + 1L
      # A callback or a malformed message must never stop the poll loop.
      tryCatch(dispatch(line), error = function(e) NULL)
      handled <- handled + 1L
      if (state$closed) return(invisible(NULL))
    }
    if (backlog() <= 0L) { state$queue <- character(); state$head <- 1L }
    if (backlog() <= 0L && !alive) {
      finish(.acp_condition("acp_closed", sprintf("ACP agent exited (status %s)",
                                                  tryCatch(proc$get_exit_status(), error = function(e) NA))))
      return(invisible(NULL))
    }
    schedule(if (backlog() > 0L || !alive) 0 else poll_interval)
    invisible(NULL)
  }

  schedule <- function(delay) {
    if (state$closed || !is.null(state$timer)) return(invisible(NULL))
    state$timer <- later::later(tick, delay)
    invisible(NULL)
  }

  # `on_response(message)` (optional) runs synchronously when the response line is
  # dispatched, before any later line, so callers can close per-request state in
  # stream order. The returned promise settles afterwards, as usual.
  request <- function(method, params = NULL, on_response = NULL) {
    promises::promise(function(resolve, reject) {
      if (state$closed || !proc$is_alive()) {
        reject(.acp_condition("acp_closed", "ACP agent is not running"))
        return(invisible(NULL))
      }
      state$next_id <- state$next_id + 1L
      id <- state$next_id
      key <- .acp_id_key(id)
      state$pending[[key]] <- list(resolve = resolve, reject = reject, on_response = on_response)
      message <- list(jsonrpc = "2.0", id = id, method = method)
      if (!is.null(params)) message$params <- params
      if (!write_message(message)) {
        state$pending[[key]] <- NULL
        reject(.acp_condition("acp_closed", "ACP agent is not running"))
      }
      schedule(0)
    })
  }

  notify <- function(method, params = NULL) {
    message <- list(jsonrpc = "2.0", method = method)
    if (!is.null(params)) message$params <- params
    invisible(write_message(message))
  }

  close <- function() {
    if (proc$is_alive()) {
      try(proc$kill_tree(), silent = TRUE)
      try(proc$wait(2000), silent = TRUE)
    }
    finish(.acp_condition("acp_closed", "ACP client closed"))
    invisible(TRUE)
  }

  schedule(0)
  list(
    request = request,
    notify = notify,
    close = close,
    is_alive = function() !state$closed && proc$is_alive(),
    pid = function() proc$get_pid()
  )
}

# JSON-RPC errors may carry the useful text in `data` (Kiro reports account
# quota as `Internal error` + data "You have reached the limit ..."). Append a
# short scalar detail so it reaches the widget through on_error (spec 3.1).
.acp_error_with_detail <- function(text, data) {
  detail <- if (is.character(data) && length(data) == 1L) data
            else if (is.list(data) && is.character(data$message) && length(data$message) == 1L) data$message
            else NULL
  if (is.null(detail) || is.na(detail) || !nzchar(trimws(detail))) return(text)
  detail <- substr(trimws(detail), 1L, 300L)
  if (grepl(detail, text, fixed = TRUE)) text else paste0(text, ": ", detail)
}

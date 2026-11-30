# Fake ACP agent for tests: JSON-RPC 2.0 over stdio, one message per line.
# Behaviour via env: ACP_CHUNKS (default 5), ACP_DELAY (s, default 0.05),
# ACP_MODE = normal | permission | split | exit_after_init | error.
con_in <- file("stdin", open = "r", blocking = FALSE)
`%||%` <- function(x, y) if (is.null(x)) y else x
send <- function(x) {
  cat(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null"), "\n", sep = "")
  flush(stdout())
}
mode <- Sys.getenv("ACP_MODE", "normal")
chunks <- as.integer(Sys.getenv("ACP_CHUNKS", "5"))
delay <- as.numeric(Sys.getenv("ACP_DELAY", "0.05"))
cancelled <- FALSE
next_id <- 1000L
pending_lines <- character()
# Non-blocking stdin: NULL when nothing is available yet. The client kills this
# process when it closes, so an idle peer never needs to detect EOF itself.
try_msg <- function() {
  if (!length(pending_lines)) pending_lines <<- readLines(con_in, warn = FALSE)
  if (!length(pending_lines)) return(NULL)
  line <- pending_lines[[1L]]; pending_lines <<- pending_lines[-1L]
  jsonlite::fromJSON(line, simplifyVector = FALSE)
}
read_msg <- function() {
  repeat { m <- try_msg(); if (!is.null(m)) return(m); Sys.sleep(0.005) }
}
poll_cancel <- function() {
  m <- try_msg()
  if (!is.null(m) && identical(m$method, "session/cancel")) cancelled <<- TRUE
}
repeat {
  m <- read_msg()
  if (identical(mode, "stderr_flood") && identical(m$method, "initialize")) {
    for (i in 1:2000) cat(strrep("x", 200), "\n", file = stderr())   # ~400 KB, more than a pipe holds
  }
  if (identical(m$method, "bad/error")) {
    send(list(jsonrpc = "2.0", id = m$id, error = "not an object"))
    next
  }
  if (identical(m$method, "string/id")) {
    send(list(jsonrpc = "2.0", id = as.character(m$id), result = list(ok = TRUE)))   # wrong id type
    send(list(jsonrpc = "2.0", id = m$id, result = list(ok = "typed")))
    next
  }
  if (identical(m$method, "utf8/split")) {
    line <- as.character(jsonlite::toJSON(list(jsonrpc = "2.0", id = m$id, result = list(text = "\u7814\u7a76\u5c5e\u6027 \u00e9t\u00e9")), auto_unbox = TRUE))
    bytes <- charToRaw(enc2utf8(line)); cut <- which(bytes >= as.raw(0x80))[2]
    # cat() writes the bytes of an (intentionally incomplete) string unchanged.
    cat(rawToChar(bytes[seq_len(cut)])); flush(stdout()); Sys.sleep(0.05)
    cat(rawToChar(c(bytes[-seq_len(cut)], charToRaw("\n")))); flush(stdout())
    next
  }
  if (identical(m$method, "initialize")) {
    send(list(jsonrpc = "2.0", id = m$id, result = list(protocolVersion = 1L,
      agentCapabilities = list(loadSession = TRUE), agentInfo = list(name = "fake-acp", version = "0"))))
    if (identical(mode, "exit_after_init")) quit(save = "no", status = 3L)
  } else if (identical(m$method, "session/new")) {
    send(list(jsonrpc = "2.0", id = m$id, result = list(sessionId = "s1")))
  } else if (identical(m$method, "session/prompt")) {
    if (identical(mode, "error")) {
      send(list(jsonrpc = "2.0", id = m$id, error = list(code = -32000L, message = "boom")))
      next
    }
    cancelled <- FALSE
    for (i in seq_len(chunks)) {
      poll_cancel()
      if (cancelled) break
      update <- list(sessionUpdate = "agent_message_chunk",
                     content = list(type = "text", text = sprintf("[c%02d@%.3f]", i, as.numeric(Sys.time()))))
      line <- as.character(jsonlite::toJSON(list(jsonrpc = "2.0", method = "session/update",
        params = list(sessionId = "s1", update = update)), auto_unbox = TRUE))
      if (identical(mode, "split")) {
        half <- nchar(line) %/% 2L
        cat(substr(line, 1L, half)); flush(stdout()); Sys.sleep(0.02)
        cat(substr(line, half + 1L, nchar(line)), "\n", sep = ""); flush(stdout())
      } else {
        cat(line, "\n", sep = ""); flush(stdout())
      }
      Sys.sleep(delay)
    }
    if (identical(mode, "permission") && !cancelled) {
      send(list(jsonrpc = "2.0", method = "session/update", params = list(sessionId = "s1",
        update = list(sessionUpdate = "tool_call", toolCallId = "t1", title = "Run ls", kind = "execute", status = "pending"))))
      pid <- next_id; next_id <- next_id + 1L
      send(list(jsonrpc = "2.0", id = pid, method = "session/request_permission", params = list(
        sessionId = "s1", toolCall = list(toolCallId = "t1", title = "Run ls"),
        options = list(list(optionId = "allow", name = "Allow", kind = "allow_once"),
                       list(optionId = "reject", name = "Reject", kind = "reject_once")))))
      repeat { r <- read_msg(); if (identical(r$id, pid)) break }
      outcome <- r$result$outcome$optionId %||% "none"
      send(list(jsonrpc = "2.0", method = "session/update", params = list(sessionId = "s1",
        update = list(sessionUpdate = "tool_call_update", toolCallId = "t1",
                      status = if (identical(outcome, "allow")) "completed" else "failed"))))
    }
    send(list(jsonrpc = "2.0", id = m$id, result = list(stopReason = if (cancelled) "cancelled" else "end_turn")))
  } else if (!is.null(m$id)) {
    send(list(jsonrpc = "2.0", id = m$id, error = list(code = -32601L, message = "Method not found")))
  }
}

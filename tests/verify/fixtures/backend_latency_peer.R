# Fake backend CLI for tests/verify/verify_backend_stream_latency.R (Plan 170 §3 rule 5).
# Usage: Rscript backend_latency_peer.R claude|kiro
#   claude  stream-json peer for the ClaudeAgentSDK transport (make_claude_handler)
#   kiro    ACP JSON-RPC peer for the .acp_client transport (make_kiro_handler)
# On each user turn it emits AUI_LATENCY_DELTAS text deltas AUI_LATENCY_INTERVAL s apart.
# Every delta carries the time THIS process produced it: "[cNN@<epoch seconds.ms>] ".
# One JSON object per line, flushed immediately. Local only: no network, no model.
args <- commandArgs(trailingOnly = TRUE)
mode <- if (length(args)) args[[1L]] else "claude"
if ("--version" %in% args) {
  cat("2.1.0 (latency fixture, not Claude Code)\n")
  quit(save = "no")
}
n_deltas <- as.integer(Sys.getenv("AUI_LATENCY_DELTAS", "20"))
interval <- as.numeric(Sys.getenv("AUI_LATENCY_INTERVAL", "0.1"))
stopifnot(n_deltas >= 1L, n_deltas <= 200L, interval >= 0, interval <= 1)
stamp_file <- Sys.getenv("AUI_LATENCY_STAMPS", "")
`%||%` <- function(x, y) if (is.null(x)) y else x

send <- function(x) {
  cat(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null", digits = NA), "\n", sep = "")
  flush(stdout())
}
empty_object <- function() structure(list(), names = character())

# Production stamp is taken immediately before the write+flush of that delta.
produce <- function(index, write_delta) {
  now <- as.numeric(Sys.time())
  text <- sprintf("[c%02d@%.3f] ", index, now)
  write_delta(text)
  if (nzchar(stamp_file)) cat(sprintf("%d\t%.3f\n", index, now), file = stamp_file, append = TRUE)
  text
}

claude_stream <- function(session) {
  event <- function(value) send(list(type = "stream_event", uuid = "latency-event",
                                     session_id = session, event = value))
  event(list(type = "content_block_start", index = 0L,
             content_block = list(type = "text", text = "")))
  texts <- character()
  for (i in seq_len(n_deltas)) {
    texts[[i]] <- produce(i, function(text) event(list(
      type = "content_block_delta", index = 0L,
      delta = list(type = "text_delta", text = text))))
    if (i < n_deltas) Sys.sleep(interval)
  }
  event(list(type = "content_block_stop", index = 0L))
  event(list(type = "message_delta", delta = list(stop_reason = "end_turn")))
  full <- paste(texts, collapse = "")
  send(list(type = "assistant", session_id = session, uuid = "latency-assistant",
            message = list(role = "assistant", model = "fixture",
                           content = list(list(type = "text", text = full)))))
  send(list(type = "result", subtype = "success", session_id = session, is_error = FALSE,
            num_turns = 1L, duration_ms = 1L, duration_api_ms = 1L, total_cost_usd = 0,
            usage = list(input_tokens = 1L, output_tokens = n_deltas),
            stop_reason = "end_turn", result = full))
}

claude_handle <- function(m) {
  if (identical(m$type, "control_request")) {
    subtype <- m$request$subtype %||% ""
    response <- empty_object()
    if (identical(subtype, "initialize")) {
      response <- list(commands = list(), models = list(), output_styles = list())
    } else if (identical(subtype, "get_context_usage")) {
      response <- list(totalTokens = 1L, rawMaxTokens = 200000L)
    }
    send(list(type = "control_response", response = list(
      subtype = "success", request_id = m$request_id, response = response)))
  } else if (identical(m$type, "user")) {
    claude_stream("latency-fixture-session")
  }
}

kiro_sessions <- 0L
kiro_handle <- function(m) {
  method <- m$method %||% ""
  respond <- function(result) send(list(jsonrpc = "2.0", id = m$id, result = result))
  if (identical(method, "initialize")) {
    return(respond(list(protocolVersion = 1L, agentCapabilities = empty_object(),
                        agentInfo = list(name = "fake-latency", version = "0"))))
  }
  if (identical(method, "session/new")) {
    kiro_sessions <<- kiro_sessions + 1L
    return(respond(list(sessionId = paste0("latency-", kiro_sessions))))
  }
  if (identical(method, "session/prompt")) {
    sid <- m$params$sessionId
    for (i in seq_len(n_deltas)) {
      produce(i, function(text) send(list(jsonrpc = "2.0", method = "session/update", params = list(
        sessionId = sid, update = list(sessionUpdate = "agent_message_chunk",
                                       content = list(type = "text", text = text))))))
      if (i < n_deltas) Sys.sleep(interval)
    }
    return(respond(list(stopReason = "end_turn")))
  }
  if (!is.null(m$id) && nzchar(method)) respond(empty_object())
  invisible(NULL)
}

handle <- if (identical(mode, "kiro")) kiro_handle else claude_handle
con <- file("stdin", open = "r")
repeat {
  line <- readLines(con, n = 1L, warn = FALSE)
  if (!length(line)) break
  if (!nzchar(trimws(line))) next
  msg <- tryCatch(jsonlite::fromJSON(line, simplifyVector = FALSE), error = function(e) NULL)
  if (!is.null(msg)) handle(msg)
}

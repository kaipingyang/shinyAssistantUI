# Fake ACP agent for the backend-neutral handler contract suites
# (tests/testthat/helper-contract-backends.R). JSON-RPC 2.0, one message per line.
# The prompt text selects a scenario; no network, no model.
con_in <- file("stdin", open = "r", blocking = FALSE)
`%||%` <- function(x, y) if (is.null(x)) y else x
send <- function(x) {
  cat(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null"), "\n", sep = "")
  flush(stdout())
}
response <- function(id, result) send(list(jsonrpc = "2.0", id = id, result = result))
notify <- function(method, params) send(list(jsonrpc = "2.0", method = method, params = params))
update <- function(sid, value) notify("session/update", list(sessionId = sid, update = value))
chunk <- function(sid, text, kind = "agent_message_chunk") {
  update(sid, list(sessionUpdate = kind, content = list(type = "text", text = text)))
}
tool_result <- function(sid, id, text, failed = FALSE) update(sid, list(
  sessionUpdate = "tool_call_update", toolCallId = id,
  status = if (failed) "failed" else "completed",
  content = list(list(type = "content", content = list(type = "text", text = text)))
))
full_input <- list(command = "printf contract", cwd = "/tmp/contract",
                   questions = list(list(question = "Proceed?", options = list("yes", "no"))))

pending <- character()
read_msg <- function() {
  if (!length(pending)) pending <<- readLines(con_in, warn = FALSE)
  if (!length(pending)) return(NULL)
  line <- pending[[1L]]
  pending <<- pending[-1L]
  jsonlite::fromJSON(line, simplifyVector = FALSE)
}

sessions <- 0L
next_id <- 5000L
turns <- list()
perms <- list()

finish <- function(sid, reason = "end_turn") {
  turn <- turns[[sid]]
  if (is.null(turn)) return(invisible(NULL))
  turns[[sid]] <<- NULL
  response(turn$request_id, list(stopReason = reason))
  if (identical(turn$mode, "late_status")) {
    # Events that arrive after the prompt response must not reopen the run.
    chunk(sid, "late text after done")
    update(sid, list(sessionUpdate = "tool_call", toolCallId = paste0("late-", sid),
                     title = "Late tool", kind = "read", status = "in_progress"))
    tool_result(sid, paste0("late-", sid), "late result")
  }
}

ask_permission <- function(sid, tool_id, tool_call) {
  rid <- next_id
  next_id <<- next_id + 1L
  send(list(jsonrpc = "2.0", id = rid, method = "session/request_permission",
            params = list(sessionId = sid, toolCall = tool_call, options = list(
              list(optionId = "allow-once", name = "Allow once", kind = "allow_once"),
              list(optionId = "reject-once", name = "Reject once", kind = "reject_once")
            ))))
  perms[[as.character(rid)]] <<- list(sid = sid, tool_id = tool_id)
}

start_turn <- function(sid, mode, request_id) {
  turns[[sid]] <<- list(request_id = request_id, mode = mode, index = 0L)
  tool_id <- paste0("tool-", sid)
  switch(mode,
    text = { chunk(sid, "Hello "); chunk(sid, "world."); finish(sid) },
    late_status = { chunk(sid, "Visible answer."); finish(sid) },
    thinking_only = { chunk(sid, "Only thinking.", "agent_thought_chunk"); finish(sid) },
    tool_only = {
      update(sid, list(sessionUpdate = "tool_call", toolCallId = tool_id, title = "Read file",
                       kind = "read", status = "in_progress", rawInput = list(path = "a.txt")))
      tool_result(sid, tool_id, "file body")
      finish(sid)
    },
    error = {
      turns[[sid]] <<- NULL
      send(list(jsonrpc = "2.0", id = request_id,
                error = list(code = -32000L, message = "synthetic provider failure")))
    },
    approval = , approval_stop = , approval_args = {
      update(sid, list(sessionUpdate = "tool_call", toolCallId = tool_id, title = "Run command",
                       kind = "execute", status = "pending", rawInput = full_input))
      # Later permission snapshot carries only a partial input.
      ask_permission(sid, tool_id, list(toolCallId = tool_id, title = "Run command",
                                        kind = "execute",
                                        rawInput = list(command = "printf contract")))
    },
    approval_args_late = {
      # Card announced before its input is known; permission carries the full input.
      update(sid, list(sessionUpdate = "tool_call", toolCallId = tool_id, title = "Run command",
                       kind = "execute", status = "pending"))
      ask_permission(sid, tool_id, list(toolCallId = tool_id, title = "Run command",
                                        kind = "execute", rawInput = full_input))
    },
    long = {
      update(sid, list(sessionUpdate = "tool_call", toolCallId = tool_id, title = "Long job",
                       kind = "execute", status = "in_progress", rawInput = list(n = 1L)))
    },
    { chunk(sid, paste0("unknown scenario ", mode)); finish(sid) }
  )
}

handle <- function(m) {
  method <- m$method %||% ""
  if (identical(method, "initialize")) {
    return(response(m$id, list(protocolVersion = 1L, agentCapabilities = list(),
                               agentInfo = list(name = "fake-contract", version = "0"))))
  }
  if (identical(method, "session/new")) {
    sessions <<- sessions + 1L
    return(response(m$id, list(sessionId = paste0("contract-", sessions))))
  }
  if (identical(method, "session/prompt")) {
    return(start_turn(m$params$sessionId, m$params$prompt[[1L]]$text %||% "", m$id))
  }
  if (identical(method, "session/cancel")) {
    # Realistic agent: stop streaming and answer the prompt with `cancelled`,
    # without a final update for an in-flight tool.
    return(finish(m$params$sessionId, "cancelled"))
  }
  entry <- perms[[as.character(m$id %||% "")]]
  if (!is.null(entry)) {
    perms[[as.character(m$id)]] <<- NULL
    if (is.null(turns[[entry$sid]])) return(invisible(NULL))
    outcome <- m$result$outcome$outcome %||% "cancelled"
    option <- m$result$outcome$optionId %||% ""
    if (identical(outcome, "selected") && startsWith(option, "allow")) {
      tool_result(entry$sid, entry$tool_id, "executed")
      chunk(entry$sid, "Tool ran.")
      finish(entry$sid)
    } else {
      tool_result(entry$sid, entry$tool_id, "rejected by user", failed = TRUE)
      finish(entry$sid, if (identical(outcome, "cancelled")) "cancelled" else "end_turn")
    }
  }
  invisible(NULL)
}

repeat {
  repeat {
    m <- read_msg()
    if (is.null(m)) break
    handle(m)
  }
  for (sid in names(turns)) {
    turn <- turns[[sid]]
    if (!is.null(turn) && identical(turn$mode, "long")) {
      turn$index <- turn$index + 1L
      turns[[sid]] <- turn
      if (turn$index <= 2000L) chunk(sid, paste0("tick", turn$index, " "))
    }
  }
  Sys.sleep(0.02)
}

# Fake Kiro ACP agent for handler tests. JSON-RPC 2.0, one message per line.
con_in <- file("stdin", open = "r", blocking = FALSE)
`%||%` <- function(x, y) if (is.null(x)) y else x
send <- function(x) {
  cat(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null"), "\n", sep = "")
  flush(stdout())
}
response <- function(id, result) send(list(jsonrpc = "2.0", id = id, result = result))
notify <- function(method, params) send(list(jsonrpc = "2.0", method = method, params = params))
update <- function(session_id, value) notify("session/update", list(sessionId = session_id, update = value))

pending_lines <- character()
try_msg <- function() {
  if (!length(pending_lines)) pending_lines <<- readLines(con_in, warn = FALSE)
  if (!length(pending_lines)) return(NULL)
  line <- pending_lines[[1L]]
  pending_lines <<- pending_lines[-1L]
  jsonlite::fromJSON(line, simplifyVector = FALSE)
}

sessions <- 0L
next_request_id <- 1000L
turns <- list()
permissions <- list()
session_servers <- list()
initializes <- 0L
init_pins <- "<none>"
now <- function() as.numeric(Sys.time())

finish_turn <- function(key, stop_reason = "end_turn") {
  turn <- turns[[key]]
  if (is.null(turn)) return(invisible(NULL))
  response(turn$request_id, list(stopReason = stop_reason))
  turns[[key]] <<- NULL
  invisible(NULL)
}

start_permission <- function(key, show_tool = TRUE) {
  turn <- turns[[key]]
  tool_id <- paste0("tool-", turn$session_id)
  if (isTRUE(show_tool)) update(turn$session_id, list(
    sessionUpdate = "tool_call", toolCallId = tool_id,
    title = "Run command", kind = "execute", status = "pending",
    rawInput = list(command = "printf fixture")
  ))
  request_id <- next_request_id
  next_request_id <<- next_request_id + 1L
  send(list(
    jsonrpc = "2.0", id = request_id, method = "session/request_permission",
    params = list(
      sessionId = turn$session_id,
      toolCall = list(
        toolCallId = tool_id, title = "Run command", kind = "execute",
        rawInput = list(command = "printf fixture")
      ),
      options = list(
        list(optionId = "allow-once", name = "Allow once", kind = "allow_once"),
        list(optionId = "allow-always", name = "Always allow", kind = "allow_always"),
        list(optionId = "reject-once", name = "Reject once", kind = "reject_once")
      )
    )
  ))
  permissions[[as.character(request_id)]] <<- key
  turn$permission_started <- TRUE
  turns[[key]] <<- turn
}

# Plan 201: FAKE_KIRO_V3_MCP=1 behaves like kiro-cli 3.8 (v3 engine): `sess_`
# ids, the whole server list in `_kiro/mcp/status`, and `_kiro/mcp/resetServer`
# (connecting, then connected after 0.6 s). A server named "broken" stays failed.
v3_mcp <- identical(Sys.getenv("FAKE_KIRO_V3_MCP"), "1")
mcp_state <- list()     # session id -> named character vector of statuses
mcp_resets <- list()    # session id -> list(name, at)
emit_mcp_status <- function(sid) {
  states <- mcp_state[[sid]]
  notify("_kiro/mcp/status", list(sessionId = sid, servers = unname(lapply(names(states), function(name) {
    entry <- list(name = name, status = states[[name]],
                  `_meta` = list(kiro = list(resource = list(krn = paste0("krn:session:", sid)))))
    if (identical(states[[name]], "connected")) {
      entry$tools <- list(list(name = "one", disabled = FALSE), list(name = "two", disabled = FALSE))
    }
    if (identical(states[[name]], "failed")) {
      entry$failedAuthorization <- FALSE
      entry$errorMessage <- paste0("spawn ", name, "-mcp ENOENT (see https://example.invalid/mcp?token=gate)")
    }
    entry
  }))))
}
advance_mcp <- function() {
  for (sid in names(mcp_resets)) {
    reset <- mcp_resets[[sid]]
    if (is.null(reset) || now() < reset$at) next
    mcp_state[[sid]][[reset$name]] <<- if (identical(reset$name, "broken")) "failed" else "connected"
    mcp_resets[[sid]] <<- NULL
    emit_mcp_status(sid)
  }
}

# Like kiro-cli 3.7.1: every attached MCP server is announced (often before the
# session/new or session/load response) once it has connected.
announce_servers <- function(sid) {
  for (name in session_servers[[sid]]) {
    notify("_kiro.dev/mcp/server_initialized", list(sessionId = sid, serverName = name))
  }
}

handle_message <- function(m) {
  method <- m$method %||% ""
  if (identical(method, "initialize")) {
    # OPT-015: remember the tool pins sent in clientCapabilities._meta.kiro.settings.
    initializes <<- initializes + 1L
    pins <- m$params$clientCapabilities[["_meta"]]$kiro$settings$toolSearch$neverDefer
    init_pins <<- if (is.null(pins)) "<none>" else paste(unlist(pins), collapse = ",")
    response(m$id, list(
      protocolVersion = 1L,
      agentCapabilities = list(),
      agentInfo = list(name = "fake-kiro", version = "3.1.0")
    ))
    return(invisible(NULL))
  }
  if (identical(method, "session/new")) {
    # Plan 189: FAKE_KIRO_REQUIRE_KEY=1 answers like a kiro-cli without a key.
    if (identical(Sys.getenv("FAKE_KIRO_REQUIRE_KEY"), "1") && !nzchar(Sys.getenv("KIRO_API_KEY"))) {
      send(list(jsonrpc = "2.0", id = m$id, error = list(code = -32000L, message = paste(
        "Authentication required. Not logged in. Set the KIRO_API_KEY environment",
        "variable or run kiro-cli login first."))))
      return(invisible(NULL))
    }
    sessions <<- sessions + 1L
    sid <- paste0(if (v3_mcp) "sess_fake-" else "session-", sessions)
    session_servers[[sid]] <<- vapply(m$params$mcpServers %||% list(),
                                      function(s) s$name %||% "?", character(1))
    if (v3_mcp) {
      names_now <- c(session_servers[[sid]], "broken")
      mcp_state[[sid]] <<- stats::setNames(c(rep("connected", length(names_now) - 1L), "failed"), names_now)
      emit_mcp_status(sid)
    } else {
      announce_servers(sid)
    }
    response(m$id, list(sessionId = sid))
    notify("_kiro.dev/commands/available", list(sessionId = sid, commands = list(
      list(name = "/compact", description = "Compact the conversation"),
      list(name = "/context", description = "Show context usage")
    )))
    return(invisible(NULL))
  }
  if (identical(method, "_kiro/mcp/resetServer")) {
    sid <- m$params$sessionId %||% ""
    name <- m$params$serverName %||% ""
    response(m$id, list(success = TRUE))
    if (v3_mcp && !is.null(mcp_state[[sid]]) && name %in% names(mcp_state[[sid]])) {
      mcp_state[[sid]][[name]] <<- "connecting"
      emit_mcp_status(sid)
      mcp_resets[[sid]] <<- list(name = name, at = now() + 0.6)
    }
    return(invisible(NULL))
  }
  if (identical(method, "session/load")) {
    sid <- m$params$sessionId %||% ""
    if (identical(sid, "missing")) {
      send(list(jsonrpc = "2.0", id = m$id,
                error = list(code = -32002L, message = "session not found")))
      return(invisible(NULL))
    }
    session_servers[[sid]] <<- vapply(m$params$mcpServers %||% list(),
                                      function(s) s$name %||% "?", character(1))
    announce_servers(sid)
    chunk <- function(kind, text) update(sid, list(sessionUpdate = kind,
      content = list(type = "text", text = text), `_meta` = list(kiro = list())))
    chunk("user_message_chunk", "Hello ")
    chunk("user_message_chunk", "Kiro")
    chunk("agent_thought_chunk", "thinking...")
    chunk("agent_message_chunk", "Hi! ")
    chunk("agent_message_chunk", "Reading.")
    update(sid, list(sessionUpdate = "tool_call", toolCallId = "t1", title = "Read a.txt",
                     kind = "read", rawInput = list(path = "a.txt")))
    update(sid, list(sessionUpdate = "tool_call_update", toolCallId = "t1",
                     status = "completed", rawOutput = list(items = list("body"))))
    update(sid, list(sessionUpdate = "tool_call", toolCallId = "t2", title = "Run cmd",
                     kind = "execute", rawInput = list(command = "false")))
    update(sid, list(sessionUpdate = "tool_call_update", toolCallId = "t2",
                     status = "failed", rawOutput = "exit 1"))
    chunk("agent_message_chunk", "Done. cwd=")
    chunk("agent_message_chunk", m$params$cwd %||% "")
    chunk("user_message_chunk", "Second question")
    chunk("agent_message_chunk", "Second answer")
    response(m$id, list(modes = list()))
    return(invisible(NULL))
  }
  if (identical(method, "session/prompt")) {
    text <- m$params$prompt[[1L]]$text %||% ""
    if (identical(text, "exit")) quit(save = "no", status = 17L)
    if (identical(text, "quota")) {
      # Same error shape as a real Kiro account-quota rejection (plan 175 spike).
      send(list(jsonrpc = "2.0", id = m$id, error = list(code = -32603L,
        message = "Internal error", data = "You have reached the limit for overages")))
      return(invisible(NULL))
    }
    key <- m$params$sessionId
    turns[[key]] <<- list(
      request_id = m$id, session_id = key, mode = text,
      next_at = now(), index = 0L, permission_started = FALSE
    )
    return(invisible(NULL))
  }
  if (identical(method, "session/cancel")) {
    key <- m$params$sessionId
    if (!is.null(turns[[key]])) finish_turn(key, "cancelled")
    return(invisible(NULL))
  }
  if (!is.null(m$id) && !is.null(permissions[[as.character(m$id)]])) {
    key <- permissions[[as.character(m$id)]]
    permissions[[as.character(m$id)]] <<- NULL
    turn <- turns[[key]]
    if (is.null(turn)) return(invisible(NULL))
    outcome <- m$result$outcome$outcome %||% "cancelled"
    option <- m$result$outcome$optionId %||% "cancelled"
    failed <- identical(outcome, "cancelled") || startsWith(option, "reject")
    update(key, list(
      sessionUpdate = "tool_call_update",
      toolCallId = paste0("tool-", key),
      status = if (failed) "failed" else "completed",
      content = list(list(
        type = "content",
        content = list(type = "text", text = paste0("permission:", option))
      ))
    ))
    finish_turn(key, if (identical(outcome, "cancelled")) "cancelled" else "end_turn")
  }
  invisible(NULL)
}

advance_turn <- function(key) {
  turn <- turns[[key]]
  if (is.null(turn) || now() < turn$next_at) return(invisible(NULL))
  mode <- turn$mode
  # Real kiro-cli announces a call as "pending" and asks for permission later
  # (or never). The card must not offer approval before the request exists.
  if (identical(mode, "late-permission")) {
    if (!isTRUE(turn$announced)) {
      update(key, list(
        sessionUpdate = "tool_call", toolCallId = paste0("tool-", key),
        title = "Run command", kind = "execute", status = "pending",
        rawInput = list(command = "printf fixture")
      ))
      turn$announced <- TRUE
      turn$next_at <- now() + 2
      turns[[key]] <<- turn
    } else if (!turn$permission_started) {
      start_permission(key, show_tool = FALSE)
    }
    return(invisible(NULL))
  }
  if (mode %in% c("approve", "deny", "permission-stop", "permission-only",
                  "auto-allow", "missing-approval")) {
    if (!turn$permission_started) {
      start_permission(key, show_tool = !identical(mode, "permission-only"))
    }
    return(invisible(NULL))
  }
  if (identical(mode, "tool")) {
    update(key, list(
      sessionUpdate = "tool_call", toolCallId = paste0("tool-", key),
      title = "Read file", kind = "read", status = "in_progress",
      rawInput = list(path = "fixture.txt")
    ))
    update(key, list(
      sessionUpdate = "tool_call_update", toolCallId = paste0("tool-", key),
      status = "completed",
      content = list(list(type = "content", content = list(type = "text", text = "fixture output")))
    ))
    finish_turn(key)
    return(invisible(NULL))
  }
  if (identical(mode, "ignore")) {
    for (method in c("_kiro.dev/commands/available", "_kiro.dev/mcp/server_initialized",
                     "_kiro.dev/metadata", "_kiro.dev/subagent/list_update")) {
      notify(method, list(sessionId = key, value = method))
    }
    update(key, list(
      sessionUpdate = "agent_message_chunk",
      content = list(type = "text", text = "extensions ignored")
    ))
    finish_turn(key)
    return(invisible(NULL))
  }
  if (identical(mode, "pinned-tools")) {
    update(key, list(sessionUpdate = "agent_message_chunk",
      content = list(type = "text", text = paste0("init=", initializes, " pins=", init_pins))))
    finish_turn(key)
    return(invisible(NULL))
  }
  if (identical(mode, "mcp-servers")) {
    update(key, list(sessionUpdate = "agent_message_chunk",
      content = list(type = "text", text = paste(session_servers[[key]], collapse = ","))))
    finish_turn(key)
    return(invisible(NULL))
  }
  if (identical(mode, "session-id")) {
    update(key, list(
      sessionUpdate = "agent_message_chunk",
      content = list(type = "text", text = key)
    ))
    finish_turn(key)
    return(invisible(NULL))
  }
  if (identical(mode, "stream") && turn$index == 0L) {
    update(key, list(
      sessionUpdate = "agent_thought_chunk",
      content = list(type = "text", text = "thinking now")
    ))
  }
  turn$index <- turn$index + 1L
  text <- if (identical(mode, "stream")) {
    sprintf("[c%02d@%.3f]", turn$index, now())
  } else {
    paste0(mode, "-", turn$index)
  }
  update(key, list(
    sessionUpdate = "agent_message_chunk",
    content = list(type = "text", text = text)
  ))
  limit <- if (identical(mode, "long")) 100L else if (identical(mode, "stream")) 5L else 3L
  if (turn$index >= limit) {
    if (identical(mode, "stream")) {
      turn$next_at <- now() + 0.2
      turn$mode <- "stream-finish"
      turns[[key]] <<- turn
    } else {
      finish_turn(key)
    }
    return(invisible(NULL))
  }
  turn$next_at <- now() + if (identical(mode, "stream")) 0.2 else 0.05
  turns[[key]] <<- turn
  invisible(NULL)
}

repeat {
  repeat {
    message <- try_msg()
    if (is.null(message)) break
    handle_message(message)
  }
  advance_mcp()
  for (key in names(turns)) {
    turn <- turns[[key]]
    if (!is.null(turn) && identical(turn$mode, "stream-finish") && now() >= turn$next_at) {
      finish_turn(key)
    } else {
      advance_turn(key)
    }
  }
  Sys.sleep(0.005)
}

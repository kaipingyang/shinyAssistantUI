# Demo Kiro ACP peer for tools/screenshots/make_screenshots.R.
#
# Same ACP JSON-RPC 2.0 stdio protocol (one message per line) and message shapes
# as tests/testthat/fixtures/fake_kiro_peer.R, but with readable, synthetic
# tutorial content. Local only: no network, no model, no credentials.
#
# Prompts (substring, case-insensitive):
#   "test"  -> announces a "Run command" tool, asks for permission, then shows a
#              synthetic test summary (allow) or a short refusal (reject)
#   other   -> a short streamed markdown answer with one completed Read tool
con_in <- file("stdin", open = "r", blocking = FALSE)
`%||%` <- function(x, y) if (is.null(x)) y else x
send <- function(x) {
  cat(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null"), "\n", sep = "")
  flush(stdout())
}
response <- function(id, result) send(list(jsonrpc = "2.0", id = id, result = result))
notify <- function(method, params) send(list(jsonrpc = "2.0", method = method, params = params))
update <- function(sid, value) notify("session/update", list(sessionId = sid, update = value))
now <- function() as.numeric(Sys.time())

pending_lines <- character()
try_msg <- function() {
  if (!length(pending_lines)) pending_lines <<- readLines(con_in, warn = FALSE)
  if (!length(pending_lines)) return(NULL)
  line <- pending_lines[[1L]]
  pending_lines <<- pending_lines[-1L]
  jsonlite::fromJSON(line, simplifyVector = FALSE)
}

text_update <- function(kind, text) list(sessionUpdate = kind, content = list(type = "text", text = text))
# Split a text into small streamed chunks (2-3 words each).
chunks <- function(text, kind = "agent_message_chunk") {
  words <- strsplit(text, "(?<= )", perl = TRUE)[[1L]]
  groups <- split(words, ceiling(seq_along(words) / 3))
  lapply(groups, function(g) list(type = "update", value = text_update(kind, paste(g, collapse = ""))))
}

commands <- list(
  list(name = "/compact", description = "Compact the conversation"),
  list(name = "/context", description = "Show context usage"),
  list(name = "/tools", description = "List the tools available to the agent"),
  list(name = "/usage", description = "Show credits used in this session")
)

test_output <- paste(
  "v | OK F W S | Context",
  "v |  12       | clean_sales",
  "v |  18       | summarise_region",
  "v |  12       | forecast_helpers",
  "",
  "== Results ==========================",
  "[ FAIL 0 | WARN 0 | SKIP 0 | PASS 42 ]", sep = "\n")

script_for <- function(text, sid) {
  tool_id <- paste0("tool-", sid, "-", sample.int(1e6, 1L))
  if (grepl("test", text, ignore.case = TRUE)) {
    return(c(
      chunks("I'll run the package tests to see where things stand.", "agent_message_chunk"),
      list(list(type = "update", value = list(
        sessionUpdate = "tool_call", toolCallId = tool_id, title = "Run command",
        kind = "execute", status = "pending",
        rawInput = list(command = "Rscript -e 'testthat::test_local()'")))),
      list(list(type = "permission", tool_id = tool_id,
                command = "Rscript -e 'testthat::test_local()'",
                output = test_output,
                after = c(chunks(paste(
                  "All **42 tests pass** across `clean_sales`, `summarise_region` and",
                  "`forecast_helpers`. Nothing needs fixing right now.")),
                  list(list(type = "finish")))))
    ))
  }
  c(
    list(list(type = "update", value = text_update("agent_thought_chunk",
      "The user wants an overview of the sales data; read the file header first."))),
    chunks("Let me look at the data file first.\n\n"),
    list(list(type = "update", value = list(
      sessionUpdate = "tool_call", toolCallId = tool_id, title = "Read data/sales.csv",
      kind = "read", status = "in_progress", rawInput = list(path = "data/sales.csv")))),
    list(list(type = "update", value = list(
      sessionUpdate = "tool_call_update", toolCallId = tool_id, status = "completed",
      content = list(list(type = "content", content = list(type = "text", text = paste(
        "region,month,units,revenue", "North,2026-01,412,18540", "South,2026-01,388,17460",
        "East,2026-01,295,13275", "West,2026-01,350,15750", sep = "\n"))))))),
    chunks(paste(
      "The file has **4 regions** and monthly rows from January onwards.\n\n",
      "| Region | Units | Revenue |\n|---|---:|---:|\n| North | 412 | 18,540 |\n",
      "| South | 388 | 17,460 |\n| East | 295 | 13,275 |\n| West | 350 | 15,750 |\n\n",
      "North leads on both units and revenue.")),
    list(list(type = "finish"))
  )
}

turns <- list()
permissions <- list()
sessions <- 0L
next_request_id <- 1000L

finish_turn <- function(key, stop_reason = "end_turn") {
  turn <- turns[[key]]
  if (is.null(turn)) return(invisible(NULL))
  response(turn$request_id, list(stopReason = stop_reason))
  turns[[key]] <<- NULL
}

replay_history <- function(sid) {
  u <- function(t) update(sid, text_update("user_message_chunk", t))
  a <- function(t) update(sid, text_update("agent_message_chunk", t))
  u("How many rows are in the sales file?")
  a("I'll check the file.\n\n")
  update(sid, list(sessionUpdate = "tool_call", toolCallId = "hist-read", title = "Read data/sales.csv",
                   kind = "read", rawInput = list(path = "data/sales.csv")))
  update(sid, list(sessionUpdate = "tool_call_update", toolCallId = "hist-read",
                   status = "completed", rawOutput = list(items = list("region,month,units,revenue"))))
  a("`data/sales.csv` has **1,248 rows** and 4 columns.")
}

handle_message <- function(m) {
  method <- m$method %||% ""
  if (identical(method, "initialize")) {
    response(m$id, list(protocolVersion = 1L, agentCapabilities = list(),
                        agentInfo = list(name = "demo-kiro", version = "3.1.0")))
    return(invisible(NULL))
  }
  if (identical(method, "session/new")) {
    sessions <<- sessions + 1L
    sid <- paste0("demo-session-", sessions)
    response(m$id, list(sessionId = sid))
    notify("_kiro.dev/commands/available", list(sessionId = sid, commands = commands))
    return(invisible(NULL))
  }
  if (identical(method, "session/load")) {
    sid <- m$params$sessionId %||% ""
    replay_history(sid)
    response(m$id, list(modes = list()))
    notify("_kiro.dev/commands/available", list(sessionId = sid, commands = commands))
    return(invisible(NULL))
  }
  if (identical(method, "session/prompt")) {
    text <- m$params$prompt[[1L]]$text %||% ""
    key <- m$params$sessionId
    turns[[key]] <<- list(request_id = m$id, sid = key, steps = script_for(text, key),
                          next_at = now(), waiting = FALSE)
    return(invisible(NULL))
  }
  if (identical(method, "session/cancel")) {
    key <- m$params$sessionId
    if (!is.null(turns[[key]])) finish_turn(key, "cancelled")
    return(invisible(NULL))
  }
  if (!is.null(m$id) && !is.null(permissions[[as.character(m$id)]])) {
    entry <- permissions[[as.character(m$id)]]
    permissions[[as.character(m$id)]] <<- NULL
    key <- entry$key
    turn <- turns[[key]]
    if (is.null(turn)) return(invisible(NULL))
    outcome <- m$result$outcome$outcome %||% "cancelled"
    option <- m$result$outcome$optionId %||% "cancelled"
    failed <- identical(outcome, "cancelled") || startsWith(option, "reject")
    update(key, list(
      sessionUpdate = "tool_call_update", toolCallId = entry$tool_id,
      status = if (failed) "failed" else "completed",
      content = list(list(type = "content", content = list(
        type = "text", text = if (failed) "The user declined this command." else entry$output)))
    ))
    if (identical(outcome, "cancelled")) return(finish_turn(key, "cancelled"))
    turn$steps <- if (failed) c(chunks("Understood, I won't run the tests."), list(list(type = "finish")))
                  else entry$after
    turn$waiting <- FALSE
    turn$next_at <- now() + 0.1
    turns[[key]] <<- turn
  }
  invisible(NULL)
}

advance_turn <- function(key) {
  turn <- turns[[key]]
  if (is.null(turn) || isTRUE(turn$waiting) || now() < turn$next_at) return(invisible(NULL))
  if (!length(turn$steps)) return(finish_turn(key))
  step <- turn$steps[[1L]]
  turn$steps <- turn$steps[-1L]
  if (identical(step$type, "finish")) return(finish_turn(key))
  if (identical(step$type, "update")) update(key, step$value)
  if (identical(step$type, "permission")) {
    request_id <- next_request_id
    next_request_id <<- next_request_id + 1L
    send(list(jsonrpc = "2.0", id = request_id, method = "session/request_permission",
      params = list(
        sessionId = key,
        toolCall = list(toolCallId = step$tool_id, title = "Run command", kind = "execute",
                        rawInput = list(command = step$command)),
        options = list(
          list(optionId = "allow-once", name = "Allow once", kind = "allow_once"),
          list(optionId = "allow-always", name = "Always allow", kind = "allow_always"),
          list(optionId = "reject-once", name = "Reject once", kind = "reject_once")))))
    permissions[[as.character(request_id)]] <<- list(key = key, tool_id = step$tool_id,
                                                      output = step$output, after = step$after)
    turn$waiting <- TRUE
  }
  turn$next_at <- now() + 0.06
  turns[[key]] <<- turn
  invisible(NULL)
}

repeat {
  repeat {
    message <- try_msg()
    if (is.null(message)) break
    handle_message(message)
  }
  for (key in names(turns)) advance_turn(key)
  Sys.sleep(0.01)
}

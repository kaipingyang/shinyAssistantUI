# Demo Claude Code CLI peer for tools/screenshots/make_screenshots.R.
#
# Speaks the same stream-json protocol as tests/verify/fixtures/backend_latency_peer.R
# (control_request/control_response, stream_event deltas, result) and the tool_use /
# tool_result shapes of tests/verify/fixtures/claude_handler_stream.py, with readable
# synthetic tutorial content. Local only: no network, no model, tools never execute.
args <- commandArgs(trailingOnly = TRUE)
if ("--version" %in% args) {
  cat("2.1.0 (screenshot demo peer, not Claude Code)\n")
  quit(save = "no")
}
`%||%` <- function(x, y) if (is.null(x)) y else x
session <- "0b7e6a52-2f43-4c1e-9a65-3d1f5f2c8a10"
send <- function(x) {
  cat(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null", digits = NA), "\n", sep = "")
  flush(stdout())
}
empty_object <- function() structure(list(), names = character())
turn <- 0L
event <- function(value) send(list(type = "stream_event", uuid = sprintf("demo-event-%d", turn),
                                   session_id = session, event = value))
stream_text <- function(index, text, pause = 0.05) {
  event(list(type = "content_block_start", index = index,
             content_block = list(type = "text", text = "")))
  words <- strsplit(text, "(?<= )", perl = TRUE)[[1L]]
  for (g in split(words, ceiling(seq_along(words) / 3))) {
    event(list(type = "content_block_delta", index = index,
               delta = list(type = "text_delta", text = paste(g, collapse = ""))))
    Sys.sleep(pause)
  }
  event(list(type = "content_block_stop", index = index))
  # As the real CLI (and backend_latency_peer.R) does: the complete assistant
  # message follows its streamed block.
  send(list(type = "assistant", session_id = session, uuid = sprintf("demo-assistant-%d-%d", turn, index),
            message = list(role = "assistant", model = "demo",
                           content = list(list(type = "text", text = text)))))
  text
}
tool <- function(index, id, name, input, result, delay = 0.3) {
  event(list(type = "content_block_start", index = index,
             content_block = list(type = "tool_use", id = id, name = name)))
  event(list(type = "content_block_delta", index = index, delta = list(
    type = "input_json_delta",
    partial_json = as.character(jsonlite::toJSON(input, auto_unbox = TRUE)))))
  event(list(type = "content_block_stop", index = index))
  Sys.sleep(delay)
  send(list(type = "user", session_id = session, message = list(role = "user", content = list(list(
    type = "tool_result", tool_use_id = id, content = result, is_error = FALSE)))))
}

summarise_src <- paste(
  "summarise_region <- function(sales) {",
  "  sales |>",
  "    dplyr::group_by(region) |>",
  "    dplyr::summarise(units = sum(units), revenue = sum(revenue))",
  "}", sep = "\n")
test_out <- paste(
  "v | OK F W S | Context",
  "v |  12       | clean_sales",
  "v |  18       | summarise_region",
  "v |  12       | forecast_helpers",
  "",
  "== Results ==========================",
  "[ FAIL 0 | WARN 0 | SKIP 0 | PASS 42 ]", sep = "\n")

run_turn <- function() {
  turn <<- turn + 1L
  texts <- character()
  texts <- c(texts, stream_text(0L, "I'll read the summary helper and then run the tests."))
  tool(1L, sprintf("toolu_demo_read_%d", turn), "Read",
       list(file_path = "R/summarise.R"), summarise_src, delay = 0.4)
  tool(2L, sprintf("toolu_demo_bash_%d", turn), "Bash",
       list(command = "Rscript -e 'testthat::test_local()'",
            description = "Run the package tests"), test_out, delay = 2.5)
  texts <- c(texts, stream_text(3L, paste(
    "`summarise_region()` groups by region and sums units and revenue.",
    "All **42 tests pass**, so the helper is behaving as expected.\n\n",
    "Next steps you could take:\n\n",
    "1. Add a test for empty input.\n",
    "2. Document the `revenue` column units.")))
  event(list(type = "message_delta", delta = list(stop_reason = "end_turn")))
  send(list(type = "result", subtype = "success", session_id = session, is_error = FALSE,
            num_turns = 1L, duration_ms = 4200L, duration_api_ms = 3900L, total_cost_usd = 0,
            usage = list(input_tokens = 18400L, output_tokens = 420L),
            stop_reason = "end_turn", result = texts[[length(texts)]]))  # like the CLI: last text
}

handle <- function(m) {
  if (identical(m$type, "control_request")) {
    subtype <- m$request$subtype %||% ""
    response <- empty_object()
    if (identical(subtype, "initialize")) {
      response <- list(
        commands = list(
          list(name = "review-changes", description = "Review the uncommitted changes",
               argumentHint = ""),
          list(name = "write-tests", description = "Draft testthat tests for a function",
               argumentHint = "<function>"),
          list(name = "explain-code", description = "Explain the selected code",
               argumentHint = "")),
        models = list(), output_styles = list())
    } else if (identical(subtype, "get_context_usage")) {
      response <- list(totalTokens = 18820L, rawMaxTokens = 200000L)
    }
    send(list(type = "control_response", response = list(
      subtype = "success", request_id = m$request_id, response = response)))
  } else if (identical(m$type, "user")) {
    run_turn()
  }
}

con <- file("stdin", open = "r")
repeat {
  line <- readLines(con, n = 1L, warn = FALSE)
  if (!length(line)) break
  if (!nzchar(trimws(line))) next
  msg <- tryCatch(jsonlite::fromJSON(line, simplifyVector = FALSE), error = function(e) NULL)
  if (!is.null(msg)) handle(msg)
}

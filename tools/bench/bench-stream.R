# Replays a synthetic Claude CLI message stream through the real foreground
# turn of make_claude_handler() with a fake client (no CLI, no model calls).
# Runs against an installed shinyAssistantUI in `lib`.
#
#   Rscript tools/bench/bench-stream.R <lib> [n_messages] [reps] [rprof_out] [text]
#
# `text` = "match" (default): each AssistantMessage repeats the text its
# deltas streamed, as the CLI does. "mismatch": the message text differs from
# the stream (the worst case for the terminal-suffix check).
args <- commandArgs(trailingOnly = TRUE)
lib <- args[[1]]
n_target <- if (length(args) > 1) as.integer(args[[2]]) else 5000L
reps <- if (length(args) > 2) as.integer(args[[3]]) else 3L
rprof_out <- if (length(args) > 3 && nzchar(args[[4]])) args[[4]] else NULL
text_mode <- if (length(args) > 4) args[[5]] else "match"
library(shinyAssistantUI, lib.loc = lib)
sdk <- asNamespace("ClaudeAgentSDK")
set.seed(7)
words <- c("the", "function", "returns", "value", "index", "list", "for", "table")
filler <- function(n) paste(sample(words, max(1L, n %/% 6L), replace = TRUE), collapse = " ")
session <- "bench-session"
stream <- function(event) ClaudeAgentSDK::StreamEvent(uuid = "s", session_id = session, event = event)

build_stream <- function(n_target) {
  out <- vector("list", n_target + 64L)
  n <- 0L
  push <- function(x) { n <<- n + 1L; out[[n]] <<- x }
  step <- 0L
  while (n < n_target) {
    step <- step + 1L
    push(stream(list(type = "content_block_start", index = 0L,
                     content_block = list(type = "text", text = ""))))
    deltas <- vapply(1:25, function(k) filler(24), "")
    for (k in 1:25) push(stream(list(type = "content_block_delta", index = 0L,
                                     delta = list(type = "text_delta", text = deltas[[k]]))))
    push(stream(list(type = "content_block_stop", index = 0L)))
    tid <- sprintf("toolu_%05d", step)
    tool <- if (step %% 3L) "Bash" else "Read"
    input <- if (tool == "Bash") list(command = "ls -la", description = filler(40)) else
      list(file_path = sprintf("/work/project/R/f%03d.R", step))
    json <- as.character(jsonlite::toJSON(input, auto_unbox = TRUE))
    push(stream(list(type = "content_block_start", index = 1L,
                     content_block = list(type = "tool_use", id = tid, name = tool, input = list()))))
    cuts <- unique(c(0L, sort(sample(nchar(json), 4L)), nchar(json)))
    for (k in seq_len(length(cuts) - 1L)) push(stream(list(
      type = "content_block_delta", index = 1L,
      delta = list(type = "input_json_delta",
                   partial_json = substr(json, cuts[[k]] + 1L, cuts[[k + 1L]])))))
    push(stream(list(type = "content_block_stop", index = 1L)))
    push(ClaudeAgentSDK::AssistantMessage(
      content = list(ClaudeAgentSDK::TextBlock(
        if (identical(text_mode, "mismatch")) filler(600) else paste(deltas, collapse = "")),
                     ClaudeAgentSDK::ToolUseBlock(id = tid, name = tool, input = input)),
      model = "claude-model", session_id = session, uuid = sprintf("a-%05d", step)))
    if (step %% 10L == 0L) {
      push(ClaudeAgentSDK::TaskStartedMessage(
        subtype = "task_started", data = list(task_type = "local_bash"),
        task_id = sprintf("task-%05d", step), description = filler(30),
        uuid = "t", session_id = session, tool_use_id = tid, task_type = "local_bash"))
      push(ClaudeAgentSDK::TaskProgressMessage(
        subtype = "task_progress", data = list(), task_id = sprintf("task-%05d", step),
        description = filler(30), usage = list(), uuid = "t", session_id = session,
        last_tool_name = "Bash"))
      push(ClaudeAgentSDK::SystemMessage(subtype = "background_tasks_changed", data = list(
        tasks = list(list(task_id = sprintf("task-%05d", step), task_type = "local_bash",
                          description = "x")))))
    }
    lines <- min(4000L, as.integer(stats::rlnorm(1, log(150), 1.3)))
    output <- paste(sprintf("%6d\t%s", seq_len(lines), vapply(seq_len(lines), function(i)
      filler(80), "")), collapse = "\n")
    push(ClaudeAgentSDK::UserMessage(
      content = list(ClaudeAgentSDK::ToolResultBlock(tool_use_id = tid, content = output,
                                                     is_error = FALSE)),
      uuid = sprintf("u-%05d", step),
      tool_use_result = if (tool == "Bash") list(stdout = output, stderr = "",
                                                 interrupted = FALSE) else NULL))
  }
  push(ClaudeAgentSDK::AssistantMessage(content = list(ClaudeAgentSDK::TextBlock(filler(300))),
                                        model = "claude-model", session_id = session,
                                        uuid = "a-final"))
  push(ClaudeAgentSDK::ResultMessage(subtype = "success", duration_ms = 1, duration_api_ms = 1,
                                     is_error = FALSE, num_turns = 1, session_id = session))
  out[seq_len(n)]
}

messages <- build_stream(n_target)
cat(sprintf("package %s; text %s; stream: %d messages, %.1f MB of tool output\n",
            format(packageVersion("shinyAssistantUI", lib.loc = lib)), text_mode, length(messages),
            sum(vapply(messages, function(m) if (inherits(m, "UserMessage"))
              nchar(m$content[[1]]$content, "bytes") else 0, 0)) / 1024^2))

run_once <- function(messages, chunk_size = 64L) {
  env <- environment()
  state <- new.env(parent = emptyenv())
  state$queue_at <- 1L
  state$n_chunks <- 0L; state$n_tools <- 0L; state$n_results <- 0L; state$n_tasks <- 0L
  state$settled <- FALSE
  client <- new.env(parent = emptyenv())
  client$connect <- function() invisible(NULL)
  client$disconnect <- function() invisible(NULL)
  client$send <- function(content) invisible(NULL)
  client$interrupt <- function() invisible(NULL)
  # The CLI delivers messages in bursts; hand out `chunk_size` per poll.
  client$poll_messages <- function() {
    from <- state$queue_at
    if (from > length(messages)) return(list())
    to <- min(length(messages), from + chunk_size - 1L)
    state$queue_at <- to + 1L
    messages[from:to]
  }
  testthat::local_mocked_bindings(
    .new_claude_options = function(...) list(...),
    .new_claude_client = function(options) list2env(as.list(client, all.names = TRUE),
                                                     parent = emptyenv()),
    .package = "shinyAssistantUI", .env = env)
  handler <- make_claude_handler(session_map_path = tempfile(fileext = ".rds"))
  on.exit(attr(handler, "cleanup")(), add = TRUE)
  loop <- later::global_loop()
  started <- proc.time()[["elapsed"]]
  later::with_loop(loop, {
    promise <- handler(
      message = "bench", thread_id = "bench-thread", attachments = list(),
      on_chunk = function(text) state$n_chunks <- state$n_chunks + 1L,
      on_done = function() invisible(NULL),
      on_error = function(message) stop("bench error: ", message),
      on_tool_call = function(...) state$n_tools <- state$n_tools + 1L,
      on_tool_result = function(...) state$n_results <- state$n_results + 1L,
      on_thinking = function(...) invisible(NULL),
      on_task = function(...) state$n_tasks <- state$n_tasks + 1L,
      is_cancelled = function() FALSE,
      wait_for_approval = function(...) promises::promise(function(resolve, reject) NULL))
    promises::then(promise, function(value) state$settled <- TRUE,
                   function(error) { state$error <- conditionMessage(error); state$settled <- TRUE })
  })
  deadline <- started + 600
  while (!isTRUE(state$settled)) {
    later::run_now(0.001, all = FALSE, loop = loop)
    if (proc.time()[["elapsed"]] > deadline) stop("stream bench did not settle")
  }
  if (!is.null(state$error)) stop(state$error)
  list(elapsed = proc.time()[["elapsed"]] - started, chunks = state$n_chunks,
       tools = state$n_tools, results = state$n_results, tasks = state$n_tasks)
}

warm <- run_once(c(messages[1:200], utils::tail(messages, 2L)))
first <- run_once(messages)
cat(sprintf("first run: %.2f s\n", first$elapsed))
cat(sprintf("callbacks: %d chunks, %d tool calls, %d tool results, %d task events\n",
            first$chunks, first$tools, first$results, first$tasks))
if (!is.null(rprof_out)) {
  Rprof(rprof_out, interval = 0.01)
  run_once(messages)
  Rprof(NULL)
}
m <- bench::mark(run_once(messages), iterations = reps, check = FALSE, filter_gc = FALSE)
cat(sprintf("stream replay: median %.3f s (%.0f us/msg), mem_alloc %.1f MB, n_gc %d\n",
            as.numeric(m$median), 1e6 * as.numeric(m$median) / length(messages),
            as.numeric(m$mem_alloc) / 1024^2, sum(m$n_gc)))

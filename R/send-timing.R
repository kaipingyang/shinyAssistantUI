# 0.5.9.9003: per-stage latency of one Claude send, written as one
# `send_timing` diagnostics row. Built from the run stages the turn already
# emits (`emit_run_phase()`), plus the first CLI message and the first
# assistant text/tool delta; no timers. The schema only has non-negative
# integers and enums, so "missing" is 0 plus an enum flag (`tokenSeen`,
# `cliVersion` = 0 when the init message carried no version). 0.5.9.9015:
# `prewarmed` = the send used a client a warmup connected (or joined one still
# connecting).

.send_timing_stages <- c("model-switch", "cold-connect", "consumer-acquire",
                         "sending", "awaiting-model")

.send_timing_ms <- function(from, to) {
  if (is.null(from) || is.null(to)) return(0)
  value <- round((to - from) * 1000)
  if (length(value) != 1L || !is.finite(value) || value < 0) return(0)
  as.numeric(min(2^53 - 1, value))
}

# "2.1.355" -> 2001355 (major * 1e6 + minor * 1e3 + patch); 0 when unknown.
.send_timing_version_code <- function(version) {
  if (!is.character(version) || length(version) != 1L || is.na(version)) return(0)
  parts <- regmatches(version, regexec("^(\\d+)\\.(\\d+)\\.(\\d+)", version))[[1L]]
  if (length(parts) != 4L) return(0)
  nums <- as.numeric(parts[-1L])
  if (any(nums >= 1000)) return(0)
  nums[[1L]] * 1e6 + nums[[2L]] * 1e3 + nums[[3L]]
}

.send_timing_parented <- function(msg) {
  parent <- msg[["parent_tool_use_id"]]
  !is.null(parent) && length(parent) > 0L && !is.na(parent[[1L]]) &&
    nzchar(as.character(parent[[1L]]))
}

# First assistant output of the top-level turn: a text/tool-argument delta, a
# tool_use block start, or a complete AssistantMessage with text or a tool call.
.send_timing_is_token <- function(msg) {
  if (.send_timing_parented(msg)) return(FALSE)
  if (inherits(msg, "StreamEvent")) {
    evt <- msg$event
    if (!is.list(evt)) return(FALSE)
    type <- evt[["type"]]
    if (identical(type, "content_block_delta")) {
      delta <- evt[["delta"]]
      return(is.list(delta) &&
        isTRUE(delta[["type"]] %in% c("text_delta", "input_json_delta")))
    }
    if (identical(type, "content_block_start")) {
      return(identical(evt[["content_block"]][["type"]], "tool_use"))
    }
    return(FALSE)
  }
  if (inherits(msg, "AssistantMessage")) {
    blocks <- msg$content
    if (!is.list(blocks)) return(FALSE)
    return(any(vapply(blocks, function(block) {
      inherits(block, c("TextBlock", "ToolUseBlock"))
    }, logical(1))))
  }
  FALSE
}

.send_timing_cli_version <- function(msg) {
  if (!inherits(msg, "SystemMessage") || !identical(msg$subtype, "init")) return(NULL)
  data <- msg$data
  version <- if (is.list(data)) data[["claude_code_version"]] else NULL
  if (is.character(version) && length(version) == 1L) version else NULL
}

.new_send_timing <- function(now = function() proc.time()[["elapsed"]]) {
  marks <- list()
  first_event <- NULL
  first_token <- NULL
  cli_version <- NULL
  reported <- FALSE

  mark <- function(stage) {
    if (stage %in% .send_timing_stages && is.null(marks[[stage]])) marks[[stage]] <<- now()
    invisible(NULL)
  }
  # Returns TRUE the first time a token is seen (caller emits the row then).
  observe <- function(msg) {
    at <- now()
    if (is.null(first_event)) first_event <<- at
    version <- .send_timing_cli_version(msg)
    if (!is.null(version)) cli_version <<- version
    if (is.null(first_token) && .send_timing_is_token(msg)) {
      first_token <<- at
      return(TRUE)
    }
    FALSE
  }
  # Each stage lasts until the next stage that was reached (or now).
  stage_ms <- function(stage, at) {
    from <- marks[[stage]]
    if (is.null(from)) return(0)
    later_stages <- .send_timing_stages[seq_along(.send_timing_stages) >
                                          match(stage, .send_timing_stages)]
    to <- at
    for (next_stage in later_stages) {
      if (!is.null(marks[[next_stage]])) { to <- marks[[next_stage]]; break }
    }
    .send_timing_ms(from, to)
  }
  metrics <- function(thread_id, reused_client, resumed, prewarmed = FALSE) {
    at <- now()
    sent <- marks[["sending"]]
    list(
      queuedMs = 0,
      modelSwitchMs = stage_ms("model-switch", at),
      coldConnectMs = stage_ms("cold-connect", at),
      consumerAcquireMs = stage_ms("consumer-acquire", at),
      sendingMs = stage_ms("sending", at),
      firstEventMs = if (is.null(sent)) 0 else .send_timing_ms(sent, first_event),
      firstTokenMs = if (is.null(sent)) 0 else .send_timing_ms(sent, first_token),
      tokenSeen = if (is.null(first_token)) "false" else "true",
      reusedClient = if (isTRUE(reused_client)) "true" else "false",
      resumed = if (isTRUE(resumed)) "true" else "false",
      prewarmed = if (isTRUE(prewarmed)) "true" else "false",
      cliVersion = .send_timing_version_code(cli_version),
      threadKey = .claude_short_key(thread_id) %||% 0
    )
  }
  # Returns the metrics once; NULL after the row was taken.
  take <- function(thread_id, reused_client, resumed, prewarmed = FALSE) {
    if (reported) return(NULL)
    reported <<- TRUE
    metrics(thread_id, reused_client, resumed, prewarmed)
  }
  list(mark = mark, observe = observe, take = take,
       reported = function() reported)
}

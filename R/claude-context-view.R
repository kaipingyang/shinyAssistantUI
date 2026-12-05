# Plan 199 (OPT-038 step 5): structured context usage for the inspector's
# Context tab. Same CLI request as /context (get_context_usage_async), but the
# browser gets numbers instead of markdown. File paths are reduced to their
# base names.

.context_number <- function(value) {
  if (is.null(value) || length(value) != 1L || is.list(value)) return(NULL)
  number <- suppressWarnings(as.numeric(value))
  if (is.na(number) || !is.finite(number)) NULL else number
}
.context_string <- function(value) {
  if (is.character(value) && length(value) == 1L && !is.na(value) && nzchar(value)) value else NULL
}
.context_color <- function(value) {
  value <- .context_string(value)
  # CLI theme names (e.g. "promptBorder") or hex colours only; never CSS text.
  if (is.null(value) || !grepl("^(#[0-9A-Fa-f]{3,8}|[A-Za-z_]{1,40})$", value)) NULL else value
}

#' Browser view of one CLI `get_context_usage` response (pure).
#' @noRd
.claude_context_view <- function(usage) {
  if (!is.list(usage)) return(NULL)
  field <- function(...) .context_usage_field(usage, ...)
  categories <- lapply(.context_records(field("categories")), function(record) {
    name <- .context_string(.context_record_field(record, c("name", "category", "type")))
    tokens <- .context_number(.context_record_field(record, c("tokens", "tokenCount", "token_count", "value")))
    if (is.null(name) || is.null(tokens)) return(NULL)
    list(name = name, tokens = tokens,
         kind = .context_string(.context_record_field(record, c("kind"))),
         color = .context_color(.context_record_field(record, c("color"))))
  })
  categories <- Filter(Negate(is.null), categories)
  breakdown_source <- field("messageBreakdown", "message_breakdown")
  breakdown <- list()
  if (is.list(breakdown_source)) {
    labels <- c(toolCallTokens = "Tool calls", toolResultTokens = "Tool results",
                attachmentTokens = "Attachments", assistantMessageTokens = "Assistant messages",
                userMessageTokens = "User messages")
    for (key in names(labels)) {
      tokens <- .context_number(breakdown_source[[key]])
      if (!is.null(tokens) && tokens > 0) breakdown[[length(breakdown) + 1L]] <- list(label = labels[[key]], tokens = tokens)
    }
  }
  memory <- lapply(.context_records(field("memoryFiles", "memory_files")), function(record) {
    path <- .context_string(.context_record_field(record, c("path", "name", "file")))
    tokens <- .context_number(.context_record_field(record, c("tokens", "tokenCount")))
    if (is.null(path)) return(NULL)
    list(name = basename(path), tokens = tokens)
  })
  skills <- field("skills")
  view <- list(
    model = .context_string(field("model")),
    totalTokens = .context_number(field("totalTokens", "total_tokens")),
    maxTokens = .context_number(field("rawMaxTokens", "raw_max_tokens") %||% field("maxTokens", "max_tokens")),
    percentage = .context_number(field("percentage")),
    autoCompact = list(
      enabled = isTRUE(field("isAutoCompactEnabled", "is_auto_compact_enabled")),
      threshold = .context_number(field("autoCompactThreshold", "auto_compact_threshold"))
    ),
    categories = categories,
    breakdown = breakdown,
    memoryFiles = Filter(Negate(is.null), memory),
    mcpToolCount = if (is.list(field("mcpTools", "mcp_tools"))) length(field("mcpTools", "mcp_tools")) else NULL,
    skillCount = if (is.list(skills)) .context_number(skills$includedSkills %||% skills$totalSkills) else NULL
  )
  view
}

#' Run `context_view` against `client`: ok(value = view) / err().
#' @noRd
.claude_run_context_view <- function(client, ok, err) {
  if (is.null(client)) {
    ok("No active session yet", value = list(view = NULL, connected = FALSE))
    return(invisible(NULL))
  }
  get_usage <- tryCatch(client$get_context_usage_async, error = function(error) NULL)
  if (!is.function(get_usage) || !all(c("on_fulfilled", "on_rejected") %in% names(formals(get_usage)))) {
    err("Update ClaudeAgentSDK (>= 0.2.5) and restart R to read context usage.")
    return(invisible(NULL))
  }
  get_usage(
    timeout_ms = 5000L,
    on_fulfilled = function(usage) tryCatch(
      ok("Context usage", value = list(view = .claude_context_view(usage), connected = TRUE)),
      error = function(error) NULL
    ),
    on_rejected = function(error) tryCatch(err(conditionMessage(error)), error = function(e) NULL)
  )
  invisible(NULL)
}

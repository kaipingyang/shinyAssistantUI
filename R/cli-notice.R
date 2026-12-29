# 0.5.9.9024: a turn the Claude CLI starts by itself after a background task
# notification (`<task-notification>` user record, hidden in the UI) gets a
# divider before its first assistant message. The raw notification text never
# reaches the page; only its summary, status and time do, as
# `metadata$custom$cliNotice` on that assistant message.

.CLI_NOTICE_SUMMARY_MAX <- 80L

.claude_is_task_notification_text <- function(text) {
  is.character(text) && length(text) == 1L && !is.na(text) &&
    grepl("^[\\t\\r\\n ]*<task-notification>", text, perl = TRUE)
}

.claude_notice_tag <- function(text, tag) {
  pattern <- sprintf("(?s)<%s>(.*?)</%s>", tag, tag)
  hit <- regmatches(text, regexec(pattern, text, perl = TRUE))[[1L]]
  if (length(hit) < 2L) return(NULL)
  value <- trimws(gsub("[[:space:]]+", " ", hit[[2L]]))
  # The CLI escapes the text (`&amp;`, `&quot;`); `&amp;` last.
  value <- gsub("&lt;", "<", value, fixed = TRUE)
  value <- gsub("&gt;", ">", value, fixed = TRUE)
  value <- gsub("&quot;", "\"", value, fixed = TRUE)
  value <- gsub("&#39;", "'", value, fixed = TRUE)
  value <- gsub("&amp;", "&", value, fixed = TRUE)
  if (!nzchar(value)) NULL else value
}

# Summary, status and time of one `<task-notification>` (NULL for other text).
.claude_cli_notice <- function(text, timestamp = NULL) {
  if (!.claude_is_task_notification_text(text)) return(NULL)
  notice <- list()
  summary <- .claude_notice_tag(text, "summary")
  if (!is.null(summary)) {
    if (nchar(summary) > .CLI_NOTICE_SUMMARY_MAX) {
      summary <- paste0(substr(summary, 1L, .CLI_NOTICE_SUMMARY_MAX - 1L), "\u2026")
    }
    notice$summary <- summary
  }
  status <- .claude_notice_tag(text, "status")
  if (!is.null(status) && grepl("^[A-Za-z_-]{1,32}$", status)) notice$status <- tolower(status)
  if (is.character(timestamp) && length(timestamp) == 1L && !is.na(timestamp) && nzchar(timestamp)) {
    notice$at <- timestamp
  }
  notice
}

# Several notifications before one CLI turn: the first summary is shown, with
# the number of the others.
.claude_merge_cli_notice <- function(pending, notice) {
  if (is.null(pending)) return(notice)
  pending$count <- (pending$count %||% 1L) + 1L
  if (is.null(pending$summary) && !is.null(notice$summary)) pending$summary <- notice$summary
  if (!is.null(notice$at)) pending$at <- notice$at
  pending
}

# Does a notification at this point start a turn by itself? Only when the
# previous turn had ended (nothing shown yet, or the last shown message is an
# assistant reply whose last part is text); a notification during a turn joins
# that turn.
.claude_notice_opens_turn <- function(result) {
  n <- length(result)
  if (!n) return(TRUE)
  last <- result[[n]]
  if (!identical(last$role, "assistant")) return(FALSE)
  parts <- last$content
  length(parts) > 0L && identical(parts[[length(parts)]]$type, "text")
}

# History index pages (`.claude_index_convert_units()`): uuids of hidden user
# records right before selected assistant records, so a notification that opens
# a turn is read with the page. Walks back over records that are not rendered
# and carry no tool result (at most `max_steps`).
.claude_index_notice_ids <- function(chain, chain_ids, selected_ids, max_steps = 6L) {
  if (!length(chain) || !length(selected_ids)) return(character())
  at <- match(selected_ids, chain_ids)
  at <- at[!is.na(at)]
  out <- character()
  for (p in at) {
    if (!identical(chain[[p]]$type, "assistant")) next
    q <- p - 1L
    steps <- 0L
    while (q >= 1L && steps < max_steps) {
      entry <- chain[[q]]
      if (isTRUE(entry$renderable) || length(entry$tool_results)) break
      if (identical(entry$type, "assistant")) break
      if (identical(entry$type, "user")) out <- c(out, entry$uuid)
      q <- q - 1L
      steps <- steps + 1L
    }
  }
  unique(out)
}

# LOCAL-018: live logs of background tasks in the Activity drawer and the
# background activity popover.
#
# What Claude Code 2.1.346 sends (recorded through ClaudeAgentSDK):
# * A background Bash call returns a tool result whose `tool_use_result` carries
#   `backgroundTaskId` and `backgroundOutputPath`
#   (`<tmp>/claude-<uid>/<project>/<session>/tasks/<task id>.output`). The CLI
#   appends the command's stdout/stderr there while it runs and a final
#   "[exited with code N]" line. `task_notification` repeats it as `output_file`.
#   Shells get no `task_progress`.
# * A background Agent's `tasks/<id>.output` is a symlink to its transcript;
#   it is never read here. Its tool calls and text arrive as AssistantMessage /
#   UserMessage frames with `parent_tool_use_id` = the Agent call, so the mini
#   log is built from those (`kind = "log"` task events, pushed, nothing stored
#   in R).
#
# The page asks for a shell's output tail while its row is open
# (`<id>_task_output` -> `<id>:task-output`). R reads only a path the CLI named
# for that task id, never a path supplied by the page.

.TASK_LOG_TEXT_MAX <- 160L
.TASK_OUTPUT_MAX_BYTES <- 65536L
.TASK_OUTPUT_MAX_LINES <- 400L
.TASK_OUTPUT_MAX_TASKS <- 64L

.task_log_scalar <- function(value) {
  if (is.null(value) || !length(value) || is.list(value)) return(NULL)
  value <- value[[1L]]
  if (is.na(value) || !nzchar(as.character(value))) NULL else as.character(value)
}

# One line, at most `max` characters, the end cut with an ellipsis.
.task_log_line <- function(text, max = .TASK_LOG_TEXT_MAX) {
  if (!is.character(text) || !length(text) || is.na(text[[1L]])) return("")
  text <- gsub("\\s+", " ", trimws(text[[1L]]), perl = TRUE)
  if (nchar(text) > max) text <- paste0(substring(text, 1L, max - 1L), "\u2026")
  text
}

# The argument that tells a person what a tool call does.
.claude_tool_brief <- function(name, input) {
  if (!is.list(input) || !length(input)) return("")
  keys <- switch(name %||% "",
    Bash = "command", BashOutput = "bash_id", KillShell = "shell_id",
    Read = , Write = , Edit = , MultiEdit = , NotebookEdit = c("file_path", "notebook_path"),
    Grep = , Glob = "pattern", WebFetch = "url", WebSearch = "query",
    Agent = , Task = c("description", "prompt"), Skill = "skill",
    character(0)
  )
  keys <- c(keys, "description", "command", "file_path", "path", "pattern", "query", "url")
  for (key in keys) {
    value <- .task_log_scalar(input[[key]])
    if (!is.null(value)) return(.task_log_line(value))
  }
  for (value in input) {
    value <- if (is.character(value)) .task_log_scalar(value) else NULL
    if (!is.null(value)) return(.task_log_line(value))
  }
  ""
}

.claude_tool_result_text <- function(content) {
  if (is.character(content)) return(paste(content, collapse = "\n"))
  if (!is.list(content)) return("")
  parts <- vapply(content, function(part) {
    if (is.list(part) && is.character(part$text) && length(part$text) == 1L) part$text else ""
  }, character(1))
  paste(parts[nzchar(parts)], collapse = "\n")
}

.edit_lines <- function(text) {
  if (!is.character(text) || length(text) != 1L || is.na(text) || !nzchar(text)) return(character())
  strsplit(sub("\n$", "", text), "\n", fixed = FALSE)[[1L]]
}

# Lines added / removed by replacing `old` with `new`: the parts outside the common
# leading and trailing lines (no LCS; inputs above 1 MB are counted whole).
.edit_line_counts <- function(old, new) {
  a <- .edit_lines(old); b <- .edit_lines(new)
  if (sum(nchar(a, type = "bytes")) + sum(nchar(b, type = "bytes")) > 1048576L) return(c(length(b), length(a)))
  start <- 0L
  while (start < length(a) && start < length(b) && identical(a[[start + 1L]], b[[start + 1L]])) start <- start + 1L
  end <- 0L
  while (end < length(a) - start && end < length(b) - start &&
         identical(a[[length(a) - end]], b[[length(b) - end]])) end <- end + 1L
  c(length(b) - start - end, length(a) - start - end)
}

# `path`, `added`, `removed` of an Edit / MultiEdit / Write / NotebookEdit call, or NULL.
.claude_edit_counts <- function(name, input) {
  if (!name %in% c("Edit", "MultiEdit", "Write", "NotebookEdit") || !is.list(input)) return(NULL)
  path <- .task_log_scalar(input$file_path) %||% .task_log_scalar(input$notebook_path)
  if (is.null(path) || nchar(path, type = "bytes") > 4096L) return(NULL)
  counts <- c(0, 0)
  text <- function(value) if (is.character(value) && length(value) == 1L && !is.na(value)) value else ""
  if (identical(name, "Edit")) {
    counts <- .edit_line_counts(text(input$old_string), text(input$new_string))
  } else if (identical(name, "MultiEdit") && is.list(input$edits)) {
    for (edit in input$edits) if (is.list(edit)) {
      counts <- counts + .edit_line_counts(text(edit$old_string), text(edit$new_string))
    }
  } else if (identical(name, "Write")) {
    counts <- c(length(.edit_lines(text(input$content))), 0)
  } else if (identical(name, "NotebookEdit")) {
    counts <- c(length(.edit_lines(text(input$new_source))), 0)
  }
  list(path = path, added = counts[[1L]], removed = counts[[2L]])
}

# The sub-agent's tool calls (AssistantMessage) and their results (UserMessage)
# as one `log` task event keyed by the Agent call, or NULL.
.claude_task_log_event <- function(message) {
  if (!inherits(message, "AssistantMessage") && !inherits(message, "UserMessage")) return(NULL)
  parent <- .task_log_scalar(message$parent_tool_use_id)
  if (is.null(parent)) return(NULL)
  content <- message$content
  if (!is.list(content)) return(NULL)
  entries <- list()
  for (block in content) {
    if (!is.list(block)) next
    if (inherits(block, "ToolUseBlock") || inherits(block, "ServerToolUseBlock")) {
      id <- .task_log_scalar(block$id)
      name <- .task_log_scalar(block$name)
      if (is.null(id) || is.null(name)) next
      entry <- list(id = id, type = "tool", name = name, detail = .claude_tool_brief(name, block$input))
      # 0.5.8.9020: file edits of a background agent go into the end-of-turn card
      # (path and +/- line counts from the call's own input; no file is read).
      if (!is.null(edit <- .claude_edit_counts(name, block$input))) entry <- c(entry, edit)
      entries[[length(entries) + 1L]] <- entry
    } else if (inherits(block, "ToolResultBlock")) {
      id <- .task_log_scalar(block$tool_use_id)
      if (is.null(id)) next
      failed <- isTRUE(block$is_error)
      entry <- list(id = id, type = "result", ok = !failed)
      if (!failed && grepl("^File created successfully", trimws(.claude_tool_result_text(block$content)))) {
        entry$created <- TRUE
      }
      if (failed) {
        text <- .claude_tool_result_text(block$content)
        first <- strsplit(text, "\n", fixed = TRUE)[[1L]]
        first <- first[nzchar(trimws(first))]
        # "Exit code 2" alone says little; show the line after it too.
        if (length(first) > 1L && grepl("^(Error: )?Exit code \\d+$", trimws(first[[1L]])))
          first <- paste(first[[1L]], first[[2L]], sep = ": ")
        if (length(first)) entry$detail <- .task_log_line(first[[1L]])
      }
      entries[[length(entries) + 1L]] <- entry
    }
  }
  if (!length(entries)) return(NULL)
  list(task_id = "", kind = "log", tool_use_id = parent, entries = entries)
}

# A task output path is only accepted when the CLI named it for that task:
# an absolute `.../tasks/<task id>.output`.
.claude_task_output_path_ok <- function(path, task_id) {
  path <- .task_log_scalar(path)
  task_id <- .task_log_scalar(task_id)
  if (is.null(path) || is.null(task_id) || !grepl("^[A-Za-z0-9_-]{1,64}$", task_id)) return(FALSE)
  if (!startsWith(path, "/") || grepl("(^|/)\\.\\.?(/|$)", path)) return(FALSE)
  identical(basename(path), paste0(task_id, ".output")) && identical(basename(dirname(path)), "tasks")
}

# Per thread: task id -> output file the CLI named (bounded, newest kept).
.new_claude_task_outputs <- function(max_tasks = .TASK_OUTPUT_MAX_TASKS) {
  paths <- new.env(parent = emptyenv())
  order <- character()
  remember <- function(task_id, path) {
    if (!.claude_task_output_path_ok(path, task_id)) return(invisible(FALSE))
    assign(task_id, path, envir = paths)
    order <<- c(setdiff(order, task_id), task_id)
    if (length(order) > max_tasks) {
      drop <- utils::head(order, length(order) - max_tasks)
      rm(list = drop, envir = paths)
      order <<- setdiff(order, drop)
    }
    invisible(TRUE)
  }
  observe <- function(message) {
    if (inherits(message, "UserMessage")) {
      result <- message$tool_use_result
      if (is.list(result)) {
        remember(.task_log_scalar(result$backgroundTaskId), .task_log_scalar(result$backgroundOutputPath))
      }
    } else if (inherits(message, "TaskNotificationMessage")) {
      remember(.task_log_scalar(message$task_id), .task_log_scalar(message$output_file))
    }
    invisible(NULL)
  }
  list(
    observe = observe,
    remember = remember,
    path = function(task_id) {
      task_id <- .task_log_scalar(task_id)
      if (is.null(task_id)) NULL else get0(task_id, paths, inherits = FALSE)
    },
    size = function() length(order)
  )
}

.task_output_clean <- function(text) {
  text <- gsub("\033\\[[0-9;?]*[ -/]*[@-~]", "", text, perl = TRUE)
  text <- gsub("\033\\][^\a\033]*(\a|\033\\\\)", "", text, perl = TRUE)
  text <- gsub("\r\n", "\n", text, fixed = TRUE)
  # A carriage return redraws the line: keep what was drawn last.
  if (grepl("\r", text, fixed = TRUE)) {
    lines <- strsplit(text, "\n", fixed = TRUE)[[1L]]
    lines <- vapply(lines, function(line) {
      parts <- strsplit(line, "\r", fixed = TRUE)[[1L]]
      parts <- parts[nzchar(parts)]
      if (length(parts)) parts[[length(parts)]] else ""
    }, character(1), USE.NAMES = FALSE)
    text <- paste(lines, collapse = "\n")
  }
  gsub("[\001-\010\013\014\016-\037\177]", "", text, perl = TRUE)
}

# The end of a task output file: at most `max_bytes` and `max_lines`. With
# `known_size`/`known_mtime` equal to the file's, only `unchanged = TRUE` comes
# back. Symlinks (an agent's transcript) and non-regular files are refused.
.claude_read_task_output <- function(path, known_size = NULL, known_mtime = NULL,
                                     max_bytes = .TASK_OUTPUT_MAX_BYTES,
                                     max_lines = .TASK_OUTPUT_MAX_LINES) {
  if (is.null(path)) return(list(ok = FALSE, error = "unknown_task"))
  link <- Sys.readlink(path)
  if (!is.na(link) && nzchar(link)) return(list(ok = FALSE, error = "not_a_file"))
  info <- file.info(path, extra_cols = FALSE)
  if (is.na(info$size)) return(list(ok = FALSE, error = "not_found"))
  if (isTRUE(info$isdir)) return(list(ok = FALSE, error = "not_a_file"))
  size <- as.numeric(info$size)
  mtime <- round(as.numeric(info$mtime) * 1000)
  if (!is.null(known_size) && !is.null(known_mtime) &&
      isTRUE(as.numeric(known_size) == size) && isTRUE(as.numeric(known_mtime) == mtime)) {
    return(list(ok = TRUE, unchanged = TRUE, size = size, mtime = mtime))
  }
  start <- max(0, size - max_bytes)
  con <- file(path, open = "rb")
  on.exit(close(con), add = TRUE)
  if (start > 0) seek(con, start, origin = "start")
  bytes <- readBin(con, "raw", n = as.integer(min(size, max_bytes)))
  truncated <- start > 0
  if (truncated) {
    newline <- which(bytes == as.raw(10L))
    # Drop the partial first line when the cut fell inside it.
    if (length(newline)) bytes <- bytes[-seq_len(newline[[1L]])]
  }
  bytes <- bytes[bytes != as.raw(0L)]
  text <- rawToChar(bytes)
  Encoding(text) <- "UTF-8"
  if (!validUTF8(text)) text <- iconv(text, "UTF-8", "UTF-8", sub = "?")
  text <- .task_output_clean(text)
  lines <- strsplit(text, "\n", fixed = TRUE)[[1L]]
  if (length(lines) > max_lines) {
    lines <- utils::tail(lines, max_lines)
    truncated <- TRUE
  }
  list(ok = TRUE, text = paste(lines, collapse = "\n"), size = size, mtime = mtime,
       truncated = truncated)
}

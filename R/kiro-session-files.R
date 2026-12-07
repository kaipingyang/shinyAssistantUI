# Kiro session files, read directly (OPT-016 / OPT-017).
#
# Kiro keeps two on-disk session stores:
# - v1 (`~/.kiro/sessions/cli/<id>.json` header + `<id>.jsonl` transcript of
#   Prompt / AssistantMessage / ToolResults records), written by `kiro-cli chat`
#   and the v1 ACP engine;
# - v2 (`~/.kiro/sessions/<workspace-hash>/<id>/session.json` +
#   `messages.jsonl` of `{id, timestamp, payload = {type, ...}}` records), written
#   by the newer ACP engine (since 2026-11-30 kiro-cli answers the
#   `shinyAssistantUI` client with it; ids look like `sess_<uuid>`; a v1 session
#   loaded through it is copied into v2 under its own id).
#
# History is DISPLAYED from these files (bounded reads from the end, newest
# first, like the user's `kiro-session` tool reads only headers); ACP
# `session/load` replays the whole conversation (~7-12 s for a 54 MB session)
# and is only used, lazily, when the user sends in that thread. Read-only:
# nothing here writes to the Kiro directories.

# v2 store root: explicit option/env, else the parent of the v1 root when that
# root is a `.../cli` directory (the default layout). NA when there is none,
# so tests pointing the v1 root at a temp dir never scan unrelated folders.
.kiro_sessions_v2_root <- function(root = NULL) {
  opt <- getOption("shinyAssistantUI.kiro_sessions_v2_dir")
  if (is.character(opt) && length(opt) == 1L && !is.na(opt) && nzchar(opt)) return(opt)
  env <- Sys.getenv("SHINYASSISTANTUI_KIRO_SESSIONS_V2_DIR", "")
  if (nzchar(env)) return(env)
  v1 <- .kiro_sessions_root(root)
  if (identical(basename(sub("/+$", "", v1)), "cli")) dirname(sub("/+$", "", v1)) else NA_character_
}

# Header of one v2 session (`session.json`, a few KB). Same fields as
# .kiro_read_session_header() plus `transcript` / `store`.
.kiro_read_v2_header <- function(path, max_bytes = 1024^2) {
  size <- suppressWarnings(file.size(path))
  if (is.na(size) || size <= 0 || size > max_bytes) return(NULL)
  header <- tryCatch(jsonlite::fromJSON(path, simplifyVector = FALSE), error = function(e) NULL)
  if (!is.list(header) || is.null(names(header))) return(NULL)
  text_field <- function(value) {
    if (is.list(value) && length(value)) value <- value[[1L]]
    if (is.character(value) && length(value) == 1L && !is.na(value)) value else NULL
  }
  id <- text_field(header$id)
  if (is.null(id) || !nzchar(id)) return(NULL)
  list(
    session_id = id,
    cwd = text_field(header$workspacePaths) %||% text_field(header$rootPaths),
    created_at = text_field(header$createdAt),
    updated_at = text_field(header$lastModifiedAt) %||% text_field(header$createdAt),
    title = text_field(header$title),
    parent_session_id = text_field(header$parentSessionId),
    transcript = file.path(dirname(path), "messages.jsonl"),
    store = "v2"
  )
}

.kiro_v2_header_paths <- function(root = NULL) {
  base <- .kiro_sessions_v2_root(root)
  if (is.na(base) || !dir.exists(base)) return(character())
  dirs <- tryCatch(list.dirs(base, recursive = FALSE, full.names = TRUE),
                   error = function(error) character())
  dirs <- dirs[basename(dirs) != "cli"]
  paths <- character()
  for (dir in dirs) {
    sessions <- tryCatch(list.dirs(dir, recursive = FALSE, full.names = TRUE),
                         error = function(error) character())
    paths <- c(paths, file.path(sessions, "session.json"))
  }
  paths[file.exists(paths)]
}

# Whether a session has a conversation on disk. v1: an empty `.jsonl` is a
# session Kiro created (ACP session/new) but never prompted - these showed as
# raw-UUID rows in the sidebar (OPT-017). A missing v1 transcript is kept
# (older layouts); a v2 session without `messages.jsonl` was never prompted.
.kiro_has_transcript <- function(header) {
  path <- header$transcript
  if (!is.character(path) || length(path) != 1L) return(TRUE)
  size <- suppressWarnings(file.size(path))
  if (is.na(size)) return(!identical(header$store, "v2"))
  size > 0
}

.kiro_prompt_cache <- new.env(parent = emptyenv())

# Drop an incomplete UTF-8 sequence at the end of a byte prefix (a read limit
# can cut a multi-byte character), so the text stays valid UTF-8.
.kiro_utf8_trim <- function(bytes) {
  n <- length(bytes)
  if (!n) return(bytes)
  values <- as.integer(bytes[max(1L, n - 3L):n])
  for (back in seq_along(values)) {
    value <- values[[length(values) - back + 1L]]
    if (value < 0x80) return(bytes)                    # ASCII: complete
    if (value >= 0xC0) {                               # lead byte
      need <- if (value >= 0xF0) 4L else if (value >= 0xE0) 3L else 2L
      return(if (back >= need) bytes else bytes[seq_len(n - back)])
    }
  }
  bytes
}

.kiro_clean_prompt <- function(text) {
  text <- gsub("[[:space:]]+", " ", paste(text, collapse = " "))
  trimws(text)
}

# Text of the first user prompt of a transcript, reading at most `max_bytes`
# from the start (one huge pasted prompt is cut, never read whole). Cached per
# transcript once found (a first prompt never changes). "" when none.
.kiro_first_prompt <- function(path, store = "v1", max_bytes = 65536L) {
  if (!is.character(path) || length(path) != 1L || is.na(path)) return("")
  cached <- get0(path, envir = .kiro_prompt_cache, inherits = FALSE)
  if (!is.null(cached)) return(cached)
  size <- suppressWarnings(file.size(path))
  if (is.na(size) || size <= 0) return("")
  raw <- tryCatch({
    con <- file(path, "rb")
    on.exit(close(con), add = TRUE)
    readBin(con, "raw", n = min(size, max_bytes))
  }, error = function(error) raw())
  if (!length(raw)) return("")
  if (size > max_bytes) raw <- .kiro_utf8_trim(raw)
  text <- tryCatch(rawToChar(raw[raw != as.raw(0L)]), error = function(error) "")
  Encoding(text) <- "UTF-8"
  lines <- strsplit(text, "\n", fixed = TRUE)[[1L]]
  complete <- if (size <= max_bytes || endsWith(text, "\n")) length(lines) else length(lines) - 1L
  found <- ""
  for (i in seq_along(lines)) {
    line <- lines[[i]]
    if (!nzchar(line)) next
    if (i <= complete) {
      record <- tryCatch(jsonlite::fromJSON(line, simplifyVector = FALSE), error = function(e) NULL)
      prompt <- .kiro_record_user_text(record, store)
      if (!is.null(prompt) && nzchar(.kiro_clean_prompt(prompt))) {
        found <- .kiro_clean_prompt(prompt)
        break
      }
    } else {
      found <- .kiro_partial_prompt(line, store)
      break
    }
  }
  if (nzchar(found)) assign(path, found, envir = .kiro_prompt_cache)
  found
}

# User text of one transcript record, or NULL when it is not a user prompt.
.kiro_record_user_text <- function(record, store = "v1") {
  if (!is.list(record)) return(NULL)
  if (identical(store, "v2")) {
    payload <- record$payload
    if (!is.list(payload) || !identical(payload$type, "user")) return(NULL)
    return(paste(unlist(payload$content), collapse = ""))
  }
  if (!identical(record$kind, "Prompt")) return(NULL)
  parts <- character()
  for (part in record$data$content %||% list()) {
    if (identical(part$kind, "text") && is.character(part$data)) parts <- c(parts, part$data)
  }
  paste(parts, collapse = "\n")
}

# First prompt of a record line cut by the read limit: the text value after the
# record's prompt key, JSON-unescaped as far as it is complete.
.kiro_partial_prompt <- function(line, store = "v1") {
  pattern <- if (identical(store, "v2")) {
    "\"type\":\"user\",\"content\":\""
  } else {
    "\"kind\":\"text\",\"data\":\""
  }
  if (!identical(store, "v2") && !grepl("\"kind\":\"Prompt\"", line, fixed = TRUE)) return("")
  at <- regexpr(pattern, line, fixed = TRUE)
  if (at < 0) return("")
  value <- substr(line, at + attr(at, "match.length"), nchar(line))
  end <- regexpr('(?<!\\\\)(\\\\\\\\)*"', value, perl = TRUE)
  if (end > 0) value <- substr(value, 1L, end + attr(end, "match.length") - 2L)
  value <- sub("\\\\(u[0-9A-Fa-f]{0,3})?$", "", value)
  out <- tryCatch(jsonlite::fromJSON(paste0("\"", value, "\"")), error = function(e) "")
  if (!is.character(out) || length(out) != 1L) return("")
  .kiro_clean_prompt(out)
}

.kiro_truncate_text <- function(text, n) {
  if (!is.character(text) || length(text) != 1L || is.na(text)) return("")
  if (nchar(text) <= n) return(text)
  paste0(substr(text, 1L, n - 1L), "\u2026")
}

# Display title / preview for a session header (OPT-017): Kiro's title, else
# the first user prompt (bounded read), else a generic label - never a raw id.
.kiro_session_display <- function(header) {
  title <- header$title
  if (!is.character(title) || length(title) != 1L || is.na(title) || !nzchar(trimws(title))) {
    title <- NULL
  }
  prompt <- ""
  if (is.null(title) && is.character(header$transcript)) {
    prompt <- .kiro_first_prompt(header$transcript, header$store %||% "v1")
  }
  shown <- title %||% if (nzchar(prompt)) .kiro_truncate_text(prompt, 80L) else "Untitled Kiro session"
  preview <- title %||% .kiro_truncate_text(prompt, 200L)
  list(title = shown, preview = preview)
}

# ---- History pages straight from the transcript --------------------------------

# Find a session's transcript (v1 or v2) by id. NULL when not on disk.
.kiro_find_transcript <- function(session_id, root = NULL) {
  if (!is.character(session_id) || length(session_id) != 1L ||
      !grepl("^[A-Za-z0-9_-]+$", session_id)) return(NULL)
  candidates <- list()
  v1 <- file.path(.kiro_sessions_root(root), paste0(session_id, ".jsonl"))
  if (file.exists(v1)) candidates[[length(candidates) + 1L]] <- list(path = v1, store = "v1")
  base <- .kiro_sessions_v2_root(root)
  if (!is.na(base) && dir.exists(base)) {
    v2 <- Sys.glob(file.path(base, "*", session_id, "messages.jsonl"))
    for (path in v2) candidates[[length(candidates) + 1L]] <- list(path = path, store = "v2")
  }
  if (!length(candidates)) return(NULL)
  if (length(candidates) == 1L) return(candidates[[1L]])
  # A v1 session loaded by the v2 engine exists in both stores; the newer file
  # holds the later turns.
  times <- vapply(candidates, function(x) as.numeric(file.mtime(x$path)), numeric(1))
  candidates[[which.max(times)]]
}

# Is this raw record line a user prompt? Checked on a short prefix, no parse.
.kiro_line_is_user <- function(line, store) {
  head <- if (length(line) > 400L) line[seq_len(400L)] else line
  text <- tryCatch(rawToChar(head[head != as.raw(0L)]), error = function(e) "")
  if (identical(store, "v2")) grepl("\"payload\":{\"type\":\"user\"", text, fixed = TRUE, useBytes = TRUE)
  else grepl("\"kind\":\"Prompt\"", text, fixed = TRUE, useBytes = TRUE)
}

# Read complete lines that end at or before byte `end`, walking backwards in
# chunks, until the window holds `limit` messages starting at a user prompt,
# `max_bytes` were read, or the file starts. Returns the raw lines (file order)
# and the byte offset of the first one.
.kiro_tail_lines <- function(path, store, end = NULL, limit = 50L,
                             max_bytes = 2 * 1024^2, chunk = 262144L,
                             max_line_bytes = 32 * 1024^2) {
  size <- suppressWarnings(file.size(path))
  if (is.na(size) || size <= 0) return(list(lines = list(), start = 0))
  end <- if (is.null(end)) size else min(size, max(0, end))
  con <- file(path, "rb")
  on.exit(close(con), add = TRUE)
  lines <- list()
  offsets <- numeric()
  carry <- raw()
  pos <- end
  users <- 0L
  repeat {
    if (pos <= 0) break
    from <- max(0, pos - chunk)
    seek(con, from)
    bytes <- readBin(con, "raw", n = pos - from)
    carry <- c(bytes, carry)
    pos <- from
    breaks <- which(carry == as.raw(10L))
    if (pos > 0) {
      if (!length(breaks)) {
        if (length(carry) > max_line_bytes) carry <- raw()  # one oversized line: skip it
        next
      }
      first <- breaks[[1L]]
      head_part <- carry[seq_len(first - 1L)]
      body_start <- pos + first
      body <- carry[-seq_len(first)]
      carry <- head_part
    } else {
      body_start <- 0
      body <- carry
      carry <- raw()
    }
    # Split `body` into lines with their absolute offsets (newest last).
    nl <- which(body == as.raw(10L))
    starts <- c(1L, nl + 1L)
    stops <- c(nl - 1L, length(body))
    new_lines <- list()
    new_offsets <- numeric()
    for (i in seq_along(starts)) {
      if (stops[[i]] < starts[[i]]) next
      new_lines[[length(new_lines) + 1L]] <- body[starts[[i]]:stops[[i]]]
      new_offsets <- c(new_offsets, body_start + starts[[i]] - 1L)
    }
    # Walk the new lines newest first and stop at a user boundary once enough.
    stop_at <- NA_integer_
    for (i in rev(seq_along(new_lines))) {
      if (.kiro_line_is_user(new_lines[[i]], store)) {
        users <- users + 1L
        if (users * 2L >= limit) { stop_at <- i; break }
      }
    }
    if (!is.na(stop_at)) {
      keep <- seq.int(stop_at, length(new_lines))
      lines <- c(new_lines[keep], lines)
      offsets <- c(new_offsets[keep], offsets)
      break
    }
    lines <- c(new_lines, lines)
    offsets <- c(new_offsets, offsets)
    if (end - pos >= max_bytes && length(lines)) break
  }
  list(lines = lines, start = if (length(offsets)) offsets[[1L]] else end)
}

.kiro_tool_text <- function(value) {
  if (is.null(value)) return("")
  if (is.character(value)) return(paste(value, collapse = "\n"))
  tryCatch(as.character(jsonlite::toJSON(value, auto_unbox = TRUE, null = "null")),
           error = function(error) "")
}

# v1 toolResult content: text parts, json parts (serialized), images noted.
.kiro_v1_tool_result_text <- function(content) {
  parts <- character()
  for (item in content %||% list()) {
    kind <- .kiro_scalar_text(item$kind)
    if (identical(kind, "text")) parts <- c(parts, .kiro_tool_text(item$data))
    else if (identical(kind, "json")) parts <- c(parts, .kiro_tool_text(item$data))
    else if (identical(kind, "image")) parts <- c(parts, "[image]")
  }
  paste(parts[nzchar(parts)], collapse = "\n")
}

# Transcript records (parsed, file order) -> ThreadMessageLike list, the shape
# of .kiro_updates_to_thread(). Thinking / reasoning is not history.
.kiro_records_to_thread <- function(records, store = "v1", session_id = "kiro") {
  messages <- list()
  current <- NULL
  tool_index <- list()
  flush <- function() {
    if (!is.null(current) && length(current$content)) messages[[length(messages) + 1L]] <<- current
    current <<- NULL
    tool_index <<- list()
  }
  open <- function(role, id) {
    if (!is.null(current) && identical(current$role, role)) return(invisible(NULL))
    flush()
    current <<- list(id = paste0("h-", session_id, "-", id), role = role, content = list())
    if (identical(role, "assistant")) current$status <<- list(type = "complete", reason = "stop")
    invisible(NULL)
  }
  add_text <- function(text) {
    if (!nzchar(text)) return(invisible(NULL))
    n <- length(current$content)
    if (n && identical(current$content[[n]]$type, "text")) {
      current$content[[n]]$text <<- paste0(current$content[[n]]$text, "\n\n", text)
    } else {
      current$content[[n + 1L]] <<- list(type = "text", text = text)
    }
  }
  add_tool <- function(id, name, args) {
    if (!nzchar(id)) return(invisible(NULL))
    args <- if (is.list(args)) args else list()
    current$content[[length(current$content) + 1L]] <<- list(
      type = "tool-call", toolCallId = id, toolName = if (nzchar(name)) name else "Kiro tool",
      args = args,
      argsText = tryCatch(as.character(jsonlite::toJSON(args, auto_unbox = TRUE)),
                          error = function(e) "{}"),
      result = "Session ended", isError = FALSE, artifact = list(isError = FALSE)
    )
    tool_index[[id]] <<- length(current$content)
  }
  set_result <- function(id, text, failed) {
    at <- tool_index[[id]]
    if (is.null(at) || is.null(current)) return(invisible(NULL))
    part <- current$content[[at]]
    part$result <- if (nzchar(text)) .claude_ui_tool_result(text) else "(no output)"
    part$isError <- isTRUE(failed)
    part$artifact <- list(isError = isTRUE(failed))
    current$content[[at]] <<- part
  }
  serial <- 0L
  for (record in records) {
    if (!is.list(record)) next
    serial <- serial + 1L
    if (identical(store, "v2")) {
      payload <- record$payload
      if (!is.list(payload)) next
      rid <- .kiro_scalar_text(record$id, as.character(serial))
      type <- .kiro_scalar_text(payload$type)
      if (identical(type, "user")) {
        text <- paste(unlist(payload$content), collapse = "")
        if (!nzchar(trimws(text))) next
        flush()
        open("user", rid)
        add_text(text)
        flush()
      } else if (identical(type, "assistant")) {
        if (!identical(.kiro_scalar_text(payload$operationType, "Say"), "Say")) next
        text <- paste(unlist(payload$content), collapse = "")
        if (!nzchar(text)) next
        open("assistant", rid)
        add_text(text)
      } else if (identical(type, "tool_call")) {
        open("assistant", rid)
        name <- .kiro_scalar_text(payload$title)
        if (!nzchar(name)) name <- .kiro_scalar_text(payload$toolName)
        add_tool(.kiro_scalar_text(payload$toolCallId), name, payload$args)
      } else if (identical(type, "tool_result")) {
        status <- .kiro_scalar_text(payload$status)
        failed <- identical(payload$success, FALSE) || status %in% c("failed", "denied")
        set_result(.kiro_scalar_text(payload$toolCallId), .kiro_tool_text(payload$content), failed)
      }
      next
    }
    kind <- .kiro_scalar_text(record$kind)
    data <- record$data
    rid <- .kiro_scalar_text(data$message_id, as.character(serial))
    if (identical(kind, "Prompt")) {
      text <- .kiro_record_user_text(record, "v1")
      if (is.null(text) || !nzchar(trimws(text))) next
      flush()
      open("user", rid)
      add_text(text)
      flush()
    } else if (identical(kind, "AssistantMessage")) {
      for (part in data$content %||% list()) {
        part_kind <- .kiro_scalar_text(part$kind)
        if (identical(part_kind, "text")) {
          text <- .kiro_scalar_text(part$data)
          if (nzchar(text)) { open("assistant", rid); add_text(text) }
        } else if (identical(part_kind, "toolUse")) {
          open("assistant", rid)
          add_tool(.kiro_scalar_text(part$data$toolUseId), .kiro_scalar_text(part$data$name),
                   part$data$input)
        }
      }
    } else if (identical(kind, "ToolResults")) {
      for (part in data$content %||% list()) {
        if (!identical(part$kind, "toolResult")) next
        result <- part$data
        set_result(.kiro_scalar_text(result$toolUseId),
                   .kiro_v1_tool_result_text(result$content),
                   identical(result$status, "error"))
      }
    }
  }
  flush()
  messages
}

# One history page read from the session's transcript: the newest `limit`
# messages before `cursor` (a byte offset from an earlier page), newest page
# first. NULL when the session has no transcript on disk.
.kiro_transcript_page <- function(session_id, cursor = NULL, limit = 50L, root = NULL,
                                  max_bytes = 2 * 1024^2) {
  found <- .kiro_find_transcript(session_id, root)
  if (is.null(found)) return(NULL)
  limit <- suppressWarnings(as.integer(limit %||% 50L))
  if (length(limit) != 1L || is.na(limit) || limit < 1L) limit <- 50L
  end <- if (is.null(cursor)) NULL else suppressWarnings(as.numeric(cursor))
  if (!is.null(end) && (length(end) != 1L || is.na(end))) end <- NULL
  tail <- .kiro_tail_lines(found$path, found$store, end = end, limit = limit,
                           max_bytes = max_bytes)
  records <- lapply(tail$lines, function(line) {
    text <- tryCatch(rawToChar(line[line != as.raw(0L)]), error = function(e) NULL)
    if (is.null(text)) return(NULL)
    Encoding(text) <- "UTF-8"
    tryCatch(jsonlite::fromJSON(text, simplifyVector = FALSE), error = function(e) NULL)
  })
  messages <- .kiro_records_to_thread(records, found$store, session_id)
  has_more <- tail$start > 0
  list(
    messages = messages,
    cursor = if (has_more) format(tail$start, scientific = FALSE) else NULL,
    has_more = has_more,
    store = found$store
  )
}

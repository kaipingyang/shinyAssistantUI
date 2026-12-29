# Bounded, revision-aware history paging ---------------------------------------

.history_base36 <- function(value) {
  value <- floor(abs(as.numeric(value)))
  if (!is.finite(value) || value == 0) return("0")
  alphabet <- c(as.character(0:9), letters)
  output <- character()
  while (value > 0) {
    digit <- value %% 36
    output <- c(alphabet[[digit + 1L]], output)
    value <- floor(value / 36)
  }
  paste(output, collapse = "")
}

.history_hash_text <- function(text) {
  bytes <- as.integer(charToRaw(enc2utf8(paste(text, collapse = "\u001f"))))
  first <- 2166136261
  second <- 1315423911
  for (byte in bytes) {
    first <- (first * 16777619 + byte) %% 4294967296
    second <- (second * 33 + byte + 1) %% 4294967296
  }
  paste0(.history_base36(first), .history_base36(second))
}

.new_history_page_cache <- function(
    max_entries = getOption("shinyAssistantUI.history_cache_entries", 8L),
    max_bytes = getOption("shinyAssistantUI.history_cache_bytes", 32 * 1024^2)) {
  max_entries <- suppressWarnings(as.integer(max_entries)[[1L]])
  max_bytes <- suppressWarnings(as.numeric(max_bytes)[[1L]])
  if (is.na(max_entries) || max_entries < 1L) max_entries <- 1L
  if (!is.finite(max_bytes) || max_bytes < 1) max_bytes <- 1024^2
  max_entries <- min(max_entries, 64L)
  max_bytes <- min(max_bytes, 256 * 1024^2)
  data <- new.env(parent = emptyenv())
  sizes <- new.env(parent = emptyenv())
  order <- character()
  total_bytes <- 0

  release <- function(key) {
    key <- as.character(key)[[1L]]
    if (!exists(key, envir = data, inherits = FALSE)) return(FALSE)
    total_bytes <<- max(0, total_bytes - get(key, envir = sizes, inherits = FALSE))
    rm(list = key, envir = data)
    rm(list = key, envir = sizes)
    order <<- setdiff(order, key)
    TRUE
  }
  touch <- function(key) order <<- c(setdiff(order, key), key)
  set <- function(key, value) {
    key <- as.character(key)[[1L]]
    bytes <- as.numeric(utils::object.size(value))
    if (!is.finite(bytes) || bytes > max_bytes) return(FALSE)
    release(key)
    while (length(order) >= max_entries || total_bytes + bytes > max_bytes) {
      if (!length(order)) return(FALSE)
      release(order[[1L]])
    }
    assign(key, value, envir = data)
    assign(key, bytes, envir = sizes)
    total_bytes <<- total_bytes + bytes
    touch(key)
    TRUE
  }
  list(
    has = function(key) exists(as.character(key)[[1L]], envir = data, inherits = FALSE),
    get = function(key) {
      key <- as.character(key)[[1L]]
      if (!exists(key, envir = data, inherits = FALSE)) return(NULL)
      touch(key)
      get(key, envir = data, inherits = FALSE)
    },
    set = set,
    release = release,
    keys = function() order,
    stats = function() list(
      entries = length(order), bytes = total_bytes,
      max_entries = max_entries, max_bytes = max_bytes
    )
  )
}

.history_complete_end <- function(path, size = file.info(path)$size) {
  size <- as.numeric(size)
  if (!is.finite(size) || size <= 0) return(0)
  tail_bytes <- min(size, 64 * 1024)
  connection <- file(path, open = "rb")
  on.exit(close(connection), add = TRUE)
  seek(connection, where = size - tail_bytes, origin = "start")
  bytes <- readBin(connection, what = "raw", n = tail_bytes)
  boundaries <- which(bytes == as.raw(10L))
  if (!length(boundaries)) return(0)
  as.numeric(size - tail_bytes + max(boundaries))
}

.history_hash_raw <- function(bytes) {
  values <- as.integer(bytes)
  first <- 2166136261
  second <- 1315423911
  for (byte in values) {
    first <- (first * 16777619 + byte) %% 4294967296
    second <- (second * 33 + byte + 1) %% 4294967296
  }
  paste0(.history_base36(first), .history_base36(second))
}

# Digest for sampled transcript bytes: native SHA-256 when the compiled helper is
# available (fast), otherwise the portable FNV-style hash above.
.history_digest_raw <- function(bytes) {
  digest <- tryCatch(.native_sha256(bytes), error = function(error) NULL)
  if (is.null(digest)) .history_hash_raw(bytes) else digest
}

.history_source_sample_hash <- function(path, complete_end) {
  complete_end <- as.numeric(complete_end)
  if (!is.finite(complete_end) || complete_end <= 0) return(.history_digest_raw(raw()))
  width <- min(64 * 1024, complete_end)
  connection <- file(path, open = "rb")
  on.exit(close(connection), add = TRUE)
  prefix <- readBin(connection, what = "raw", n = width)
  suffix <- raw()
  if (complete_end > width) {
    seek(connection, where = max(0, complete_end - width), origin = "start")
    suffix <- readBin(connection, what = "raw", n = width)
  }
  .history_digest_raw(c(prefix, as.raw(0L), suffix))
}

# Sixteen evenly spaced 4 KiB windows over [0, complete_end). Together with the
# head/tail sample this detects rewrites (compact, truncation, edits that shift
# bytes) of the already indexed prefix at O(1) cost in the file size.
.history_prefix_probe <- function(path, complete_end, windows = 16L, width = 4096) {
  complete_end <- as.numeric(complete_end)
  if (!is.finite(complete_end) || complete_end <= 0) return(.history_digest_raw(raw()))
  width <- min(width, complete_end)
  starts <- unique(floor(seq(0, complete_end - width, length.out = windows)))
  connection <- file(path, open = "rb")
  on.exit(close(connection), add = TRUE)
  chunks <- lapply(starts, function(start) {
    seek(connection, where = start, origin = "start")
    readBin(connection, what = "raw", n = width)
  })
  .history_digest_raw(c(
    charToRaw(format(complete_end, scientific = FALSE)), as.raw(0L), unlist(chunks)
  ))
}

.claude_history_source <- function(path) {
  token <- .aui_stall_enter("history_source")
  on.exit(.aui_stall_leave(token), add = TRUE)
  path <- normalizePath(path, winslash = "/", mustWork = TRUE)
  info <- file.info(path)
  if (is.na(info$size) || info$size < 0) stop("Claude transcript is unavailable")
  complete_end <- .history_complete_end(path, info$size)
  list(
    path = path,
    size = as.numeric(info$size),
    mtime = as.numeric(info$mtime),
    complete_end = complete_end,
    sample_hash = .history_source_sample_hash(path, complete_end),
    prefix_probe = .history_prefix_probe(path, complete_end)
  )
}

# 0.5.8.9027: a sidecar is a pure function of the transcript bytes and of this
# package's parser (`.history_parse_index_line()`, `.history_content_metadata()`,
# `.is_synthetic_system_user_text()`): records are decoded with jsonlite from
# the raw JSONL, never from ClaudeAgentSDK output, and SDK-shaped messages are
# only built when a page is read (`.read_claude_index_entries()`). So validity
# is bound to this parser schema, not to the SDK version: an SDK upgrade no
# longer rebuilds every sidecar. Bump the constant whenever the parser output
# (entry fields or their meaning) changes.
.history_index_parser_schema <- 1L

.claude_history_revision <- function(source, sdk_version = NULL,
                                     parser = .history_index_parser_schema) {
  .history_hash_text(c(
    "history-index-v3", paste0("parser-", parser), source$path,
    format(source$size, scientific = FALSE),
    format(source$mtime, digits = 17, scientific = FALSE),
    format(source$complete_end, scientific = FALSE),
    source$sample_hash,
    source$prefix_probe %||% ""
  ))
}

# Revision formula of sidecars written before 0.5.8.9027 (bound to the SDK
# version). Used only to accept such a sidecar once, without a rebuild.
.claude_history_legacy_revision <- function(source, sdk_version) {
  .history_hash_text(c(
    "history-index-v3", sdk_version, source$path,
    format(source$size, scientific = FALSE),
    format(source$mtime, digits = 17, scientific = FALSE),
    format(source$complete_end, scientific = FALSE),
    source$sample_hash,
    source$prefix_probe %||% ""
  ))
}

.history_content_metadata <- function(entry) {
  content <- entry[["message"]][["content"]]
  compact <- isTRUE(entry[["isCompactSummary"]])
  renderable <- FALSE
  tool_uses <- character()
  tool_results <- character()
  if (identical(entry[["type"]], "user")) {
    text <- character()
    if (is.character(content)) {
      text <- content
    } else if (is.list(content)) {
      for (block in content) {
        if (identical(block[["type"]], "text")) {
          text <- c(text, as.character(block[["text"]] %||% ""))
        } else if (identical(block[["type"]], "tool_result")) {
          id <- block[["tool_use_id"]]
          if (is.character(id) && length(id) == 1L && !is.na(id) && nzchar(id)) {
            tool_results <- c(tool_results, id)
          }
        }
      }
    }
    joined <- paste(text, collapse = "")
    # Same as nzchar(trimws(joined)) without copying the text twice.
    renderable <- nzchar(joined) && grepl("[^\t\r\n ]", joined, perl = TRUE) &&
      (compact || !.is_synthetic_system_user_text(joined))
  } else if (identical(entry[["type"]], "assistant")) {
    if (is.character(content)) renderable <- any(nzchar(content))
    if (is.list(content)) {
      for (block in content) {
        if (identical(block[["type"]], "text") && nzchar(block[["text"]] %||% "")) {
          renderable <- TRUE
        } else if (identical(block[["type"]], "tool_use")) {
          renderable <- TRUE
          id <- block[["id"]]
          if (is.character(id) && length(id) == 1L && !is.na(id) && nzchar(id)) {
            tool_uses <- c(tool_uses, id)
          }
        }
      }
    }
  }
  list(
    renderable = renderable,
    tool_uses = unique(tool_uses),
    tool_results = unique(tool_results),
    compact = compact
  )
}

# Parse one complete JSONL record (without its line terminator) into index
# metadata. Returns NULL for records the history never renders or links.
.history_parse_index_line <- function(line, start, end) {
  # parse_json(): fromJSON() first validates short strings and treats invalid
  # ones as a URL or file path; a transcript line is always JSON text.
  entry <- tryCatch(
    jsonlite::parse_json(line, simplifyVector = FALSE),
    error = function(error) NULL
  )
  if (is.null(entry) || !is.list(entry) || is.null(names(entry)) ||
      !(identical(entry[["type"]], "user") || identical(entry[["type"]], "assistant") ||
        identical(entry[["type"]], "progress") || identical(entry[["type"]], "system") ||
        identical(entry[["type"]], "attachment")) ||
      !is.character(entry[["uuid"]]) || length(entry[["uuid"]]) != 1L ||
      is.na(entry[["uuid"]]) || !nzchar(entry[["uuid"]])) return(NULL)
  content <- .history_content_metadata(entry)
  parent <- entry[["parentUuid"]]
  if (!is.character(parent) || length(parent) != 1L || is.na(parent)) parent <- NULL
  list(
    uuid = entry[["uuid"]],
    parent = parent,
    type = entry[["type"]],
    is_sidechain = isTRUE(entry[["isSidechain"]]),
    is_meta = isTRUE(entry[["isMeta"]]),
    has_team = !is.null(entry[["teamName"]]),
    compact = content$compact,
    renderable = content$renderable,
    tool_uses = content$tool_uses,
    tool_results = content$tool_results,
    start = start,
    end = end
  )
}

# Parse the complete lines in the byte range [from, to). `to` must be a line
# boundary (the byte after an LF). Bytes are read in bounded chunks; offsets are
# exact byte offsets, so UTF-8 sequences (which never contain 0x0A) and CRLF
# terminators cannot shift record boundaries.
.history_parse_index_range <- function(path, from, to,
                                       chunk_bytes = getOption(
                                         "shinyAssistantUI.history_index_chunk_bytes",
                                         32 * 1024^2
                                       )) {
  from <- as.numeric(from)
  to <- as.numeric(to)
  if (!is.finite(from) || !is.finite(to) || to <= from) return(list())
  chunk_bytes <- max(64 * 1024, as.numeric(chunk_bytes))
  connection <- file(path, open = "rb")
  on.exit(close(connection), add = TRUE)
  seek(connection, where = from, origin = "start")
  entries <- vector("list", 1024L)
  count <- 0L
  carry <- raw()
  position <- from
  while (position < to) {
    wanted <- min(chunk_bytes, to - position)
    bytes <- readBin(connection, what = "raw", n = wanted)
    if (!length(bytes)) break
    position <- position + length(bytes)
    buffer <- if (length(carry)) c(carry, bytes) else bytes
    buffer_start <- position - length(buffer)
    # grepRaw() scans without the 4-byte-per-byte logical vector of `==`.
    breaks <- grepRaw(as.raw(10L), buffer, fixed = TRUE, all = TRUE)
    if (!length(breaks)) {
      carry <- buffer
      next
    }
    line_starts <- c(1L, utils::head(breaks, -1L) + 1L)
    for (index in seq_along(breaks)) {
      first <- line_starts[[index]]
      last <- breaks[[index]] - 1L
      if (last >= first && buffer[[last]] == as.raw(13L)) last <- last - 1L
      if (last < first) next
      line <- rawToChar(buffer[first:last])
      Encoding(line) <- "UTF-8"
      parsed <- .history_parse_index_line(
        line, buffer_start + first - 1, buffer_start + breaks[[index]]
      )
      if (is.null(parsed)) next
      count <- count + 1L
      if (count > length(entries)) length(entries) <- length(entries) * 2L
      entries[[count]] <- parsed
    }
    last_break <- breaks[[length(breaks)]]
    carry <- if (last_break < length(buffer)) buffer[(last_break + 1L):length(buffer)] else raw()
  }
  entries[seq_len(count)]
}

# Column vectors over index entries, kept alongside `entries` so chain/unit
# selection is vectorized instead of walking 10^4-10^5 entry lists per read.
.history_index_columns <- function(entries) {
  # Entries written by `.history_parse_index_line()` always have these field
  # types, so the columns are read with the primitive `[[`; anything else (an
  # old or damaged sidecar) takes the per-entry checks below.
  fast <- tryCatch(.history_index_columns_fast(entries), error = function(error) NULL)
  if (!is.null(fast)) return(fast)
  list(
    uuid = vapply(entries, function(entry) entry$uuid, character(1)),
    parent = vapply(entries, function(entry) {
      parent <- entry$parent
      if (is.character(parent) && length(parent) == 1L && !is.na(parent)) parent else NA_character_
    }, character(1)),
    type = vapply(entries, function(entry) entry$type %||% "", character(1)),
    main = vapply(entries, function(entry) {
      !isTRUE(entry$is_sidechain) && !isTRUE(entry$is_meta) && !isTRUE(entry$has_team)
    }, logical(1)),
    renderable = vapply(entries, function(entry) isTRUE(entry$renderable), logical(1)),
    compact = vapply(entries, function(entry) isTRUE(entry$compact), logical(1)),
    start = vapply(entries, function(entry) as.numeric(entry$start), numeric(1)),
    end = vapply(entries, function(entry) as.numeric(entry$end), numeric(1)),
    results = vapply(entries, function(entry) length(entry$tool_results), integer(1))
  )
}

.history_index_columns_fast <- function(entries) {
  flag <- function(name) {
    value <- vapply(entries, `[[`, NA, name)
    value[is.na(value)] <- FALSE
    value
  }
  parent_raw <- lapply(entries, `[[`, "parent")
  parent <- rep(NA_character_, length(entries))
  one <- lengths(parent_raw) == 1L
  if (any(one)) {
    if (!all(vapply(parent_raw[one], is.character, NA))) stop("parent is not character")
    parent[one] <- unlist(parent_raw[one], use.names = FALSE)
  }
  list(
    uuid = vapply(entries, `[[`, character(1), "uuid"),
    parent = parent,
    type = vapply(entries, `[[`, character(1), "type"),
    main = !flag("is_sidechain") & !flag("is_meta") & !flag("has_team"),
    renderable = flag("renderable"),
    compact = flag("compact"),
    start = vapply(entries, `[[`, numeric(1), "start"),
    end = vapply(entries, `[[`, numeric(1), "end"),
    results = lengths(lapply(entries, `[[`, "tool_results"))
  )
}

.history_index_columns_for <- function(index) {
  columns <- index$columns
  if (is.list(columns) && length(columns$uuid) == length(index$entries) &&
      all(c("uuid", "parent", "type", "main", "renderable", "compact", "start", "end",
            "results") %in% names(columns))) {
    return(columns)
  }
  .history_index_columns(index$entries)
}

.history_bind_columns <- function(left, right) {
  stats::setNames(lapply(names(left), function(name) c(left[[name]], right[[name]])), names(left))
}

.build_claude_history_index <- function(path, sdk_version = NULL, source = NULL) {
  sdk_version <- as.character(sdk_version %||% tryCatch(
    utils::packageVersion("ClaudeAgentSDK"), error = function(error) "unknown"
  ))
  source <- source %||% .claude_history_source(path)
  entries <- .history_parse_index_range(source$path, 0, source$complete_end)
  list(
    schema = 3L,
    parser = .history_index_parser_schema,
    sdk_version = sdk_version,   # informational only (see .history_index_parser_schema)
    source = source,
    revision = .claude_history_revision(source),
    entries = entries,
    columns = .history_index_columns(entries)
  )
}

# TRUE when `cached` can be extended to `source`: same path, parser and schema,
# the transcript did not shrink, and the head/tail sample and prefix probe of the
# indexed prefix are unchanged (so only appended lines need parsing).
.history_index_extendable <- function(cached, source) {
  if (!is.list(cached) || !identical(cached$schema, 3L) ||
      !identical(cached$parser, .history_index_parser_schema) ||
      !is.list(cached$entries) || !is.list(cached$source) ||
      !identical(cached$source$path, source$path)) return(FALSE)
  previous_end <- suppressWarnings(as.numeric(cached$source$complete_end))
  if (length(previous_end) != 1L || !is.finite(previous_end) || previous_end < 0 ||
      source$complete_end < previous_end || source$size < previous_end) return(FALSE)
  if (!is.character(cached$source$sample_hash) || !is.character(cached$source$prefix_probe)) {
    return(FALSE)
  }
  identical(.history_source_sample_hash(source$path, previous_end),
            cached$source$sample_hash) &&
    identical(.history_prefix_probe(source$path, previous_end),
              cached$source$prefix_probe)
}

# Extend a schema-3 index whose indexed prefix is unchanged. Returns NULL when
# the cached index cannot be extended (other path/SDK/schema, shrink, rewrite).
.extend_claude_history_index <- function(cached, source, sdk_version = NULL) {
  cached <- .history_index_upgrade(cached)
  if (!isTRUE(.history_index_extendable(cached, source))) return(NULL)
  previous_end <- as.numeric(cached$source$complete_end)
  appended <- .history_parse_index_range(source$path, previous_end, source$complete_end)
  list(
    schema = 3L,
    parser = .history_index_parser_schema,
    sdk_version = as.character(sdk_version %||% cached$sdk_version %||% "unknown"),
    source = source,
    revision = .claude_history_revision(source),
    entries = c(cached$entries, appended),
    columns = .history_bind_columns(
      .history_index_columns_for(cached), .history_index_columns(appended)
    )
  )
}

# 0.5.8.9042: what serving the index of `path` would cost, without parsing.
# `valid`: the cached index (sidecar, or `cached` from the caller) is current;
# `extendable`: only appended lines need parsing; `pending_bytes`: bytes still
# to parse (the whole transcript when the cached index cannot be extended).
# 0.5.8.9044: when the caller's copy is extendable but more than
# `sidecar_above` bytes behind, the sidecar is read too and used when it is
# closer. A background worker writes the extended index only to the sidecar;
# without this check the caller's stale copy kept counting the same append as
# pending and every request started another worker.
.history_index_plan <- function(path, cache_root = .claude_history_cache_root(),
                                cached = NULL, source = NULL, sidecar_above = Inf) {
  source <- source %||% .claude_history_source(path)
  sidecar <- .claude_history_sidecar_path(source$path, cache_root)
  memory <- if (is.list(cached) && identical(cached$source$path, source$path)) {
    .history_index_upgrade(cached)
  } else NULL
  valid <- isTRUE(.history_index_valid(memory, source))
  extendable <- !valid && isTRUE(.history_index_extendable(memory, source))
  cached <- memory
  if (extendable &&
      source$complete_end - as.numeric(memory$source$complete_end) > sidecar_above) {
    disk <- .history_index_upgrade(.read_history_sidecar(sidecar))
    if (isTRUE(.history_index_valid(disk, source))) {
      cached <- disk
      valid <- TRUE
      extendable <- FALSE
    } else if (isTRUE(.history_index_extendable(disk, source)) &&
               as.numeric(disk$source$complete_end) > as.numeric(memory$source$complete_end)) {
      cached <- disk
    }
  }
  if (!valid && !extendable) {
    # A caller's copy that no longer fits: the sidecar may be newer (written by
    # the background worker), so it is read instead.
    cached <- .history_index_upgrade(.read_history_sidecar(sidecar))
    valid <- isTRUE(.history_index_valid(cached, source))
    extendable <- !valid && isTRUE(.history_index_extendable(cached, source))
  }
  pending <- if (valid) 0 else if (extendable) {
    source$complete_end - as.numeric(cached$source$complete_end)
  } else {
    source$complete_end
  }
  list(source = source, sidecar = sidecar, cached = cached, valid = valid,
       extendable = extendable, pending_bytes = as.numeric(pending))
}

.claude_history_cache_root <- function() {
  getOption(
    "shinyAssistantUI.history_index_dir",
    .aui_storage_path("history_index")  # Plan 176: cache/history-index (not migrated)
  )
}

.claude_history_sidecar_path <- function(path, cache_root) {
  file.path(cache_root, paste0("history-", .history_hash_text(
    normalizePath(path, winslash = "/", mustWork = FALSE)
  ), ".rds"))
}

.history_sidecar_limits <- function() {
  entries <- suppressWarnings(as.integer(getOption(
    "shinyAssistantUI.history_index_entries", 256L
  ))[[1L]])
  bytes <- suppressWarnings(as.numeric(getOption(
    "shinyAssistantUI.history_index_bytes", 256 * 1024^2
  ))[[1L]])
  if (is.na(entries) || entries < 1L) entries <- 256L
  if (!is.finite(bytes) || bytes < 1) bytes <- 256 * 1024^2
  list(entries = min(entries, 4096L), bytes = min(bytes, 4 * 1024^3))
}

.prune_history_sidecars <- function(cache_root, keep = NULL,
                                    max_entries = NULL, max_bytes = NULL) {
  if (!dir.exists(cache_root)) {
    return(invisible(list(entries = 0L, bytes = 0)))
  }
  limits <- .history_sidecar_limits()
  max_entries <- suppressWarnings(as.integer(max_entries %||% limits$entries)[[1L]])
  max_bytes <- suppressWarnings(as.numeric(max_bytes %||% limits$bytes)[[1L]])
  if (is.na(max_entries) || max_entries < 1L) max_entries <- limits$entries
  if (!is.finite(max_bytes) || max_bytes < 1) max_bytes <- limits$bytes
  keep <- if (is.null(keep)) character() else normalizePath(
    keep, winslash = "/", mustWork = FALSE
  )
  files <- list.files(
    cache_root, pattern = "^history-.*[.]rds$", full.names = TRUE
  )
  repeat {
    files <- files[file.exists(files)]
    if (!length(files)) break
    info <- file.info(files)
    sizes <- as.numeric(info$size)
    sizes[is.na(sizes)] <- 0
    if (length(files) <= max_entries && sum(sizes) <= max_bytes) break
    normalized <- normalizePath(files, winslash = "/", mustWork = FALSE)
    candidates <- which(!(normalized %in% keep))
    # `keep` protects the sidecar currently being read while older candidates
    # exist, but cannot override the directory hard budget. An oversized current
    # index remains usable in memory for this traversal and is not persisted.
    if (!length(candidates)) candidates <- seq_along(files)
    mtimes <- as.numeric(info$mtime)
    mtimes[is.na(mtimes)] <- -Inf
    victim <- candidates[order(mtimes[candidates], basename(files[candidates]))[[1L]]]
    unlink(files[[victim]], force = TRUE)
    files <- files[-victim]
  }
  files <- files[file.exists(files)]
  sizes <- if (length(files)) as.numeric(file.info(files)$size) else numeric()
  sizes[is.na(sizes)] <- 0
  invisible(list(entries = length(files), bytes = sum(sizes)))
}

# A pre-9027 sidecar (no `parser` field) was written by the same parser
# (schema 1); it is relabelled in memory when its legacy revision checks out,
# so the upgrade does not rebuild every sidecar. Anything else is returned as is.
.history_index_upgrade <- function(index) {
  if (!is.list(index) || !identical(index$schema, 3L) || !is.null(index$parser) ||
      !is.character(index$sdk_version) || !is.list(index$source)) return(index)
  if (!identical(index$revision,
                 .claude_history_legacy_revision(index$source, index$sdk_version))) {
    return(index)
  }
  index$parser <- 1L
  index$revision <- .claude_history_revision(index$source, parser = 1L)
  index
}

.history_index_valid <- function(index, source, sdk_version = NULL) {
  is.list(index) && identical(index$schema, 3L) &&
    identical(index$parser, .history_index_parser_schema) &&
    is.list(index$entries) && is.list(index$source) &&
    identical(index$source$path, source$path) &&
    identical(index$source$size, source$size) &&
    identical(index$source$mtime, source$mtime) &&
    identical(index$source$complete_end, source$complete_end) &&
    identical(index$source$sample_hash, source$sample_hash) &&
    identical(index$source$prefix_probe, source$prefix_probe) &&
    identical(index$revision, .claude_history_revision(source))
}

.write_history_sidecar <- function(index, path) {
  directory <- dirname(path)
  if (!dir.exists(directory)) dir.create(directory, recursive = TRUE, mode = "0700")
  Sys.chmod(directory, mode = "0700", use_umask = FALSE)
  temporary <- tempfile("history-index-", tmpdir = directory)
  on.exit(if (file.exists(temporary)) unlink(temporary, force = TRUE), add = TRUE)
  saveRDS(index, temporary, version = 3, compress = FALSE)
  Sys.chmod(temporary, mode = "0600", use_umask = FALSE)
  if (!file.rename(temporary, path)) stop("Could not atomically replace history index")
  Sys.chmod(path, mode = "0600", use_umask = FALSE)
  invisible(path)
}

# 0.5.9.9015: sidecars are written uncompressed (`.write_history_sidecar()`),
# so the bytes are read in one `readBin()` and decoded with `unserialize()`.
# `readRDS()` on a file connection reads in small pieces; on a network file
# system with a cold cache that took 1.6-1.9 s for a 14 MB sidecar on the main
# loop, the single read about a quarter of that. Anything that is not an
# uncompressed serialization (an older compressed file) still uses `readRDS()`.
.read_history_sidecar_bytes <- function(sidecar) {
  size <- file.size(sidecar)
  if (is.na(size) || size < 2) return(readRDS(sidecar))
  connection <- file(sidecar, open = "rb")
  on.exit(close(connection), add = TRUE)
  bytes <- readBin(connection, what = "raw", n = size)
  if (length(bytes) != size || bytes[[1L]] != as.raw(0x58L) || bytes[[2L]] != as.raw(0x0aL)) {
    return(readRDS(sidecar))
  }
  unserialize(bytes)
}

.read_history_sidecar <- function(sidecar) {
  if (!file.exists(sidecar)) return(NULL)
  tryCatch(.aui_timed("read_history_sidecar", .read_history_sidecar_bytes(sidecar)),
           error = function(error) NULL)
}

# Returns the index for the current transcript: the cached sidecar when it is
# still valid, the cached index extended by the appended complete lines when its
# prefix is unchanged, otherwise a full rebuild. `source`/`cached` let callers
# that already computed them avoid a second read.
.load_claude_history_index <- function(
    path, cache_root = .claude_history_cache_root(), sdk_version = NULL,
    source = NULL, cached = NULL) {
  sdk_version <- as.character(sdk_version %||% utils::packageVersion("ClaudeAgentSDK"))
  source <- source %||% .claude_history_source(path)
  sidecar <- .claude_history_sidecar_path(source$path, cache_root)
  cached <- .history_index_upgrade(cached %||% .read_history_sidecar(sidecar))
  if (.history_index_valid(cached, source, sdk_version)) {
    try(Sys.setFileTime(sidecar, Sys.time()), silent = TRUE)
    .prune_history_sidecars(cache_root, keep = sidecar)
    cached$sidecar_path <- sidecar
    return(cached)
  }
  cached$sidecar_path <- NULL
  rebuilt <- .extend_claude_history_index(cached, source, sdk_version) %||%
    .build_claude_history_index(source$path, sdk_version = sdk_version, source = source)
  .write_history_sidecar(rebuilt, sidecar)
  .prune_history_sidecars(cache_root, keep = sidecar)
  rebuilt$sidecar_path <- sidecar
  rebuilt
}

# Background first builds ------------------------------------------------------

.history_index_jobs <- new.env(parent = emptyenv())

.history_index_job_count <- function() length(ls(.history_index_jobs, all.names = TRUE))

# 0.5.8.9027: callr, else a plain Rscript through processx (callr depends on
# processx, so this only matters when callr itself is missing).
.history_background_available <- function() {
  requireNamespace("callr", quietly = TRUE) || requireNamespace("processx", quietly = TRUE)
}

.history_index_schedule <- function(callback, delay) {
  later::later(callback, delay = delay)
}

.history_worker_dev_path <- function() {
  # 0.5.8.9025: a dev load means pkgload is already loaded. Loading it here
  # just to ask cost ~0.8 s on the main thread before each worker start.
  if (!isNamespaceLoaded("pkgload")) return(NULL)
  dev <- tryCatch(pkgload::is_dev_package("shinyAssistantUI"), error = function(error) FALSE)
  if (!isTRUE(dev)) return(NULL)
  path <- tryCatch(getNamespaceInfo("shinyAssistantUI", "path"), error = function(error) NULL)
  if (is.null(path) || !file.exists(file.path(path, "DESCRIPTION"))) return(NULL)
  path
}

.start_history_index_worker <- function(path, cache_root, sdk_version) {
  limits <- .history_sidecar_limits()
  # Test seam (verification only): delay the worker before it builds, to
  # exercise first opens whose build outlives the loader's wait.
  delay <- suppressWarnings(as.numeric(getOption(
    "shinyAssistantUI.history_index_worker_delay", 0
  ))[[1L]])
  if (is.na(delay) || delay < 0) delay <- 0
  dev_path <- .history_worker_dev_path()
  if (!requireNamespace("callr", quietly = TRUE)) {
    code <- paste(
      "a <- commandArgs(TRUE)",
      "if (as.numeric(a[[4L]]) > 0) Sys.sleep(as.numeric(a[[4L]]))",
      "options(shinyAssistantUI.history_index_entries = as.integer(a[[5L]]), shinyAssistantUI.history_index_bytes = as.numeric(a[[6L]]))",
      "if (nzchar(a[[7L]])) pkgload::load_all(a[[7L]], quiet = TRUE, helpers = FALSE, attach_testthat = FALSE)",
      "invisible(asNamespace('shinyAssistantUI')$.load_claude_history_index(a[[1L]], cache_root = a[[2L]], sdk_version = a[[3L]]))",
      sep = "; "
    )
    rscript <- file.path(R.home("bin"), if (.Platform$OS.type == "windows") "Rscript.exe" else "Rscript")
    return(processx::process$new(
      rscript,
      c("--vanilla", "-e", code, path, cache_root, as.character(sdk_version),
        format(delay, scientific = FALSE), as.character(limits$entries),
        format(limits$bytes, scientific = FALSE), dev_path %||% ""),
      env = c("current", R_LIBS = paste(.libPaths(), collapse = .Platform$path.sep)),
      stdin = NULL, stdout = NULL, stderr = NULL, cleanup = TRUE
    ))
  }
  callr::r_bg(
    function(path, cache_root, sdk_version, dev_path, entries, bytes, delay) {
      if (delay > 0) Sys.sleep(delay)
      options(
        shinyAssistantUI.history_index_entries = entries,
        shinyAssistantUI.history_index_bytes = bytes
      )
      if (!is.null(dev_path)) {
        pkgload::load_all(dev_path, quiet = TRUE, helpers = FALSE, attach_testthat = FALSE)
      }
      namespace <- asNamespace("shinyAssistantUI")
      index <- namespace$.load_claude_history_index(
        path, cache_root = cache_root, sdk_version = sdk_version
      )
      list(entries = length(index$entries), revision = index$revision)
    },
    args = list(
      path = path, cache_root = cache_root, sdk_version = sdk_version,
      dev_path = dev_path,
      entries = limits$entries, bytes = limits$bytes, delay = delay
    ),
    stdout = NULL, stderr = NULL, supervise = TRUE, package = FALSE
  )
}

# Did a finished worker fail? callr: get_result() errors; processx: non-zero exit.
.history_worker_failed <- function(process) {
  if (is.function(process$get_result)) {
    outcome <- tryCatch(process$get_result(), error = function(error) error)
    return(inherits(outcome, "error"))
  }
  status <- tryCatch(process$get_exit_status(), error = function(error) NA_integer_)
  !identical(as.integer(status), 0L)
}

# 0.5.8.9027: failed or unstartable background builds are retried after a
# growing delay (`shinyAssistantUI.history_index_retry_secs`, default 5, 15,
# 60, 300 s, then 300 s) instead of building the whole index synchronously on
# the main thread. Until the next attempt the request answers "pending"
# without reading the sidecar.
.history_index_failures <- new.env(parent = emptyenv())

.history_index_retry_delays <- function() {
  delays <- suppressWarnings(as.numeric(getOption(
    "shinyAssistantUI.history_index_retry_secs", c(5, 15, 60, 300)
  )))
  delays <- delays[is.finite(delays) & delays >= 0]
  if (!length(delays)) delays <- c(5, 15, 60, 300)
  delays
}

.history_index_note_failure <- function(sidecar) {
  previous <- get0(sidecar, envir = .history_index_failures, inherits = FALSE)
  count <- (if (is.list(previous)) previous$count else 0L) + 1L
  delays <- .history_index_retry_delays()
  delay <- delays[[min(count, length(delays))]]
  record <- list(count = count, next_at = as.numeric(Sys.time()) + delay)
  assign(sidecar, record, envir = .history_index_failures)
  record
}

# Unparsed bytes above which an index build or extension runs in a worker
# (`shinyAssistantUI.history_index_background_bytes`). 0.5.8.9044: default
# 4 MiB, the same as the SDK parse limit used by the delete path
# (`.history_sdk_background_bytes()`); at 16 MiB a turn-end reconcile after a
# large append parsed up to 16 MiB on the main loop.
.history_index_background_bytes <- function() {
  value <- suppressWarnings(as.numeric(getOption(
    "shinyAssistantUI.history_index_background_bytes", 4 * 1024^2
  ))[[1L]])
  if (is.na(value) || value < 0) value <- 4 * 1024^2
  value
}

# Non-blocking index request. Returns list(state = "ready", index = ...) or
# list(state = "pending") while a background worker builds a large index.
# Work below `.history_index_background_bytes()` (default 4 MiB of unparsed
# bytes) stays synchronous. Larger work only runs in a worker: a
# worker that fails or cannot start is retried with backoff (state "pending",
# `retry_at`), never replaced by a synchronous full build. Only a process with
# neither callr nor processx (or `background = FALSE`) builds synchronously.
#
# 0.5.9.9015: `defer_during_connect = TRUE` (history loaders) answers
# list(state = "pending", deferred = TRUE) instead of reading a large sidecar
# or parsing a large append on the main loop while a Claude CLI connection is
# initializing (`.aui_cold_connect_active()`); the loaders already poll a
# pending request every 0.25 s. Served from memory (valid index, small append)
# is never deferred.
.request_claude_history_index <- function(
    path, cache_root = .claude_history_cache_root(), sdk_version = NULL,
    background = TRUE, cached = NULL, defer_during_connect = FALSE) {
  token <- .aui_stall_enter("history_index_request")
  on.exit(.aui_stall_leave(token), add = TRUE)
  sdk_version <- as.character(sdk_version %||% utils::packageVersion("ClaudeAgentSDK"))
  source <- .claude_history_source(path)
  sidecar <- .claude_history_sidecar_path(source$path, cache_root)
  if (isTRUE(defer_during_connect) && isTRUE(.aui_cold_connect_active()) &&
      isTRUE(.history_index_would_block(source, sidecar, cached))) {
    return(list(state = "pending", sidecar = sidecar, deferred = TRUE))
  }
  job <- get0(sidecar, envir = .history_index_jobs, inherits = FALSE)
  if (!is.null(job)) {
    alive <- tryCatch(job$process$is_alive(), error = function(error) FALSE)
    if (alive) return(list(state = "pending", sidecar = sidecar, started = job$started))
    rm(list = sidecar, envir = .history_index_jobs)
    if (.history_worker_failed(job$process)) .history_index_note_failure(sidecar)
  }
  # 0.5.8.9036: the backoff only delays starting another worker. A valid
  # sidecar or a small append is still served during it; before, every request
  # answered "pending" for up to 300 s after one failed worker, and older
  # history pages of an active conversation came back empty.
  failure <- get0(sidecar, envir = .history_index_failures, inherits = FALSE)
  # An in-memory index from the caller is only a base to extend: it is
  # validated against the transcript exactly like the sidecar copy.
  # 0.5.8.9042: an index counts as appendable only when its prefix samples
  # still match (`.history_index_extendable()`). Before, a rewritten prefix
  # (compact, edit) with a small size change looked like a small append, and
  # the full rebuild then ran here on the main loop (8.6-13.6 s for 85-150 MB);
  # now all `complete_end` bytes are pending and a large rebuild goes to the
  # background worker.
  threshold <- .history_index_background_bytes()
  offload <- isTRUE(background) && isTRUE(.history_background_available())
  plan <- .history_index_plan(source$path, cache_root, cached = cached, source = source,
                              sidecar_above = if (offload) threshold else Inf)
  cached <- plan$cached
  pending_bytes <- plan$pending_bytes
  if (offload && pending_bytes > threshold) {
    if (is.list(failure) && as.numeric(Sys.time()) < failure$next_at) {
      return(list(state = "pending", sidecar = sidecar, retry_at = failure$next_at,
                  failures = failure$count))
    }
    process <- tryCatch(
      .start_history_index_worker(source$path, cache_root, sdk_version),
      error = function(error) NULL
    )
    if (!is.null(process)) {
      assign(sidecar, list(process = process, started = Sys.time()),
             envir = .history_index_jobs)
      return(list(state = "pending", sidecar = sidecar, started = Sys.time()))
    }
    failure <- .history_index_note_failure(sidecar)
    return(list(state = "pending", sidecar = sidecar, retry_at = failure$next_at,
                failures = failure$count))
  }
  index <- .load_claude_history_index(
    source$path, cache_root = cache_root, sdk_version = sdk_version,
    source = source, cached = cached
  )
  if (exists(sidecar, envir = .history_index_failures, inherits = FALSE)) {
    rm(list = sidecar, envir = .history_index_failures)
  }
  list(state = "ready", index = index)
}


# Bytes above which reading a sidecar or parsing appended lines counts as
# blocking while a CLI connection initializes
# (`shinyAssistantUI.history_defer_bytes`, default 1 MiB).
.history_index_defer_bytes <- function() {
  value <- suppressWarnings(as.numeric(getOption(
    "shinyAssistantUI.history_defer_bytes", 1024^2
  ))[[1L]])
  if (!is.finite(value) || value < 0) value <- 1024^2
  value
}

# Would serving `source` read a large sidecar or parse a large append on this
# thread? Only file sizes and the caller's in-memory index are looked at.
.history_index_would_block <- function(source, sidecar, cached = NULL) {
  limit <- .history_index_defer_bytes()
  memory <- if (is.list(cached) && identical(cached$source$path, source$path)) {
    .history_index_upgrade(cached)
  } else NULL
  if (isTRUE(.history_index_valid(memory, source))) return(FALSE)
  if (isTRUE(.history_index_extendable(memory, source))) {
    return(source$complete_end - as.numeric(memory$source$complete_end) > limit)
  }
  size <- suppressWarnings(file.size(sidecar))
  if (is.finite(size) && size > limit) return(TRUE)
  # No usable sidecar: the whole transcript would be parsed here unless it is
  # large enough for the background worker (which only starts a process).
  !is.finite(size) && source$complete_end > limit &&
    source$complete_end <= .history_index_background_bytes()
}

# Linear-time chain selection over integer parent indices. Same rules as the
# original list walk: every terminal record walks up to its nearest user or
# assistant ancestor (a leaf); the latest main-branch leaf (not sidechain, meta
# or team) wins, otherwise the latest leaf; the chain is its ancestor path.
# Parent lookups resolve to the first record with that uuid; cycles stop.
.claude_index_chain_positions <- function(columns) {
  count <- length(columns$uuid)
  if (!count) return(integer())
  uuids <- columns$uuid
  parents <- columns$parent
  first_index <- match(uuids, uuids)
  parent_index <- match(parents, uuids)
  conversational <- columns$type == "user" | columns$type == "assistant"
  terminals <- which(!(uuids %in% parents[!is.na(parents)]))
  # Walk all terminals upward together until each reaches a conversational
  # record or the root; at most `count` steps bounds parent cycles.
  current <- terminals
  leaf <- rep(NA_integer_, length(terminals))
  active <- rep(TRUE, length(terminals))
  steps <- 0L
  while (any(active) && steps <= count) {
    open <- which(active)
    at <- current[open]
    hit <- conversational[at]
    leaf[open[hit]] <- at[hit]
    active[open[hit]] <- FALSE
    moving <- open[!hit]
    current[moving] <- parent_index[current[moving]]
    active[moving[is.na(current[moving])]] <- FALSE
    steps <- steps + 1L
  }
  leaves <- leaf[!is.na(leaf)]
  if (!length(leaves)) return(integer())
  main <- leaves[columns$main[leaves]]
  pool <- if (length(main)) main else leaves
  current <- pool[[which.max(first_index[pool])]]
  visited <- logical(count)
  path <- integer(count)
  length_path <- 0L
  while (!is.na(current)) {
    key <- first_index[[current]]
    if (visited[[key]]) break
    visited[[key]] <- TRUE
    length_path <- length_path + 1L
    path[[length_path]] <- current
    current <- parent_index[[current]]
  }
  rev(path[seq_len(length_path)])
}

.claude_index_chain <- function(entries) {
  if (!length(entries)) return(list())
  entries[.claude_index_chain_positions(.history_index_columns(entries))]
}

# 0.5.8.9036: the path from the root to the record `uuid` (its ancestors and
# itself), with the same parent rules as `.claude_index_chain_positions()`.
# Empty when the record is not in the index.
.claude_index_ancestor_positions <- function(columns, uuid) {
  uuids <- columns$uuid
  start <- match(uuid, uuids)
  if (is.na(start)) return(integer())
  parent_index <- match(columns$parent, uuids)
  visited <- logical(length(uuids))
  path <- integer(length(uuids))
  length_path <- 0L
  current <- start
  while (!is.na(current) && !visited[[current]]) {
    visited[[current]] <- TRUE
    length_path <- length_path + 1L
    path[[length_path]] <- current
    current <- parent_index[[current]]
  }
  rev(path[seq_len(length_path)])
}

# Units of the latest chain, or (with `anchor`, a record uuid) of the path that
# ends at that record. Older pages use the anchor: the units before a record
# never change when the transcript only grows, whatever the latest leaf is
# (a reply in progress, a new compact boundary).
.claude_index_units <- function(index, anchor = NULL) {
  columns <- .history_index_columns_for(index)
  positions <- if (is.null(anchor)) .claude_index_chain_positions(columns) else
    .claude_index_ancestor_positions(columns, anchor)
  chain <- index$entries[positions]
  carrier_positions <- positions[columns$results[positions] > 0L]
  empty <- list(chain = chain, units = list(), unit_positions = list(),
                chain_ids = columns$uuid[positions], columns = columns,
                carriers = index$entries[carrier_positions],
                carrier_positions = carrier_positions)
  if (!length(positions)) return(empty)
  type <- columns$type[positions]
  keep <- (type == "user" | type == "assistant") & columns$main[positions] &
    columns$renderable[positions]
  visible <- positions[keep]
  if (!length(visible)) return(empty)
  # A non-compact user record opens a unit; the first visible record always does.
  opens <- columns$type[visible] == "user" & !columns$compact[visible]
  opens[[1L]] <- TRUE
  group <- factor(cumsum(opens))
  unit_positions <- unname(split(visible, group))
  empty$units <- lapply(unit_positions, function(at) index$entries[at])
  empty$unit_positions <- unit_positions
  empty
}

# `anchor` (0.5.8.9036, optional field `a`): uuid of the first record of the
# oldest unit already sent. With it the next page is found by record, so the
# cursor stays usable after the transcript grows (the revision changes).
.encode_history_cursor <- function(traversal_id, revision, upper, anchor = NULL) {
  value <- list(v = 1L, t = traversal_id, r = revision, u = as.integer(upper))
  if (is.character(anchor) && length(anchor) == 1L && !is.na(anchor) && nzchar(anchor)) {
    value$a <- anchor
  }
  payload <- as.character(jsonlite::toJSON(value, auto_unbox = TRUE))
  base64enc::base64encode(charToRaw(payload))
}

.decode_history_cursor <- function(cursor) {
  if (!is.character(cursor) || length(cursor) != 1L || is.na(cursor) || !nzchar(cursor)) return(NULL)
  tryCatch({
    value <- jsonlite::fromJSON(
      rawToChar(base64enc::base64decode(cursor)), simplifyVector = FALSE
    )
    if (!is.list(value) || !identical(as.integer(value$v), 1L) ||
        !is.character(value$t) || !is.character(value$r) ||
        is.null(value$u)) return(NULL)
    value$u <- as.integer(value$u)
    if (is.na(value$u) || value$u < 0L) return(NULL)
    if (!is.null(value$a) && !(is.character(value$a) && length(value$a) == 1L &&
                               !is.na(value$a) && nzchar(value$a))) return(NULL)
    value
  }, error = function(error) NULL)
}

.read_claude_index_entries <- function(index, selected_ids, dependencies, chain = NULL,
                                       chain_ids = NULL) {
  required <- unique(c(as.character(selected_ids), as.character(dependencies)))
  chain <- chain %||% .claude_index_chain(index$entries)
  if (!length(chain)) return(list())
  chain_ids <- chain_ids %||% vapply(chain, `[[`, character(1), "uuid")
  metadata <- chain[chain_ids %in% required]
  if (!length(metadata)) return(list())
  connection <- file(index$source$path, open = "rb")
  on.exit(close(connection), add = TRUE)
  lapply(metadata, function(item) {
    seek(connection, where = item$start, origin = "start")
    bytes <- readBin(connection, what = "raw", n = item$end - item$start)
    while (length(bytes) && tail(bytes, 1L) %in% as.raw(c(10L, 13L))) bytes <- head(bytes, -1L)
    entry <- jsonlite::parse_json(rawToChar(bytes), simplifyVector = FALSE)
    out <- list(
      type = entry[["type"]], uuid = entry[["uuid"]] %||% "",
      session_id = entry[["sessionId"]] %||% "",
      message = entry[["message"]],
      is_compact_summary = entry[["isCompactSummary"]],
      is_visible_in_transcript_only = entry[["isVisibleInTranscriptOnly"]]
    )
    # 0.5.9.9024: the time of a task notification shown before a CLI turn.
    if (identical(entry[["type"]], "user")) out$timestamp <- entry[["timestamp"]]
    # 0.5.8.9034: only a Bash result's output fields; other tool_use_result
    # values (file contents) stay out of memory.
    bash <- .claude_bash_tool_result(entry[["toolUseResult"]])
    if (!is.null(bash)) out$tool_use_result <- bash
    # 0.5.8.9059: Edit/MultiEdit patch hunks only (line-budgeted), for real
    # line numbers in history diffs.
    patch <- if (is.null(bash)) .claude_edit_patch(entry[["toolUseResult"]])
    if (!is.null(patch)) out$edit_patch <- patch
    out
  })
}

# Uuids of chain records carrying a tool_result for any of `tool_ids`.
.claude_index_dependency_ids <- function(chain, tool_ids) {
  if (!length(tool_ids) || !length(chain)) return(character())
  carriers <- Filter(function(entry) length(entry$tool_results) > 0L, chain)
  if (!length(carriers)) return(character())
  hits <- vapply(carriers, function(entry) any(entry$tool_results %in% tool_ids), logical(1))
  vapply(carriers[hits], `[[`, character(1), "uuid")
}

# Convert units [lower, upper] (or `unit_indices`) of a `.claude_index_units()` result.
.claude_index_convert_units <- function(index, indexed, lower, upper,
                                        decisions = list(), metadata = list(),
                                        unit_indices = NULL) {
  if (is.null(unit_indices)) {
    if (upper < lower || lower < 1L) return(list())
    unit_indices <- seq.int(lower, upper)
  }
  if (!length(unit_indices)) return(list())
  selected <- unlist(indexed$units[unit_indices], recursive = FALSE)
  selected_ids <- vapply(selected, `[[`, character(1), "uuid")
  tool_ids <- unique(unlist(lapply(selected, `[[`, "tool_uses"), use.names = FALSE))
  dependency_ids <- .claude_index_dependency_ids(indexed$carriers %||% indexed$chain, tool_ids)
  # 0.5.9.9024: hidden notification records before the page's assistant records.
  dependency_ids <- c(dependency_ids, .claude_index_notice_ids(
    indexed$chain, indexed$chain_ids, selected_ids
  ))
  raw_messages <- .read_claude_index_entries(
    index, selected_ids, dependency_ids, chain = indexed$chain, chain_ids = indexed$chain_ids
  )
  converted <- .claude_msgs_to_thread(raw_messages, decisions = decisions, metadata = metadata)
  Filter(function(message) sub("^h-", "", message$id) %in% selected_ids, converted)
}

.history_reconcile_limits <- function() {
  bytes <- suppressWarnings(as.numeric(getOption(
    "shinyAssistantUI.history_reconcile_bytes", 16 * 1024^2
  ))[[1L]])
  units <- suppressWarnings(as.numeric(getOption(
    "shinyAssistantUI.history_reconcile_units", 200L
  ))[[1L]])
  page <- suppressWarnings(as.numeric(getOption(
    "shinyAssistantUI.history_reconcile_page", 50L
  ))[[1L]])
  if (is.na(bytes) || bytes < 0) bytes <- 16 * 1024^2
  if (is.na(units) || units < 1) units <- 200
  if (is.na(page) || page < 1) page <- 50
  list(bytes = bytes, units = units, page = page)
}

# OPT-012: traversal id of the paging cursor published with a bounded tail.
# It is derived from the index revision only, so the session loader can verify
# it against the transcript it resolves itself (the revision hashes the path,
# size, mtime and content samples); a changed transcript makes it stale.
.history_tail_traversal_id <- function(revision) {
  paste0("tail-", .history_hash_text(c("history-tail-v1", as.character(revision))))
}

# Newest complete units whose raw bytes (records plus the tool results they
# depend on) fit `max_bytes`, at most `max_units`; always at least the newest
# unit. Small sessions convert their whole history, huge ones a bounded tail.
# OPT-012: a bounded tail is further cut to one history page (`max_page`
# records, the same unit rule as `.claude_index_page()`), so the browser keeps
# it whole within its message window and can page older units with the cursor.
# The first converted unit position is returned as attribute `tail_lower`.
# `cache` (an environment owned by the caller) keeps each unit's converted
# messages keyed by the unit's records and tool-result dependencies, so a new
# turn converts only new or changed units. Callers must drop the cache when
# decisions/metadata change.
.claude_index_tail_messages <- function(
    index, decisions = list(), metadata = list(),
    max_bytes = .history_reconcile_limits()$bytes,
    cache = NULL,
    max_units = .history_reconcile_limits()$units,
    max_page = .history_reconcile_limits()$page) {
  max_bytes <- suppressWarnings(as.numeric(max_bytes)[[1L]])
  if (is.na(max_bytes) || max_bytes < 0) max_bytes <- 16 * 1024^2
  max_units <- suppressWarnings(as.numeric(max_units)[[1L]])
  if (is.na(max_units) || max_units < 1) max_units <- 200
  indexed <- .claude_index_units(index)
  units <- indexed$units
  if (!length(units)) return(list())
  columns <- indexed$columns
  carriers <- indexed$carriers
  per_carrier <- lengths(lapply(carriers, `[[`, "tool_results"))
  result_ids <- unlist(lapply(carriers, `[[`, "tool_results"), use.names = FALSE)
  at <- indexed$carrier_positions
  result_sizes <- rep(columns$end[at] - columns$start[at], per_carrier)
  # No tool-result carriers (a tool-free conversation): paste0() of empty
  # vectors with a literal "@" would yield one "@" and break rep().
  result_keys <- if (length(at)) {
    rep(paste0(columns$uuid[at], "@", sprintf("%.0f", columns$start[at])), per_carrier)
  } else character()
  tools_of <- function(position) {
    unique(unlist(lapply(units[[position]], `[[`, "tool_uses"), use.names = FALSE))
  }
  upper <- length(units)
  # Bytes of each unit the loop below can reach (the newest `max_units`): its
  # own records plus the results of its tool calls. Computed together, with the
  # result bytes summed per tool id once, instead of matching every result id
  # against each unit's tools (0.5.8.9058).
  reach <- seq.int(max(1L, upper - as.integer(ceiling(min(max_units, upper))) + 1L), upper)
  own <- vapply(reach, function(position) {
    rows <- indexed$unit_positions[[position]]
    sum(columns$end[rows] - columns$start[rows])
  }, numeric(1))
  dependent <- numeric(length(reach))
  if (length(result_ids)) {
    by_id <- rowsum(result_sizes, result_ids, reorder = FALSE)
    reach_tools <- lapply(reach, tools_of)
    counts <- lengths(reach_tools)
    sizes <- by_id[match(unlist(reach_tools, use.names = FALSE), rownames(by_id)), 1L]
    sizes[is.na(sizes)] <- 0
    # Byte counts are whole numbers, so the cumulative differences are exact.
    totals <- c(0, cumsum(sizes))
    ends <- cumsum(counts)
    dependent <- totals[ends + 1L] - totals[ends - counts + 1L]
  }
  unit_bytes <- numeric(upper)
  unit_bytes[reach] <- own + dependent
  bytes_of <- function(position) unit_bytes[[position]]
  lower <- upper
  total <- bytes_of(upper)
  while (lower > 1L && (upper - lower + 1L) < max_units) {
    candidate <- bytes_of(lower - 1L)
    if (total + candidate > max_bytes) break
    lower <- lower - 1L
    total <- total + candidate
  }
  if (lower > 1L) {
    max_page <- suppressWarnings(as.numeric(max_page)[[1L]])
    if (is.na(max_page) || max_page < 1) max_page <- 50
    lower <- max(lower, .history_unit_bounds(units, upper, max_page)$lower)
  }
  if (!is.environment(cache)) {
    converted <- .claude_index_convert_units(index, indexed, lower, upper, decisions, metadata)
    attr(converted, "tail_lower") <- as.integer(lower)
    attr(converted, "tail_anchor") <- units[[lower]][[1L]]$uuid
    return(converted)
  }
  positions <- seq.int(lower, upper)
  selected_tools <- lapply(positions, tools_of)
  wanted <- unique(unlist(selected_tools, use.names = FALSE))
  hit <- if (length(wanted) && length(result_ids)) {
    !is.na(match(result_ids, wanted))
  } else logical(length(result_ids))
  hit_ids <- result_ids[hit]
  hit_keys <- result_keys[hit]
  keys <- vapply(seq_along(positions), function(offset) {
    rows <- indexed$unit_positions[[positions[[offset]]]]
    tools <- selected_tools[[offset]]
    text <- paste(c(
      index$source$path,
      paste0(columns$uuid[rows], "@", sprintf("%.0f", columns$start[rows])),
      "|", if (length(tools)) sort(unique(hit_keys[hit_ids %in% tools])) else character()
    ), collapse = "\034")
    .history_digest_raw(charToRaw(enc2utf8(text)))
  }, character(1))
  missing <- !vapply(keys, exists, logical(1), envir = cache, inherits = FALSE,
                     USE.NAMES = FALSE)
  if (any(missing)) {
    converted <- .claude_index_convert_units(
      index, indexed, decisions = decisions, metadata = metadata,
      unit_indices = positions[missing]
    )
    owner_offsets <- which(missing)
    owner <- unlist(lapply(owner_offsets, function(offset) {
      rep(offset, length(indexed$unit_positions[[positions[[offset]]]]))
    }), use.names = FALSE)
    names(owner) <- unlist(lapply(owner_offsets, function(offset) {
      columns$uuid[indexed$unit_positions[[positions[[offset]]]]]
    }), use.names = FALSE)
    message_owner <- owner[sub("^h-", "", vapply(converted, function(message) {
      as.character(message$id %||% "")
    }, character(1)))]
    for (offset in owner_offsets) {
      assign(keys[[offset]], converted[!is.na(message_owner) & message_owner == offset],
             envir = cache)
    }
  }
  stale <- setdiff(ls(cache, all.names = TRUE), keys)
  if (length(stale)) rm(list = stale, envir = cache)
  converted <- unlist(lapply(keys, get, envir = cache, inherits = FALSE),
                      recursive = FALSE) %||% list()
  attr(converted, "tail_lower") <- as.integer(lower)
  attr(converted, "tail_anchor") <- units[[lower]][[1L]]$uuid
  converted
}


.history_stale_page <- function(revision = NULL) {
  structure(list(
    messages = list(), cursor = NULL, has_more = FALSE,
    revision = revision, stale = TRUE
  ), class = c("shinyAssistantUI_history_page", "list"))
}

# 0.5.8.9036: an older page that could not be read. The cursor is returned so
# the page can ask again; `has_more` stays TRUE.
.history_error_page <- function(cursor, error) {
  structure(list(
    messages = list(), cursor = cursor, has_more = TRUE,
    revision = NULL, stale = FALSE, error = error
  ), class = c("shinyAssistantUI_history_page", "list"))
}

.history_unit_bounds <- function(units, upper, limit) {
  upper <- min(length(units), as.integer(upper))
  if (upper <= 0L) return(list(lower = 0L, upper = 0L, next_upper = 0L))
  candidate <- upper
  selected_lower <- upper
  count <- 0L
  repeat {
    unit_size <- length(units[[candidate]])
    if (count > 0L && count + unit_size > limit) break
    selected_lower <- candidate
    count <- count + unit_size
    if (candidate == 1L || count >= limit) break
    candidate <- candidate - 1L
  }
  list(lower = selected_lower, upper = upper, next_upper = selected_lower - 1L)
}

.history_thread_units <- function(messages) {
  units <- list()
  for (message in messages) {
    if (identical(message$role, "user") || !length(units)) {
      units[[length(units) + 1L]] <- list(message)
    } else {
      units[[length(units)]][[length(units[[length(units)]]) + 1L]] <- message
    }
  }
  units
}

.claude_index_page <- function(index, cursor = NULL, limit = 50L,
                               traversal_id, decisions = list(), metadata = list()) {
  limit <- suppressWarnings(as.integer(limit)[[1L]])
  if (is.na(limit) || limit < 1L) limit <- 50L
  limit <- min(limit, 200L)
  decoded <- if (is.null(cursor)) NULL else .decode_history_cursor(cursor)
  if (!is.null(cursor) && (is.null(decoded) || !identical(decoded$t, traversal_id))) {
    return(.history_stale_page(index$revision))
  }
  anchor <- decoded$a
  if (!is.null(decoded) && is.null(anchor) && !identical(decoded$r, index$revision)) {
    # A cursor without an anchor (before 0.5.8.9036) addresses unit positions
    # of one revision only.
    return(.history_stale_page(index$revision))
  }
  indexed <- .claude_index_units(index, anchor = anchor)
  units <- indexed$units
  if (!is.null(anchor)) {
    # The anchor opens the last unit of its own path; the page is what precedes it.
    first_ids <- vapply(units, function(unit) unit[[1L]]$uuid %||% "", character(1))
    if (!length(units) || !identical(first_ids[[length(units)]], anchor)) {
      return(.history_stale_page(index$revision))
    }
    upper <- length(units) - 1L
  } else {
    upper <- if (is.null(decoded)) length(units) else min(length(units), decoded$u)
  }
  if (upper <= 0L) {
    return(structure(list(
      messages = list(), cursor = NULL, has_more = FALSE,
      revision = index$revision, stale = FALSE
    ), class = c("shinyAssistantUI_history_page", "list")))
  }
  bounds <- .history_unit_bounds(units, upper, limit)
  lower <- bounds$lower
  converted <- .claude_index_convert_units(
    index, indexed, lower, upper, decisions = decisions, metadata = metadata
  )
  next_upper <- bounds$next_upper
  structure(list(
    messages = converted,
    cursor = if (next_upper > 0L) .encode_history_cursor(
      traversal_id, index$revision, next_upper,
      anchor = units[[lower]][[1L]]$uuid
    ) else NULL,
    has_more = next_upper > 0L,
    revision = index$revision,
    stale = FALSE
  ), class = c("shinyAssistantUI_history_page", "list"))
}

# Plan 173's sidecar index locates transcripts through the SDK's private
# `.find_session_file(session_id, directory)`. The gate checks that signature
# (the real contract) instead of an upper version bound: an upper bound turned
# the index off on SDK 0.3.x, whose finder is unchanged, and every reconcile then
# re-parsed the whole transcript on the Job's main thread. The result is cached
# per SDK version, so a reconcile does not repeat the reflection.
.claude_history_index_cache <- new.env(parent = emptyenv())

.claude_history_index_check <- function(version, finder) {
  if (is.null(version) || version < "0.2.5") {
    return(list(ok = FALSE, reason = "unsupported-sdk-version"))
  }
  if (!is.function(finder)) {
    return(list(ok = FALSE, reason = "unsupported-private-path-api"))
  }
  parameters <- formals(finder)
  arg_names <- names(parameters) %||% character()
  extra <- parameters[-seq_len(min(2L, length(parameters)))]
  extras_optional <- all(vapply(extra, function(value) {
    !(is.symbol(value) && identical(as.character(value), ""))
  }, logical(1)))
  if (length(arg_names) < 2L || !identical(arg_names[1:2], c("session_id", "directory")) ||
      !extras_optional) {
    return(list(ok = FALSE, reason = "unsupported-private-path-api"))
  }
  list(ok = TRUE, version = as.character(version), finder = finder)
}

.claude_history_index_sdk_version <- function() {
  if (isNamespaceLoaded("ClaudeAgentSDK")) {
    return(tryCatch(
      package_version(getNamespaceVersion("ClaudeAgentSDK")),
      error = function(error) NULL
    ))
  }
  tryCatch(utils::packageVersion("ClaudeAgentSDK"), error = function(error) NULL)
}

.claude_history_index_capability <- function() {
  version <- .claude_history_index_sdk_version()
  key <- if (is.null(version)) "<none>" else as.character(version)
  cached <- .claude_history_index_cache[[key]]
  if (is.list(cached)) return(cached)
  finder <- if (is.null(version)) NULL else tryCatch(
    utils::getFromNamespace(".find_session_file", "ClaudeAgentSDK"),
    error = function(error) NULL
  )
  result <- .claude_history_index_check(version, finder)
  # Do not cache "no SDK": it may be installed later in the same process.
  if (!is.null(version)) .claude_history_index_cache[[key]] <- result
  result
}

.fallback_history_page <- function(messages, cursor = NULL, limit = 50L,
                                   traversal_id, revision) {
  decoded <- if (is.null(cursor)) NULL else .decode_history_cursor(cursor)
  if (!is.null(cursor) && (is.null(decoded) || !identical(decoded$t, traversal_id) ||
      !identical(decoded$r, revision))) return(.history_stale_page(revision))
  limit <- suppressWarnings(as.integer(limit)[[1L]])
  if (is.na(limit) || limit < 1L) limit <- 50L
  limit <- min(limit, 200L)
  units <- .history_thread_units(messages)
  upper <- if (is.null(decoded)) length(units) else min(length(units), decoded$u)
  bounds <- .history_unit_bounds(units, upper, limit)
  selected <- if (bounds$lower > 0L) {
    unlist(units[seq.int(bounds$lower, bounds$upper)], recursive = FALSE)
  } else {
    list()
  }
  next_upper <- bounds$next_upper
  structure(list(
    messages = selected,
    cursor = if (next_upper > 0L) .encode_history_cursor(
      traversal_id, revision, next_upper
    ) else NULL,
    has_more = next_upper > 0L,
    revision = revision,
    stale = FALSE
  ), class = c("shinyAssistantUI_history_page", "list"))
}

# Per-turn reconciler snapshots ---------------------------------------------------

.history_file_stamps <- function(paths) {
  paths <- as.character(paths %||% character())
  if (!length(paths)) return(character())
  info <- suppressWarnings(file.info(paths, extra_cols = FALSE))
  paste(paths, format(as.numeric(info$size), scientific = FALSE),
        format(as.numeric(info$mtime), digits = 17, scientific = FALSE), sep = "\034")
}

.claude_history_index_pending_error <- function() {
  structure(
    simpleError("Indexing large conversation history..."),
    class = c("claude_history_index_pending", "simpleError", "error", "condition")
  )
}

# Snapshot reader for `.new_claude_transcript_reconciler()`. For supported SDKs
# it reads through the incremental sidecar index: an unchanged transcript (size,
# mtime, complete end, head/tail and prefix samples) plus unchanged decision and
# metadata files returns the previous snapshot object without parsing; a grown
# transcript parses only the appended lines and converts the bounded newest
# units. A large first build in the background worker surfaces as a retryable
# `claude_history_index_pending` error. Without the index (unsupported SDK, no
# transcript path, index failure) it uses `fallback`, the SDK full parse.
.new_claude_history_snapshot_reader <- function(
    capability = .claude_history_index_capability,
    cache_root = .claude_history_cache_root(),
    decisions = function() list(),
    metadata = function() list(),
    stamp_paths = function() character(),
    fallback) {
  memo <- new.env(parent = emptyenv())
  memo_order <- character()
  memo_limit <- 4L
  function(thread_id, session_id, project) {
    directory <- project
    if (is.null(directory) || !length(directory) || is.na(directory[[1L]]) ||
        !nzchar(as.character(directory[[1L]]))) {
      directory <- NULL
    } else {
      directory <- as.character(directory[[1L]])
    }
    supported <- tryCatch(capability(), error = function(error) list(ok = FALSE))
    path <- if (isTRUE(supported$ok)) tryCatch(
      supported$finder(session_id, directory),
      error = function(error) NULL
    ) else NULL
    if (is.null(path) || !is.character(path) || length(path) != 1L || is.na(path) ||
        !file.exists(path)) {
      return(fallback(thread_id, session_id, project))
    }
    key <- paste(directory %||% "", session_id %||% "", thread_id %||% "", sep = "\034")
    stamps <- .history_file_stamps(stamp_paths())
    source <- tryCatch(.claude_history_source(path), error = function(error) NULL)
    if (is.null(source)) return(fallback(thread_id, session_id, project))
    identity_of <- function(source) list(
      version = supported$version, path = source$path, size = source$size,
      mtime = source$mtime, complete_end = source$complete_end,
      sample_hash = source$sample_hash, prefix_probe = source$prefix_probe,
      stamps = stamps
    )
    cached <- get0(key, envir = memo, inherits = FALSE)
    unit_cache <- if (!is.null(cached) && identical(cached$stamps, stamps) &&
                      is.environment(cached$units)) cached$units else new.env(parent = emptyenv())
    if (!is.null(cached) && identical(cached$identity, identity_of(source))) {
      return(cached$snapshot)
    }
    result <- tryCatch(
      .request_claude_history_index(
        path, cache_root = cache_root, sdk_version = supported$version, background = TRUE,
        cached = cached$index
      ),
      error = function(error) NULL
    )
    if (is.null(result)) return(fallback(thread_id, session_id, project))
    if (identical(result$state, "pending")) stop(.claude_history_index_pending_error())
    snapshot <- .claude_index_tail_messages(
      result$index, decisions = decisions(), metadata = metadata(), cache = unit_cache
    )
    # OPT-012: a bounded tail publishes the loader cursor for the older units
    # (deterministic per revision, so stable reads keep equal fingerprints).
    tail_lower <- attr(snapshot, "tail_lower") %||% 1L
    tail_anchor <- attr(snapshot, "tail_anchor")
    attr(snapshot, "tail_lower") <- NULL
    attr(snapshot, "tail_anchor") <- NULL
    if (tail_lower > 1L) {
      attr(snapshot, "history_page") <- list(
        cursor = .encode_history_cursor(
          .history_tail_traversal_id(result$index$revision),
          result$index$revision, tail_lower - 1L,
          anchor = tail_anchor
        ),
        has_more = TRUE
      )
    }
    index <- result$index
    index$sidecar_path <- NULL
    assign(key, list(
      identity = identity_of(index$source), snapshot = snapshot,
      index = index, units = unit_cache, stamps = stamps
    ), envir = memo)
    # Bound retained indexes/snapshots to the most recently reconciled threads.
    memo_order <<- c(setdiff(memo_order, key), key)
    while (length(memo_order) > memo_limit) {
      rm(list = memo_order[[1L]], envir = memo)
      memo_order <<- memo_order[-1L]
    }
    snapshot
  }
}

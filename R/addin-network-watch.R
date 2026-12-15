# RStudio addin — network evidence around a blank Viewer (Plan 212, 0.5.7.9054).
#
# A blank Viewer is usually the Workbench IDE re-initialising its panes after it lost
# its connection to the server; the addin's Background Job keeps running. To tell a
# network blip from other causes, the page (Background Job only, addon `networkWatch`):
#   * sends a heartbeat `<id>_page_ping` every `heartbeatSecs` with its view of the
#     network (round-trip times of the last minute, offline events), which the Job
#     answers with `<id>:page-pong` (the page measures the round trip);
#   * keeps offline/online, WebSocket close/open and page-left events in browser
#     storage and reports them as diagnostics (`network_event`, `heartbeat_summary`)
#     once it can, or the next page (the one the Viewer restore brings back) does.
# The Job puts the page's last report into the page_session end row. Only times,
# counts and close codes are kept: no addresses, URLs or content.
#
#   config$addons$networkWatch = list(version = 1L, key, heartbeatSecs)
#   input  `<id>_page_ping`  list(seq, rttP50Ms, rttMaxMs, offlineCount, offlineAgoMs)
#   output `<id>:page-pong`  list(seq)

.network_heartbeat_secs <- function() {
  value <- suppressWarnings(as.numeric(getOption("shinyAssistantUI.network_heartbeat_secs", 15))[1L])
  if (length(value) != 1L || is.na(value) || !is.finite(value) || value < 0) return(15)
  if (value == 0) return(0)
  max(5, value)
}

# 0.5.8.9039: the storage key for an addin mode (e.g. "claude-chat") and user: a
# hash, so neither the user name nor the Job nonce reaches the page. Fixed across
# Jobs, so the page of a new Job reports what the previous Job's page left (each
# page keeps its own random id; the per-key size limits are unchanged). Records
# left under the earlier random per-process keys are simply not read.
.network_watch_key <- function(mode, user = Sys.info()[["user"]]) {
  user <- as.character(user %||% "")[1L]
  if (is.na(user)) user <- ""
  hash <- .aui_raw_hash(charToRaw(paste("shinyAssistantUI-network-watch", user, mode, sep = "\n")))
  if (!is.character(hash) || is.na(hash) || nchar(hash) < 16L) return(NULL)
  substr(hash, 1L, 16L)
}

# One per Job process. `key` names the page's browser storage. Without a `mode` it
# is random per process (the Job's nonce never reaches the page).
.new_network_watch <- function(heartbeat_secs = .network_heartbeat_secs(), mode = NULL,
                               key = if (is.null(mode)) .diagnostics_hex_token(n = 8L) else .network_watch_key(mode)) {
  if (is.null(key)) key <- .diagnostics_hex_token(n = 8L)
  if (is.null(key)) key <- format(as.hexmode(sample.int(2^30, 2L)), width = 8L)
  list(key = paste(key, collapse = ""), heartbeat_secs = heartbeat_secs)
}

.network_ms <- function(value) {
  value <- suppressWarnings(as.numeric(value))
  if (length(value) != 1L || is.na(value) || !is.finite(value) || value < 0 || value > 2^40) return(0)
  round(value)
}

.network_ping_clean <- function(msg) {
  if (!is.list(msg)) return(NULL)
  seq <- suppressWarnings(as.numeric(msg$seq))
  if (length(seq) != 1L || is.na(seq) || !is.finite(seq) || seq < 0) return(NULL)
  offline_ago <- if (is.null(msg$offlineAgoMs)) NA_real_ else .network_ms(msg$offlineAgoMs)
  list(
    seq = round(seq),
    rttP50Ms = .network_ms(msg$rttP50Ms),
    rttMaxMs = .network_ms(msg$rttMaxMs),
    offlineCount = .network_ms(msg$offlineCount),
    offlineAgoMs = offline_ago
  )
}

# Zeros for page_session rows with no network report (start, restore, no heartbeat).
.network_empty_stats <- function() {
  list(pings = 0, pingAgoMs = 0, rttP50Ms = 0, rttMaxMs = 0, offlineCount = 0, offlineAgoMs = 0)
}

# Per Shiny session: answer the heartbeat and keep the page's last report.
# Returns the addon config and `stats()`, the summary at the time it is called.
.bind_network_watch <- function(watch, session, input_id, now = function() as.numeric(Sys.time())) {
  id <- as.character(input_id)[[1L]]
  state <- new.env(parent = emptyenv())
  state$pings <- 0
  state$last_at <- NULL
  state$last <- NULL
  shiny::observeEvent(session$input[[paste0(id, "_page_ping")]], {
    ping <- .network_ping_clean(session$input[[paste0(id, "_page_ping")]])
    if (is.null(ping)) return(invisible(NULL))
    state$pings <- state$pings + 1
    state$last_at <- now()
    state$last <- ping
    tryCatch(session$sendCustomMessage(paste0(id, ":page-pong"), list(seq = ping$seq)),
             error = function(e) NULL)
    invisible(NULL)
  }, ignoreNULL = TRUE, ignoreInit = FALSE)
  stats <- function() {
    out <- .network_empty_stats()
    if (is.null(state$last_at)) return(out)
    since <- max(0, (now() - state$last_at) * 1000)
    out$pings <- state$pings
    out$pingAgoMs <- round(since)
    out$rttP50Ms <- state$last$rttP50Ms
    out$rttMaxMs <- state$last$rttMaxMs
    out$offlineCount <- state$last$offlineCount
    out$offlineAgoMs <- if (is.na(state$last$offlineAgoMs)) NA_real_ else round(state$last$offlineAgoMs + since)
    out
  }
  list(addon = list(version = 1L, key = watch$key, heartbeatSecs = watch$heartbeat_secs),
       stats = stats)
}

# Network rows (network_event, heartbeat_summary, page_session) within `window`
# seconds of the last page departure, at the time they happened: a row reported
# later carries `delayMs`, so it happened at ts - delayMs / 1000.
# Usage when the Viewer went blank: shinyAssistantUI:::.addin_network_report()
.addin_network_report <- function(dir = NULL, window = 60, files = 5L) {
  empty <- data.frame(at = numeric(), offset_s = numeric(), event = character(), kind = character(),
                      replay = character(), detail = character(), stringsAsFactors = FALSE)
  if (!requireNamespace("jsonlite", quietly = TRUE)) return(empty)
  if (is.null(dir)) dir <- tryCatch(.diagnostics_default_dir(), error = function(e) NULL)
  if (is.null(dir) || !dir.exists(dir)) return(empty)
  paths <- list.files(dir, pattern = "^diag-v1-.*\\.jsonl$", full.names = TRUE)
  if (!length(paths)) return(empty)
  paths <- head(paths[order(file.info(paths)$mtime, decreasing = TRUE)], files)
  rows <- unlist(lapply(paths, function(p) tryCatch(readLines(p, warn = FALSE), error = function(e) character())))
  rows <- rows[grepl('"event":"(network_event|heartbeat_summary|page_session)"', rows)]
  parsed <- lapply(rows, function(line) tryCatch(jsonlite::fromJSON(line, simplifyVector = FALSE),
                                                 error = function(e) NULL))
  parsed <- Filter(Negate(is.null), parsed)
  if (!length(parsed)) return(empty)
  at_of <- function(r) as.numeric(r$ts) - (as.numeric(r$metrics$delayMs %||% 0) / 1000)
  ends <- Filter(function(r) identical(r$event, "page_session") && identical(r$metrics$phase, "end"), parsed)
  if (!length(ends)) return(empty)
  left_at <- max(vapply(ends, function(r) as.numeric(r$ts), numeric(1)))
  detail_of <- function(r) {
    m <- r$metrics[setdiff(names(r$metrics), c("kind", "replay", "delayMs", "phase"))]
    paste(names(m), unlist(m), sep = "=", collapse = " ")
  }
  out <- lapply(parsed, function(r) {
    at <- at_of(r)
    if (abs(at - left_at) > window) return(NULL)
    data.frame(at = at, offset_s = at - left_at, event = r$event,
               kind = as.character(r$metrics$kind %||% r$metrics$phase %||% ""),
               replay = as.character(r$metrics$replay %||% ""), detail = detail_of(r),
               stringsAsFactors = FALSE)
  })
  out <- do.call(rbind, Filter(Negate(is.null), out))
  if (is.null(out)) return(structure(empty, left_at = left_at))
  out <- out[order(out$at), , drop = FALSE]
  rownames(out) <- NULL
  attr(out, "left_at") <- left_at
  out
}

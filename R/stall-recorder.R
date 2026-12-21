# 0.5.8.9048: main-loop stall recorder (Job only).
#
# Synchronous calls that can block the Job's main thread (git children, RDS reads
# and writes on shared storage, transcript reads, instance refresh, file reference
# checks) are timed with `.aui_timed()` / `.aui_stall_enter()`. The last
# `.AUI_STALL_RING` calls (fixed label, start, duration) stay in a ring buffer.
# The memory guard already measures how late its own tick fires (OPT-007); when
# that lag reaches `shinyAssistantUI.stall_threshold_secs` (2 s) the ring and the
# calls still running are appended to `<lifecycle log>.stall` and the lifecycle
# log gets one `main_loop_stall` row. No timer of its own.
#
# Labels are fixed strings chosen at the call site: no paths, prompts, replies or
# other user content are recorded. Nothing is recorded until
# `.aui_stall_configure()` is called (the Job does it in `.claude_run_in_job()`).
#
# Option `shinyAssistantUI.stall_profile = TRUE`: the recorder also runs
# `Rprof(event = "elapsed")`, restarted at every guard tick so the file only holds
# the time since the previous tick; the first stall keeps that file as
# `<lifecycle log>.stall.prof` and profiling stops (one capture per Job).

.AUI_STALL_RING <- 64L
.AUI_STALL_LOG_MAX_BYTES <- 1024 * 1024

.aui_stall_state <- new.env(parent = emptyenv())
.aui_stall_state$on <- FALSE

.aui_stall_clock <- function() as.numeric(Sys.time())

.aui_stall_threshold_secs <- function() {
  value <- suppressWarnings(as.numeric(getOption("shinyAssistantUI.stall_threshold_secs", 2))[[1L]])
  if (length(value) != 1L || !is.finite(value) || value <= 0) 2 else value
}

.aui_stall_label <- function(label) {
  label <- as.character(label %||% "unknown")[[1L]]
  if (is.na(label) || !nzchar(label)) return("unknown")
  substr(gsub("[^A-Za-z0-9_.:-]", "_", label), 1L, 64L)
}

# Start recording. `log_path` is the Job's lifecycle log; the stall log and the
# profile sit next to it. `on_stall(duration_ms, category)` writes the lifecycle
# row (default: `.claude_bg_log_event()`).
.aui_stall_configure <- function(log_path, on_stall = NULL,
                                 profile = isTRUE(getOption("shinyAssistantUI.stall_profile", FALSE))) {
  state <- .aui_stall_state
  .aui_stall_stop_profile(keep = FALSE)
  state$log_path <- if (is.character(log_path) && length(log_path) == 1L && !is.na(log_path) &&
                        nzchar(log_path)) log_path else NULL
  state$stall_path <- if (is.null(state$log_path)) NULL else paste0(state$log_path, ".stall")
  state$labels <- rep(NA_character_, .AUI_STALL_RING)
  state$starts <- rep(NA_real_, .AUI_STALL_RING)
  state$durations <- rep(NA_real_, .AUI_STALL_RING)
  state$next_slot <- 1L
  state$open <- list()
  state$open_serial <- 0L
  state$stalls <- 0L
  state$on_stall <- on_stall %||% function(duration_ms, category) {
    .claude_bg_log_event(state$log_path, "main_loop_stall",
                         duration_ms = duration_ms, category = category)
  }
  state$on <- !is.null(state$log_path)
  state$profile_path <- NULL
  if (isTRUE(state$on) && isTRUE(profile)) .aui_stall_start_profile()
  invisible(state$on)
}

.aui_stall_disable <- function() {
  .aui_stall_stop_profile(keep = FALSE)
  .aui_stall_state$on <- FALSE
  invisible(FALSE)
}

# Mark a call as running; returns a token for `.aui_stall_leave()`.
.aui_stall_enter <- function(label) {
  state <- .aui_stall_state
  if (!isTRUE(state$on)) return(NULL)
  state$open_serial <- state$open_serial + 1L
  token <- as.character(state$open_serial)
  state$open[[token]] <- list(label = .aui_stall_label(label), start = .aui_stall_clock())
  token
}

.aui_stall_leave <- function(token) {
  state <- .aui_stall_state
  if (is.null(token) || !isTRUE(state$on)) return(invisible(NULL))
  entry <- state$open[[token]]
  if (is.null(entry)) return(invisible(NULL))
  state$open[[token]] <- NULL
  slot <- state$next_slot
  state$labels[[slot]] <- entry$label
  state$starts[[slot]] <- entry$start
  state$durations[[slot]] <- max(0, .aui_stall_clock() - entry$start)
  state$next_slot <- if (slot >= .AUI_STALL_RING) 1L else slot + 1L
  invisible(NULL)
}

# Time `expr` under `label` (lazy: `expr` is evaluated inside).
.aui_timed <- function(label, expr) {
  if (!isTRUE(.aui_stall_state$on)) return(expr)
  token <- .aui_stall_enter(label)
  on.exit(.aui_stall_leave(token), add = TRUE)
  expr
}

# Ring entries, oldest first.
.aui_stall_recent <- function() {
  state <- .aui_stall_state
  if (is.null(state$labels)) return(data.frame(label = character(), start = numeric(), duration = numeric()))
  order <- c(seq.int(state$next_slot, .AUI_STALL_RING), seq_len(state$next_slot - 1L))
  order <- order[order >= 1L & order <= .AUI_STALL_RING]
  keep <- order[!is.na(state$labels[order])]
  data.frame(label = state$labels[keep], start = state$starts[keep],
             duration = state$durations[keep], stringsAsFactors = FALSE)
}

.aui_stall_time <- function(value) {
  format(as.POSIXct(value, origin = "1970-01-01", tz = "UTC"), "%H:%M:%OS3", tz = "UTC")
}

# Called by the memory guard with its tick lag (seconds). Returns TRUE when a
# stall was recorded.
.aui_stall_note_lag <- function(lag, due_at = NULL, now = .aui_stall_clock()) {
  state <- .aui_stall_state
  if (!isTRUE(state$on)) return(invisible(FALSE))
  if (!is.numeric(lag) || length(lag) != 1L || !is.finite(lag)) return(invisible(FALSE))
  if (lag < .aui_stall_threshold_secs()) {
    .aui_stall_restart_profile()
    return(invisible(FALSE))
  }
  tryCatch(.aui_stall_write(lag, now), error = function(error) NULL)
  invisible(TRUE)
}

.aui_stall_write <- function(lag, now) {
  state <- .aui_stall_state
  state$stalls <- state$stalls + 1L
  recent <- .aui_stall_recent()
  window_start <- now - lag
  overlap <- if (nrow(recent)) {
    recent$start + recent$duration >= window_start - 1 & recent$start <= now
  } else logical()
  open <- state$open
  category <- "unknown"
  if (any(overlap)) {
    hits <- recent[overlap, , drop = FALSE]
    category <- hits$label[[which.max(hits$duration)]]
  } else if (length(open)) {
    category <- open[[1L]]$label
  }
  profile <- .aui_stall_stop_profile(keep = TRUE)
  lines <- c(
    sprintf("stall at=%s lag_ms=%d threshold_ms=%d n=%d category=%s%s",
            format(as.POSIXct(now, origin = "1970-01-01", tz = "UTC"), "%Y-%m-%dT%H:%M:%OS3Z", tz = "UTC"),
            as.integer(round(lag * 1000)), as.integer(round(.aui_stall_threshold_secs() * 1000)),
            state$stalls, category, if (!is.null(profile)) paste0(" profile=", basename(profile)) else ""),
    if (length(open)) vapply(open, function(entry) sprintf(
      "  running %s since=%s for_ms=%d", entry$label, .aui_stall_time(entry$start),
      as.integer(round((now - entry$start) * 1000))), character(1)),
    if (nrow(recent)) sprintf("  %s start=%s ms=%d %s",
                              ifelse(overlap, "*", " "), .aui_stall_time(recent$start),
                              as.integer(round(recent$duration * 1000)), recent$label)
  )
  path <- state$stall_path
  info <- suppressWarnings(file.info(path)$size)
  if (is.finite(info) && info > .AUI_STALL_LOG_MAX_BYTES) {
    suppressWarnings(file.rename(path, paste0(path, ".1")))
  }
  cat(lines, file = path, sep = "\n", append = TRUE)
  tryCatch(state$on_stall(as.numeric(round(lag * 1000)), category), error = function(error) NULL)
  invisible(TRUE)
}

# ── optional elapsed-time profile of the next stall ──────────────────────────
.aui_stall_profile_tmp <- function() {
  state <- .aui_stall_state
  if (is.null(state$log_path)) NULL else paste0(state$log_path, ".stall.prof.tmp")
}

.aui_stall_rprof <- function(path) {
  # R >= 4.4: elapsed (wall clock) samples, so blocking waits show up too.
  ok <- tryCatch({
    utils::Rprof(path, interval = 0.02, line.profiling = TRUE, event = "elapsed")
    TRUE
  }, error = function(error) FALSE)
  if (!ok) ok <- tryCatch({ utils::Rprof(path, interval = 0.02, line.profiling = TRUE); TRUE },
                          error = function(error) FALSE)
  ok
}

.aui_stall_start_profile <- function() {
  state <- .aui_stall_state
  path <- .aui_stall_profile_tmp()
  if (is.null(path)) return(invisible(FALSE))
  if (.aui_stall_rprof(path)) state$profile_path <- path
  invisible(!is.null(state$profile_path))
}

# A tick without a stall: start over so the file only covers the last interval.
.aui_stall_restart_profile <- function() {
  state <- .aui_stall_state
  if (is.null(state$profile_path)) return(invisible(FALSE))
  tryCatch(utils::Rprof(NULL), error = function(error) NULL)
  .aui_stall_rprof(state$profile_path)
  invisible(TRUE)
}

.aui_stall_stop_profile <- function(keep = TRUE) {
  state <- .aui_stall_state
  path <- state$profile_path
  if (is.null(path)) return(NULL)
  state$profile_path <- NULL
  tryCatch(utils::Rprof(NULL), error = function(error) NULL)
  if (!isTRUE(keep)) {
    unlink(path)
    return(NULL)
  }
  final <- sub("[.]tmp$", "", path)
  if (isTRUE(suppressWarnings(file.rename(path, final)))) final else NULL
}

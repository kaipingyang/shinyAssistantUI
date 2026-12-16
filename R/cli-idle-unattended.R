# 0.5.8.9056: idle CLI reclaim (Plan 204) never closes a Claude Code process
# that still has work running with nobody watching.
#
# Closing the CLI ends its whole process tree (`.disconnect_claude_client_safely()`
# kills the descendants it leaves behind), and the session-only scheduler lives
# in that process. So a thread is busy while its CLI has, from data the handler
# already receives (no polling of the CLI):
#
# - background tasks in the CLI's last `background_tasks_changed` snapshot
#   (shells and monitors are `local_bash`, subagents `local_agent` /
#   `remote_agent`; any other type counts too). This is the CLI's own list and
#   complements the task registry built from task_started / task_notification.
# - scheduled jobs: the CLI reports none in its stream, so a successful
#   `CronCreate` counts until a matching `CronDelete`, and a `ScheduleWakeup`
#   until its delay has passed (a later one replaces it, `stop: true` ends it).
#   A one-shot cron whose fields pin one time (minute, hour, day, month) ends
#   30 minutes after that time; others end after
#   `shinyAssistantUI.cli_idle_schedule_max_days` (default 7, the CLI's own
#   limit for recurring jobs, after which they delete themselves).
#
# A tracker is per thread and is cleared with the connection: a new CLI starts
# with no session-only jobs.

.claude_cli_idle_schedule_max_days <- function() {
  value <- suppressWarnings(as.numeric(getOption("shinyAssistantUI.cli_idle_schedule_max_days", 7)))
  if (length(value) != 1L || is.na(value) || !is.finite(value) || value <= 0) 7 else value
}

.CLAUDE_SCHEDULE_GRACE_SECS <- 30 * 60

# The time a one-shot cron fires, or NULL when its fields do not pin one time.
# `from` is when it was created; cron times are local (as in the CLI).
.claude_cron_one_shot_due <- function(cron, from = Sys.time()) {
  if (!is.character(cron) || length(cron) != 1L || is.na(cron)) return(NULL)
  fields <- strsplit(trimws(cron), "[[:space:]]+")[[1L]]
  if (length(fields) != 5L || !all(grepl("^[0-9]+$", fields[1:4]))) return(NULL)
  n <- as.integer(fields[1:4])
  if (is.numeric(from)) from <- as.POSIXct(from, origin = "1970-01-01")
  year <- as.integer(format(from, "%Y"))
  for (candidate_year in c(year, year + 1L)) {
    due <- suppressWarnings(ISOdatetime(candidate_year, n[[4L]], n[[3L]], n[[2L]], n[[1L]], 0))
    if (!is.na(due) && as.numeric(due) >= as.numeric(from) - 60) return(due)
  }
  NULL
}

.claude_tool_result_text <- function(block) {
  content <- block$content
  if (is.character(content)) return(paste(content, collapse = "\n"))
  if (!is.list(content)) return("")
  texts <- vapply(content, function(part) {
    if (is.list(part) && is.character(part$text) && length(part$text) == 1L) part$text else ""
  }, character(1))
  paste(texts[nzchar(texts)], collapse = "\n")
}

.new_claude_unattended_tracker <- function() {
  state <- new.env(parent = emptyenv())
  state$snapshot <- character(0)   # task types in the CLI's last snapshot
  state$pending <- list()          # tool_use_id -> call awaiting its result
  state$jobs <- list()             # scheduled jobs: kind, job_id, until
  scalar <- function(value) {
    if (is.null(value) || !length(value) || is.list(value)) return(NULL)
    value <- as.character(value[[1L]])
    if (is.na(value) || !nzchar(value)) NULL else value
  }
  is_tool_use <- function(block) {
    is.list(block) && (inherits(block, "ToolUseBlock") || identical(block$type, "tool_use"))
  }
  is_tool_result <- function(block) {
    is.list(block) && (inherits(block, "ToolResultBlock") || identical(block$type, "tool_result"))
  }
  add_job <- function(kind, job_id, until) {
    state$jobs[[length(state$jobs) + 1L]] <- list(kind = kind, job_id = job_id, until = until)
    invisible(NULL)
  }
  apply_result <- function(call, block, now) {
    input <- call$input %||% list()
    if (identical(call$name, "CronCreate")) {
      text <- .claude_tool_result_text(block)
      job_id <- scalar(regmatches(text, regexec(
        "Scheduled (?:recurring job|one-shot task) ([A-Za-z0-9_-]+)", text, perl = TRUE
      ))[[1L]][2L])
      max_until <- call$at + .claude_cli_idle_schedule_max_days() * 86400
      until <- max_until
      if (identical(input$recurring, FALSE)) {
        due <- .claude_cron_one_shot_due(scalar(input$cron), from = call$at)
        if (!is.null(due)) until <- min(max_until, as.numeric(due) + .CLAUDE_SCHEDULE_GRACE_SECS)
      }
      add_job("cron", job_id, until)
    } else if (identical(call$name, "CronDelete")) {
      target <- scalar(input$id)
      kinds <- vapply(state$jobs, `[[`, character(1), "kind")
      ids <- vapply(state$jobs, function(job) job$job_id %||% NA_character_, character(1))
      hit <- which(kinds == "cron" & !is.na(ids) & ids == (target %||% ""))
      # A job whose id was not in its result: drop the oldest such one.
      if (!length(hit)) hit <- utils::head(which(kinds == "cron" & is.na(ids)), 1L)
      if (length(hit)) state$jobs <- state$jobs[-hit[[1L]]]
    } else if (identical(call$name, "ScheduleWakeup")) {
      kinds <- vapply(state$jobs, `[[`, character(1), "kind")
      state$jobs <- state$jobs[kinds != "wakeup"]
      delay <- suppressWarnings(as.numeric(input$delaySeconds %||% NA)[[1L]])
      if (!isTRUE(input$stop) && length(delay) == 1L && is.finite(delay) && delay >= 0) {
        add_job("wakeup", NULL, call$at + min(delay, 7 * 86400) + .CLAUDE_SCHEDULE_GRACE_SECS)
      }
    }
    invisible(NULL)
  }
  observe <- function(message, now = Sys.time()) {
    now <- as.numeric(now)
    if (inherits(message, "SystemMessage") &&
        identical(message$subtype, "background_tasks_changed")) {
      tasks <- message$data$tasks
      if (!is.list(tasks)) tasks <- list()
      state$snapshot <- vapply(tasks, function(task) {
        if (!is.list(task)) return(NA_character_)
        scalar(task$task_type) %||% "unknown"
      }, character(1))
      state$snapshot <- state$snapshot[!is.na(state$snapshot)]
    } else if (inherits(message, "AssistantMessage")) {
      for (block in message$content %||% list()) {
        if (!is_tool_use(block)) next
        name <- scalar(block$name)
        id <- scalar(block$id)
        if (is.null(id) || is.null(name) ||
            !(name %in% c("CronCreate", "CronDelete", "ScheduleWakeup"))) next
        input <- block$input
        state$pending[[id]] <- list(name = name, input = if (is.list(input)) input else list(), at = now)
      }
      if (length(state$pending) > 64L) state$pending <- utils::tail(state$pending, 64L)
    } else if (inherits(message, "UserMessage") && length(state$pending)) {
      for (block in message$content %||% list()) {
        if (!is_tool_result(block)) next
        id <- scalar(block$tool_use_id)
        if (is.null(id) || is.null(call <- state$pending[[id]])) next
        state$pending[[id]] <- NULL
        if (!isTRUE(block$is_error)) apply_result(call, block, now)
      }
    }
    invisible(NULL)
  }
  # Counts of what keeps the CLI busy right now (all zero when nothing does).
  active <- function(now = Sys.time()) {
    now <- as.numeric(now)
    if (length(state$jobs)) {
      state$jobs <- Filter(function(job) is.numeric(job$until) && job$until > now, state$jobs)
    }
    types <- state$snapshot
    list(
      shells = sum(types == "local_bash"),
      agents = sum(types %in% c("local_agent", "remote_agent")),
      other = sum(!types %in% c("local_bash", "local_agent", "remote_agent")),
      scheduled = length(state$jobs)
    )
  }
  list(
    observe = observe,
    active = active,
    busy = function(now = Sys.time()) sum(unlist(active(now))) > 0L,
    clear = function() {
      state$snapshot <- character(0)
      state$pending <- list()
      state$jobs <- list()
      invisible(NULL)
    }
  )
}

# The CLI's exit status after it ended by itself: list(exit_code, signal), both
# NULL when unknown (custom transports, still running). processx reports a
# process ended by a signal as minus the signal number.
.claude_client_exit_status <- function(client) {
  status <- tryCatch({
    transport <- client$.__enclos_env__$private$transport
    process <- transport$.__enclos_env__$private$proc
    if (is.null(process) || isTRUE(process$is_alive())) NULL else process$get_exit_status()
  }, error = function(error) NULL)
  status <- suppressWarnings(as.integer(status))
  if (length(status) != 1L || is.na(status)) return(list(exit_code = NULL, signal = NULL))
  if (status < 0L) return(list(exit_code = NULL, signal = -status))
  list(exit_code = status, signal = NULL)
}

# One line for the conversation and the Job output.
.claude_cli_exit_note <- function(status) {
  how <- if (!is.null(status$signal)) {
    sprintf(" (signal %d%s)", status$signal,
            if (identical(status$signal, 9L)) ", possibly out of memory" else "")
  } else if (!is.null(status$exit_code)) {
    sprintf(" (exit code %d)", status$exit_code)
  } else {
    ""
  }
  paste0("The Claude Code process ended by itself", how,
         ". The next message starts it again and resumes this conversation.")
}

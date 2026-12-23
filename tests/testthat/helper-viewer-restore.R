# Shared by the viewer-restore tests (ghost sessions, unload beacon).

ghost_harness <- function(heartbeat = 15) {
  make <- getFromNamespace(".new_viewer_restore", "shinyAssistantUI")
  h <- new.env(parent = emptyenv())
  h$clock <- 1000
  h$reopened <- 0L
  h$log <- list()
  h$timers <- list()
  h$restore <- make(
    reopen = function() h$reopened <- h$reopened + 1L,
    notify = function(text) NULL,
    schedule = function(callback, delay) {
      id <- length(h$timers) + 1L
      h$timers[[id]] <- list(callback = callback, at = h$clock + delay, cancelled = FALSE)
      function() h$timers[[id]]$cancelled <- TRUE
    },
    grace = 4, now = function() h$clock, heartbeat_secs = heartbeat,
    log_event = function(event, ...) h$log[[length(h$log) + 1L]] <- c(list(event = event), list(...))
  )
  # Advance the clock, firing due timers in order.
  h$advance <- function(secs) {
    target <- h$clock + secs
    repeat {
      live <- which(vapply(h$timers, function(t) !t$cancelled && is.function(t$callback) && t$at <= target, logical(1)))
      if (!length(live)) break
      id <- live[[which.min(vapply(h$timers[live], `[[`, numeric(1), "at"))]]
      timer <- h$timers[[id]]
      h$timers[[id]]$callback <- NULL
      h$clock <- max(h$clock, timer$at)
      timer$callback()
    }
    h$clock <- target
  }
  h$events <- function() vapply(h$log, `[[`, "", "event")
  h
}

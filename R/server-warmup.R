# Warm-ahead pump of assistantUIServer(), moved out of server.R (0.5.9.9028,
# pure move). The queue and timer state lives in this constructor's
# environment (the closures below still update it with `<<-`); other server
# code reads it only through the returned getters. The `_warmup` / `_prewarm`
# observers stay in server.R with their literal input names, and server.R
# rebinds `cancel_warmup <- warmup$cancel` so earlier callers (which look the
# name up at call time) reach the real cancel.

.new_warmup_pump <- function(warmup_fn, allow_warmup, scheduler_busy,
                             make_callbacks) {
  .warmup_fn <- warmup_fn
  warmup_states <- new.env(parent = emptyenv())
  warmup_projects <- new.env(parent = emptyenv())
  warmup_queue <- character()
  warmup_active <- FALSE
  warmup_current_thread <- NULL
  warmup_closed <- FALSE
  warmup_timer <- NULL
  warmup_yield_timer <- NULL
  # 0.5.8.9053: a handler warmup may return a promise (Claude connects the CLI
  # with connect_async). The pump waits for it before the next warmup; its
  # "cancel" attribute stops the connection on cancel_warmup() and teardown.
  warmup_cancel <- NULL
  warmup_serial <- 0L

  schedule_warmup_pump <- NULL
  pump_warmups <- NULL
  schedule_warmup_pump <- function(delay = 0) {
    if (warmup_closed || warmup_active || !length(warmup_queue) ||
        !is.null(warmup_timer)) return(invisible(FALSE))
    warmup_timer <<- later::later(function() {
      warmup_timer <<- NULL
      pump_warmups()
    }, delay)
    invisible(TRUE)
  }
  pump_warmups <- function() {
    if (warmup_closed || warmup_active || !length(warmup_queue)) {
      return(invisible(FALSE))
    }
    # Warm-ahead is deliberately lower priority than every foreground run,
    # including permit waiters. Recheck on a short timer rather than competing
    # with an active stream for the single R event loop.
    if (scheduler_busy()) {
      schedule_warmup_pump(0.05)
      return(invisible(FALSE))
    }

    thread_id <- warmup_queue[[1L]]
    warmup_queue <<- warmup_queue[-1L]
    if (!identical(get0(thread_id, envir = warmup_states, inherits = FALSE), "queued")) {
      schedule_warmup_pump()
      return(invisible(FALSE))
    }
    assign(thread_id, "warming", envir = warmup_states)
    project <- get0(thread_id, envir = warmup_projects, inherits = FALSE)
    warmup_active <<- TRUE
    warmup_current_thread <<- thread_id
    cbs <- make_callbacks(thread_id, project = project)
    # Historical warmup restores an existing conversation, hence resuming=TRUE.
    tryCatch(cbs$on_warming(TRUE, TRUE), error = function(e) NULL)
    # Yield so the indicator can flush before the SDK's synchronous connect.
    warmup_yield_timer <<- later::later(function() {
      warmup_yield_timer <<- NULL
      if (warmup_closed) {
        warmup_active <<- FALSE
        warmup_current_thread <<- NULL
        return(invisible(NULL))
      }
      # A foreground submit may have arrived during the yield window. Put this
      # warmup back at the head rather than delaying or blocking that run.
      if (scheduler_busy()) {
        tryCatch(cbs$on_warming(FALSE), error = function(e) NULL)
        assign(thread_id, "queued", envir = warmup_states)
        warmup_queue <<- c(thread_id, warmup_queue)
        warmup_active <<- FALSE
        warmup_current_thread <<- NULL
        schedule_warmup_pump(0.05)
        return(invisible(NULL))
      }
      warmup_serial <<- warmup_serial + 1L
      serial <- warmup_serial
      settle <- function(succeeded) {
        # A cancelled or torn-down warmup was already settled by its canceller.
        if (!identical(warmup_serial, serial) || !identical(warmup_current_thread, thread_id)) {
          return(invisible(NULL))
        }
        warmup_cancel <<- NULL
        tryCatch(cbs$on_warming(FALSE), error = function(e) NULL)
        warmup_active <<- FALSE
        warmup_current_thread <<- NULL
        if (isTRUE(succeeded)) {
          assign(thread_id, "warmed", envir = warmup_states)
        } else if (exists(thread_id, envir = warmup_states, inherits = FALSE)) {
          rm(list = thread_id, envir = warmup_states)
        }
        if (exists(thread_id, envir = warmup_projects, inherits = FALSE)) {
          rm(list = thread_id, envir = warmup_projects)
        }
        schedule_warmup_pump()
        invisible(NULL)
      }
      result <- tryCatch(
        .call_compatible_callback(.warmup_fn, list(
          thread_id = thread_id,
          project = project,
          on_commands = cbs$on_commands
        )),
        interrupt = function(e) e,
        error = function(e) e
      )
      if (inherits(result, "condition")) return(settle(FALSE))
      if (!inherits(result, "promise")) return(settle(TRUE))
      cancel <- attr(result, "cancel", exact = TRUE)
      warmup_cancel <<- if (is.function(cancel)) cancel else function() invisible(FALSE)
      promises::then(
        result,
        function(value) settle(TRUE),
        function(error) settle(FALSE)
      )
      invisible(NULL)
    }, 0.05)
    invisible(TRUE)
  }
  schedule_warmup <- function(thread_id, project = NULL, delay = 0) {
    # Host integrations may disable warm-ahead through allow_warmup. The addin's
    # run_r tool now uses an external stdio MCP server and needs no special gate.
    if (!isTRUE(allow_warmup) || warmup_closed) return(invisible(FALSE))
    if (!is.function(.warmup_fn) || is.null(thread_id) ||
        !nzchar(thread_id %||% "")) return(invisible(FALSE))
    if (!is.null(project) && length(project) && nzchar(as.character(project[[1L]]))) {
      assign(thread_id, as.character(project[[1L]]), envir = warmup_projects)
    }
    state <- get0(thread_id, envir = warmup_states, inherits = FALSE)
    if (!is.null(state) && state %in% c("queued", "warming", "warmed")) {
      return(invisible(FALSE))
    }

    assign(thread_id, "queued", envir = warmup_states)
    warmup_queue <<- c(warmup_queue, thread_id)
    schedule_warmup_pump(delay)
    invisible(TRUE)
  }
  cancel_warmup <- function(thread_id) {
    if (is.null(thread_id) || !nzchar(thread_id %||% "")) return(invisible(FALSE))
    state <- get0(thread_id, envir = warmup_states, inherits = FALSE)
    if (is.null(state) || identical(state, "warmed")) return(invisible(FALSE))

    warmup_queue <<- warmup_queue[warmup_queue != thread_id]
    if (is.function(warmup_timer)) {
      warmup_timer()
      warmup_timer <<- NULL
    }
    if (identical(warmup_current_thread, thread_id) &&
        (is.function(warmup_yield_timer) || is.function(warmup_cancel))) {
      if (is.function(warmup_yield_timer)) warmup_yield_timer()
      warmup_yield_timer <<- NULL
      cancel <- warmup_cancel
      warmup_cancel <<- NULL
      # The serial bump makes the promise's later settle a no-op.
      warmup_serial <<- warmup_serial + 1L
      warmup_active <<- FALSE
      warmup_current_thread <<- NULL
      if (is.function(cancel)) tryCatch(cancel(), error = function(e) NULL)
      tryCatch(make_callbacks(thread_id)$on_warming(FALSE), error = function(e) NULL)
    }
    if (exists(thread_id, envir = warmup_states, inherits = FALSE)) {
      rm(list = thread_id, envir = warmup_states)
    }
    if (exists(thread_id, envir = warmup_projects, inherits = FALSE)) {
      rm(list = thread_id, envir = warmup_projects)
    }
    schedule_warmup_pump()
    invisible(TRUE)
  }

  # Session teardown (called once from server.R's consolidated finalizer).
  close <- function() {
    warmup_closed <<- TRUE
    warmup_queue <<- character()
    if (is.function(warmup_timer)) tryCatch(warmup_timer(), error = function(error) NULL)
    if (is.function(warmup_yield_timer)) {
      tryCatch(warmup_yield_timer(), error = function(error) NULL)
    }
    warmup_timer <<- NULL
    warmup_yield_timer <<- NULL
    if (is.function(warmup_cancel)) {
      cancel <- warmup_cancel
      warmup_cancel <<- NULL
      warmup_serial <<- warmup_serial + 1L
      tryCatch(cancel(), error = function(error) NULL)
    }
    invisible(NULL)
  }

  list(
    schedule = schedule_warmup,
    cancel = cancel_warmup,
    pump = pump_warmups,
    close = close,
    current_thread = function() warmup_current_thread,
    state = function() list(
      queue = warmup_queue,
      active = warmup_active,
      current_thread = warmup_current_thread,
      closed = warmup_closed,
      states = as.list(warmup_states, all.names = TRUE),
      projects = as.list(warmup_projects, all.names = TRUE)
    )
  )
}

# Tool approval registry of assistantUIServer(), moved out of server.R
# (0.5.9.9028, pure move). It owns the resolver and closed-thread
# environments, the `_tool_approval` observer (created by the constructor at
# the place it used to be created, with its literal input name) and the
# per-run `wait_for_approval` factory. server.R keeps `approval_resolvers`
# bound to `resolvers_env` (the run-detach and teardown loops use it) and a
# local `cancel_pending_approvals` wrapper that teardown calls.

.new_approval_registry <- function(session, input_id,
                                   handler_adopt_pending_approval,
                                   keep_runs_on_disconnect,
                                   is_finalized) {
  approval_resolvers <- new.env(parent = emptyenv())
  # 9056: threads archived or deleted on this page. An approval that
  # only registers after that (a background task of the thread asking late) is
  # refused at once instead of waiting for a card nobody will see.
  closed_threads <- new.env(parent = emptyenv())

  resolve <- function(msg) {
    if (is.null(msg)) return()
    tid <- msg$toolCallId
    entry <- get0(tid, envir = approval_resolvers)
    if (!is.null(entry)) {
      rm(list = tid, envir = approval_resolvers)
      entry$fn(msg)  # 传回完整 msg，handler 自行解析
    }
  }

  shiny::observeEvent(session$input[[paste0(input_id, "_tool_approval")]], {
    resolve(session$input[[paste0(input_id, "_tool_approval")]])
  }, ignoreNULL = TRUE, ignoreInit = TRUE)

  # 工厂：绑定 thread_id + run_id，返回该 run 专用的 wait_for_approval。
  make_wait_for_approval <- function(thread_id, run_id) {
    force(thread_id)
    force(run_id)
    function(tool_call_id) {
      entry <- NULL
      pending <- promises::promise(function(resolve, reject) {
        refuse <- function() resolve(list(approved = FALSE, expired = TRUE, toolCallId = tool_call_id))
        if (isTRUE(is_finalized())) {
          # 9056: the page is gone. Kept replies hand it to the next page;
          # otherwise nobody can answer it.
          adopted <- keep_runs_on_disconnect && is.function(handler_adopt_pending_approval) &&
            isTRUE(tryCatch(handler_adopt_pending_approval(thread_id, tool_call_id, resolve),
                            error = function(e) FALSE))
          if (!adopted) refuse()
          return(invisible(NULL))
        }
        if (!is.null(thread_id) && exists(thread_id, envir = closed_threads, inherits = FALSE)) {
          refuse()
          return(invisible(NULL))
        }
        previous <- get0(tool_call_id, approval_resolvers, inherits = FALSE)
        if (!is.null(previous)) previous$fn(list(approved = FALSE, expired = TRUE))
        entry <<- list(fn = resolve, thread = thread_id, run = run_id)
        assign(tool_call_id, entry, envir = approval_resolvers)
      })
      attr(pending, "cancel") <- function() {
        if (is.null(entry)) return(invisible(FALSE))  # refused or adopted at once (9056)
        # Compare the resolver, not the entry: a finished run detaches the entry
        # (run = NULL, 9056) but it is still this promise's.
        current <- get0(tool_call_id, approval_resolvers, inherits = FALSE)
        if (is.null(current) || !identical(current$fn, entry$fn)) {
          return(invisible(FALSE))
        }
        rm(list = tool_call_id, envir = approval_resolvers)
        entry$fn(list(approved = FALSE, expired = TRUE, toolCallId = tool_call_id))
        invisible(TRUE)
      }
      pending
    }
  }

  cancel_pending_approvals <- function(tid = NULL, run_id = NULL) {
    for (key in ls(approval_resolvers)) {
      entry <- get0(key, envir = approval_resolvers)
      if (is.null(entry) ||
          (!is.null(tid) && !identical(entry$thread, tid)) ||
          (!is.null(run_id) && !identical(entry$run, run_id))) next
      rm(list = key, envir = approval_resolvers)
      tryCatch(
        entry$fn(list(approved = FALSE, toolCallId = key)),
        error = function(e) NULL
      )
    }
    invisible(NULL)
  }

  close_thread <- function(thread_id) {
    assign(thread_id, TRUE, envir = closed_threads)
    invisible(NULL)
  }
  reopen_thread <- function(thread_id) {
    if (exists(thread_id, envir = closed_threads, inherits = FALSE)) {
      rm(list = thread_id, envir = closed_threads)
    }
    invisible(NULL)
  }

  list(
    make_wait = make_wait_for_approval,
    resolve = resolve,
    cancel_pending = cancel_pending_approvals,
    close_thread = close_thread,
    reopen_thread = reopen_thread,
    is_closed = function(thread_id) exists(thread_id, envir = closed_threads, inherits = FALSE),
    resolvers_env = approval_resolvers
  )
}

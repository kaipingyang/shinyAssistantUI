# 9056 (LOCAL-014): the Background Job's idle CPU.
#
# shiny's serviceApp() computes the wait for httpuv::service(timeoutMs) as
#   max(1, min(maxTimeout, timerCallbacks$timeToNextEvent(), later::next_op_secs()))
# timeToNextEvent() and maxTimeout are milliseconds, later::next_op_secs() is
# seconds. While any later timer is pending (the memory guard every 5 s, the
# instance refresh every 60 s) the wait becomes "seconds left" milliseconds, i.e.
# 1-5 ms: an idle Job turned its loop ~25,000 times and used ~7 s CPU a minute
# (measured 2026-12-07, shiny 1.14.0 and 1.15.0.9000; 1.8.1 has the same line).
#
# The Job is our own process, so it converts the unit there before runApp(), and
# only when serviceApp has exactly one of the known shapes; anything else (a fixed
# shiny, a new shape) is left alone. Option shinyAssistantUI.fix_shiny_service_timeout
# = FALSE turns it off.

.aui_shiny_wait_expr <- quote(max(1, min(maxTimeout, timerCallbacks$timeToNextEvent(),
                                         later::next_op_secs())))
.aui_shiny_wait_expr_ms <- quote(max(1, min(maxTimeout, timerCallbacks$timeToNextEvent(),
                                            later::next_op_secs() * 1000)))

# Returns the converted function, or NULL when `f` has no known buggy shape.
.aui_shiny_service_fix <- function(f) {
  if (!is.function(f)) return(NULL)
  fm <- formals(f)
  # shiny >= 1.9: the wait is the default of the `timeout` argument.
  if ("timeout" %in% names(fm) && identical(fm$timeout, .aui_shiny_wait_expr)) {
    fixed <- f
    formals(fixed)$timeout <- .aui_shiny_wait_expr_ms
    environment(fixed) <- environment(f)
    return(fixed)
  }
  # shiny 1.8: `timeout <- <expr>` in the body.
  b <- body(f)
  if (is.call(b) && identical(b[[1L]], as.name("{"))) {
    hits <- which(vapply(as.list(b)[-1L], function(e) {
      is.call(e) && identical(e[[1L]], as.name("<-")) && identical(e[[2L]], as.name("timeout")) &&
        identical(e[[3L]], .aui_shiny_wait_expr)
    }, logical(1)))
    if (length(hits) == 1L) {
      b[[hits + 1L]][[3L]] <- .aui_shiny_wait_expr_ms
      fixed <- f
      body(fixed) <- b
      environment(fixed) <- environment(f)
      return(fixed)
    }
  }
  NULL
}

# Called once in the Job before shiny::runApp(). TRUE when serviceApp was converted.
.aui_apply_shiny_service_fix <- function(
    get_fn = function() get("serviceApp", envir = asNamespace("shiny")),
    assign_fn = utils::assignInNamespace) {
  if (identical(getOption("shinyAssistantUI.fix_shiny_service_timeout", TRUE), FALSE)) return(FALSE)
  fixed <- tryCatch(.aui_shiny_service_fix(get_fn()), error = function(e) NULL)
  if (is.null(fixed)) return(FALSE)
  isTRUE(tryCatch({ assign_fn("serviceApp", fixed, "shiny"); TRUE }, error = function(e) FALSE))
}

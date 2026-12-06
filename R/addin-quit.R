# Plan 192 (OPT-032): "Quit addin" for the Background Job addin.
#
# Closing the Viewer only ends the browser session; the Background Job keeps
# running on purpose (instant reopen, background agents finish). This gives the
# user a way to really stop it: the browser asks, R acknowledges, then stops the
# Shiny app so runApp() returns and the job script ends normally. Session-end
# callbacks disconnect the CLI clients; the process exit cleans up children.
#
#   config$addons$addinQuit = list(version = 1L)
#   input  `<id>_addin_quit`         list(requestId)
#   output `<id>:addin-quit-result`  list(version = 1L, requestId, ok)

.bind_addin_quit <- function(session, input_id, stop_app = shiny::stopApp,
                             delay = 0.3, schedule = later::later,
                             on_quit = NULL) {
  input_id <- as.character(input_id)[[1L]]
  input_name <- paste0(input_id, "_addin_quit")
  stopping <- FALSE
  shiny::observeEvent(session$input[[input_name]], {
    msg <- session$input[[input_name]]
    if (!is.list(msg)) return(invisible(NULL))
    request_id <- msg$requestId
    if (!is.character(request_id) || length(request_id) != 1L || is.na(request_id) ||
        !nzchar(request_id)) {
      return(invisible(NULL))
    }
    tryCatch(
      session$sendCustomMessage(paste0(input_id, ":addin-quit-result"),
                                list(version = 1L, requestId = request_id, ok = TRUE)),
      error = function(e) NULL
    )
    if (stopping) return(invisible(NULL))
    stopping <<- TRUE
    # Plan 204: the Job's exit record says `quit`.
    tryCatch(.aui_mark_quit(), error = function(e) NULL)
    # Plan 201: a deliberate quit must never bring the page back.
    if (is.function(on_quit)) tryCatch(on_quit(), error = function(e) NULL)
    message("[ADDIN] quit requested from the browser; stopping the app")
    # Let the acknowledgement reach the browser before the app goes away.
    schedule(function() tryCatch(stop_app(), error = function(e) NULL), delay)
    invisible(NULL)
  }, ignoreNULL = TRUE, ignoreInit = TRUE)
  list(version = 1L)
}

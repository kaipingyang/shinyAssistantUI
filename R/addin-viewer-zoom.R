# OPT-024: "Fullscreen / Exit fullscreen" for the RStudio Viewer pane.
#
# The addin page (foreground gadget in the Viewer pane, or the Background Job app that
# `rstudioapi::viewer()` opens there) asks R to run RStudio's own layout commands:
#   zoom    -> "layoutZoomViewer" (View > Panes > Zoom Viewer, Ctrl+Shift+9)
#   restore -> "layoutEndZoom"    (View > Panes > Show All Panes, Ctrl+Shift+0)
# Verified in a real RStudio (rsession 2024+): both commands work from the main session
# and from a Background Job (rstudioapi forwards the call to the IDE, the same path
# `navigateToFile()` takes). `executeCommand()` returns NULL even for an unknown command,
# so only R-level failures (RPC unavailable) can be reported back.
#
# Protocol (addin-internal addon, generic widgets never get it):
#   config$addons$viewerZoom = list(version = 1L)
#   input  `<id>_viewer_zoom`        list(action = "zoom" | "restore", requestId)
#   output `<id>:viewer-zoom-result` list(version = 1L, requestId, action, ok[, error])

.VIEWER_ZOOM_COMMANDS <- c(zoom = "layoutZoomViewer", restore = "layoutEndZoom")

.addin_viewer_zoom <- function(action, execute = NULL) {
  if (!is.character(action) || length(action) != 1L || is.na(action) ||
      !action %in% names(.VIEWER_ZOOM_COMMANDS)) {
    return(list(ok = FALSE, action = NA_character_, command = NA_character_,
                error = "Unknown viewer zoom action."))
  }
  command <- .VIEWER_ZOOM_COMMANDS[[action]]
  if (is.null(execute)) {
    execute <- function(command) {
      # Background Job -> IDE calls share one response file; an earlier call that timed
      # out can leave its late answer there, which the next call would read at once
      # (and then delete our own request unanswered). Same guard as .addin_rstudio_dialog().
      stale <- Sys.getenv("RSTUDIOAPI_IPC_RESPONSE_FILE", unset = "")
      if (nzchar(stale) && file.exists(stale)) unlink(stale)
      rstudioapi::executeCommand(command, quiet = TRUE)
    }
  }
  error <- tryCatch({
    execute(command)
    NULL
  }, error = function(e) conditionMessage(e))
  list(ok = is.null(error), action = action, command = command, error = error)
}

# Offered only when the page is shown in the RStudio Viewer pane: `viewer_pane` is
# TRUE for Background Job apps (always opened with rstudioapi::viewer()) and for the
# foreground gadget with viewer = "pane"; dialog/browser viewers, plain Shiny apps
# and sessions without rstudioapi never get the button.
.addin_viewer_zoom_available <- function(viewer_pane) {
  isTRUE(viewer_pane) &&
    requireNamespace("rstudioapi", quietly = TRUE) &&
    "executeCommand" %in% getNamespaceExports("rstudioapi") &&
    isTRUE(tryCatch(rstudioapi::isAvailable(child_ok = TRUE), error = function(e) FALSE))
}

.bind_viewer_zoom <- function(session, input_id, execute = NULL) {
  input_id <- as.character(input_id)[[1L]]
  input_name <- paste0(input_id, "_viewer_zoom")
  shiny::observeEvent(session$input[[input_name]], {
    msg <- session$input[[input_name]]
    if (!is.list(msg)) return(invisible(NULL))
    request_id <- msg$requestId
    if (!is.character(request_id) || length(request_id) != 1L || is.na(request_id) ||
        !nzchar(request_id)) {
      return(invisible(NULL))
    }
    result <- .addin_viewer_zoom(msg$action, execute = execute)
    reply <- list(version = 1L, requestId = request_id,
                  action = if (is.na(result$action)) "" else result$action,
                  ok = isTRUE(result$ok))
    if (!is.null(result$error)) reply$error <- substr(result$error, 1L, 300L)
    tryCatch(session$sendCustomMessage(paste0(input_id, ":viewer-zoom-result"), reply),
             error = function(e) NULL)
    invisible(NULL)
  }, ignoreNULL = TRUE, ignoreInit = TRUE)
  list(version = 1L)
}

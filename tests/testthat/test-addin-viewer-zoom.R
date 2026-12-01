test_that("viewer zoom maps actions to the RStudio layout commands", {
  calls <- character()
  execute <- function(command) {
    calls <<- c(calls, command)
    NULL
  }
  zoom <- .addin_viewer_zoom("zoom", execute = execute)
  restore <- .addin_viewer_zoom("restore", execute = execute)
  expect_identical(calls, c("layoutZoomViewer", "layoutEndZoom"))
  expect_true(zoom$ok)
  expect_identical(zoom$action, "zoom")
  expect_identical(zoom$command, "layoutZoomViewer")
  expect_null(zoom$error)
  expect_true(restore$ok)
  expect_identical(restore$command, "layoutEndZoom")
})

test_that("viewer zoom rejects unknown actions without calling RStudio", {
  execute <- function(command) stop("must not be called")
  for (bad in list("toggle", NA_character_, c("zoom", "restore"), 1L, NULL)) {
    out <- .addin_viewer_zoom(bad, execute = execute)
    expect_false(out$ok)
    expect_match(out$error, "Unknown viewer zoom action")
  }
})

test_that("viewer zoom reports an RStudio failure instead of throwing", {
  out <- .addin_viewer_zoom("zoom", execute = function(command) stop("RStudio not running"))
  expect_false(out$ok)
  expect_identical(out$command, "layoutZoomViewer")
  expect_match(out$error, "RStudio not running")
})

test_that("default executor calls rstudioapi::executeCommand quietly", {
  seen <- NULL
  local_mocked_bindings(
    executeCommand = function(commandId, quiet = FALSE) {
      seen <<- list(commandId = commandId, quiet = quiet)
      invisible(NULL)
    },
    .package = "rstudioapi"
  )
  out <- .addin_viewer_zoom("restore")
  expect_true(out$ok)
  expect_identical(seen, list(commandId = "layoutEndZoom", quiet = TRUE))
})

test_that("default executor drops a stale Job IPC response before calling RStudio", {
  stale <- withr::local_tempfile()
  writeLines("old answer", stale)
  withr::local_envvar(RSTUDIOAPI_IPC_RESPONSE_FILE = stale)
  seen_stale <- NA
  local_mocked_bindings(
    executeCommand = function(commandId, quiet = FALSE) {
      seen_stale <<- file.exists(stale)
      invisible(NULL)
    },
    .package = "rstudioapi"
  )
  expect_true(.addin_viewer_zoom("zoom")$ok)
  expect_false(seen_stale)
})

test_that("viewer zoom is offered only in the RStudio Viewer pane", {
  local_mocked_bindings(isAvailable = function(...) TRUE, .package = "rstudioapi")
  expect_true(.addin_viewer_zoom_available(TRUE))
  expect_false(.addin_viewer_zoom_available(FALSE))
  expect_false(.addin_viewer_zoom_available(NULL))
  local_mocked_bindings(isAvailable = function(...) FALSE, .package = "rstudioapi")
  expect_false(.addin_viewer_zoom_available(TRUE))
})

test_that("bound viewer zoom answers each request with a result message", {
  sent <- list()
  executed <- character()
  shiny::testServer(function(input, output, session) {
    .bind_viewer_zoom(session, "chat_input", execute = function(command) {
      executed <<- c(executed, command)
    })
  }, {
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_viewer_zoom = list(action = "zoom", requestId = "r1"))
    session$setInputs(chat_input_viewer_zoom = list(action = "restore", requestId = "r2"))
    session$setInputs(chat_input_viewer_zoom = list(action = "bogus", requestId = "r3"))
    session$setInputs(chat_input_viewer_zoom = list(action = "zoom", requestId = 7))
    session$setInputs(chat_input_viewer_zoom = "zoom")
  })
  expect_identical(executed, c("layoutZoomViewer", "layoutEndZoom"))
  types <- vapply(sent, `[[`, "", "type")
  expect_true(all(types == "chat_input:viewer-zoom-result"))
  msgs <- lapply(sent, `[[`, "message")
  expect_identical(vapply(msgs, `[[`, "", "requestId"), c("r1", "r2", "r3"))
  expect_identical(vapply(msgs, `[[`, TRUE, "ok"), c(TRUE, TRUE, FALSE))
  expect_identical(msgs[[1]]$action, "zoom")
  expect_identical(msgs[[2]]$action, "restore")
  expect_identical(msgs[[1]]$version, 1L)
  expect_null(msgs[[1]]$error)
  expect_match(msgs[[3]]$error, "Unknown viewer zoom action")
})


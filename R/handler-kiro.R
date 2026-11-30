#' Create a Kiro ACP handler
#'
#' Creates an [assistantUIServer()] handler backed by `kiro-cli acp`. The
#' handler starts one ACP process lazily, initializes it once, and creates one
#' ACP session for each widget thread. ACP notifications are forwarded to the
#' widget as soon as the generic client dispatches them.
#'
#' @param command ACP executable. Defaults to `kiro-cli`.
#' @param args Arguments passed to `command`. Defaults to `acp`.
#' @param cwd Working directory used by the ACP process and new sessions.
#' @param env Optional environment entries passed to the ACP process.
#' @param approval Whether Kiro permission requests should wait for widget
#'   approval. When `FALSE`, requests select Kiro's `allow_once` option.
#' @param client_factory ACP client constructor. This is injectable for tests.
#'
#' @return A coroutine handler suitable for [assistantUIServer()]. Its
#'   `teardown` attribute closes the ACP child process.
#' @export
make_kiro_handler <- function(command = "kiro-cli", args = "acp",
                              cwd = getwd(), env = NULL, approval = TRUE,
                              client_factory = .acp_client) {
  if (!is.character(command) || length(command) != 1L || !nzchar(command)) {
    stop("make_kiro_handler(): `command` must be one non-empty string.", call. = FALSE)
  }
  if (!is.function(client_factory)) {
    stop("make_kiro_handler(): `client_factory` must be a function.", call. = FALSE)
  }
  if (!is.logical(approval) || length(approval) != 1L || is.na(approval)) {
    stop("make_kiro_handler(): `approval` must be TRUE or FALSE.", call. = FALSE)
  }

  state <- new.env(parent = emptyenv())
  state$client <- NULL
  state$initialize <- NULL
  state$sessions <- list()
  state$active <- list()
  state$closed <- FALSE

  scalar_text <- function(value, default = "") {
    if (is.character(value) && length(value) && !is.na(value[[1L]])) {
      return(value[[1L]])
    }
    default
  }

  option_id <- function(options, kind) {
    if (!length(options)) return(NULL)
    for (option in options) {
      if (identical(option$kind, kind)) return(scalar_text(option$optionId, NULL))
    }
    NULL
  }

  selected_outcome <- function(options, approved) {
    kind <- if (isTRUE(approved)) "allow_once" else "reject_once"
    id <- option_id(options, kind)
    if (is.null(id)) return(list(outcome = list(outcome = "cancelled")))
    list(outcome = list(outcome = "selected", optionId = id))
  }

  result_text <- function(update) {
    values <- character()
    for (part in update$content %||% list()) {
      content <- part$content %||% part
      if (identical(content$type, "text")) {
        text <- scalar_text(content$text)
        if (nzchar(text)) values <- c(values, text)
      }
    }
    if (length(values)) return(paste(values, collapse = "\n"))
    raw <- update$rawOutput
    if (is.null(raw)) return("")
    if (is.character(raw)) return(paste(raw, collapse = "\n"))
    .acp_json(raw)
  }

  show_tool <- function(turn, tool, requires_approval =
                        isTRUE(approval) && identical(tool$status, "pending")) {
    id <- scalar_text(tool$toolCallId)
    if (!nzchar(id) || id %in% turn$shown_tools) return(invisible(FALSE))
    turn$shown_tools <- c(turn$shown_tools, id)
    name <- scalar_text(tool$title)
    if (!nzchar(name)) name <- scalar_text(tool$kind, "Kiro tool")
    if (is.function(turn$on_tool_call)) {
      turn$on_tool_call(
        tool_call_id = id,
        tool_name = name,
        args = tool$rawInput %||% list(),
        annotations = list(
          requiresApproval = isTRUE(requires_approval),
          kind = tool$kind,
          status = tool$status
        )
      )
    }
    invisible(TRUE)
  }

  on_notification <- function(method, params) {
    if (!identical(method, "session/update")) return(invisible(NULL))
    session_id <- scalar_text(params$sessionId)
    turn <- state$active[[session_id]]
    if (is.null(turn)) return(invisible(NULL))
    update <- params$update
    kind <- scalar_text(update$sessionUpdate)

    if (identical(kind, "agent_message_chunk")) {
      text <- scalar_text(update$content$text)
      if (nzchar(text) && is.function(turn$on_chunk)) turn$on_chunk(text)
    } else if (identical(kind, "agent_thought_chunk")) {
      text <- scalar_text(update$content$text)
      if (nzchar(text) && is.function(turn$on_thinking)) turn$on_thinking(text)
    } else if (identical(kind, "tool_call")) {
      show_tool(turn, update)
    } else if (identical(kind, "tool_call_update") &&
               scalar_text(update$status) %in% c("completed", "failed")) {
      if (is.function(turn$on_tool_result)) {
        turn$on_tool_result(
          tool_call_id = scalar_text(update$toolCallId),
          result = result_text(update),
          is_error = identical(update$status, "failed")
        )
      }
    }
    invisible(NULL)
  }

  on_request <- function(method, params) {
    if (!identical(method, "session/request_permission")) return(NULL)
    session_id <- scalar_text(params$sessionId)
    turn <- state$active[[session_id]]
    if (is.null(turn)) return(list(outcome = list(outcome = "cancelled")))

    tool <- params$toolCall %||% list()
    tool_id <- scalar_text(tool$toolCallId)
    show_tool(turn, tool, requires_approval = isTRUE(approval))
    options <- params$options %||% list()

    if (!isTRUE(approval)) return(selected_outcome(options, TRUE))
    if (!is.function(turn$wait_for_approval)) return(selected_outcome(options, FALSE))

    decision <- tryCatch(turn$wait_for_approval(tool_id), error = function(error) error)
    if (inherits(decision, "error")) return(selected_outcome(options, FALSE))
    if (!promises::is.promising(decision)) {
      approved <- if (is.list(decision)) decision$approved else decision
      return(selected_outcome(options, isTRUE(approved)))
    }

    promises::promise(function(resolve, reject) {
      pending <- new.env(parent = emptyenv())
      pending$open <- TRUE
      finish <- function(value) {
        if (!isTRUE(pending$open)) return(invisible(FALSE))
        pending$open <- FALSE
        turn$pending_permissions[[tool_id]] <- NULL
        resolve(value)
        invisible(TRUE)
      }
      turn$pending_permissions[[tool_id]] <- function() {
        finish(list(outcome = list(outcome = "cancelled")))
      }
      promises::then(
        decision,
        function(value) {
          approved <- if (is.list(value)) value$approved else value
          finish(selected_outcome(options, isTRUE(approved)))
        },
        function(error) finish(selected_outcome(options, FALSE))
      )
    })
  }

  ensure_client <- function() {
    if (isTRUE(state$closed)) {
      stop("Kiro ACP handler has been torn down.", call. = FALSE)
    }
    if (!is.null(state$client)) return(state$client)

    state$client <- client_factory(
      command = command,
      args = args,
      env = env,
      wd = cwd,
      on_notification = on_notification,
      on_request = on_request,
      on_stderr = function(text) invisible(NULL)
    )
    version <- tryCatch(
      as.character(utils::packageVersion("shinyAssistantUI")),
      error = function(error) "unknown"
    )
    state$initialize <- state$client$request("initialize", list(
      protocolVersion = 1L,
      clientCapabilities = list(
        fs = list(readTextFile = FALSE, writeTextFile = FALSE),
        terminal = FALSE
      ),
      clientInfo = list(name = "shinyAssistantUI", version = version)
    ))
    state$client
  }

  ensure_session <- function(thread_id) {
    existing <- state$sessions[[thread_id]]
    if (is.character(existing) && length(existing) == 1L) {
      return(promises::promise_resolve(existing))
    }
    if (promises::is.promising(existing)) return(existing)

    client <- ensure_client()
    pending <- promises::then(state$initialize, function(value) {
      client$request("session/new", list(cwd = cwd, mcpServers = list()))
    })
    pending <- promises::then(
      pending,
      function(value) {
        session_id <- scalar_text(value$sessionId)
        if (!nzchar(session_id)) stop("Kiro ACP session/new returned no sessionId.", call. = FALSE)
        state$sessions[[thread_id]] <- session_id
        session_id
      },
      function(error) {
        state$sessions[[thread_id]] <- NULL
        stop(error)
      }
    )
    state$sessions[[thread_id]] <- pending
    pending
  }

  handler <- coro::async(function(
    message, thread_id, attachments,
    on_chunk, on_done, on_error,
    on_tool_call, on_tool_result, on_thinking = NULL,
    is_cancelled, wait_for_approval = NULL, register_cancel
  ) {
    client <- NULL
    session_id <- NULL
    turn <- NULL
    tryCatch({
      client <- ensure_client()
      session_id <- coro::await(ensure_session(thread_id))
      turn <- new.env(parent = emptyenv())
      turn$on_chunk <- on_chunk
      turn$on_tool_call <- on_tool_call
      turn$on_tool_result <- on_tool_result
      turn$on_thinking <- on_thinking
      turn$wait_for_approval <- wait_for_approval
      turn$shown_tools <- character()
      turn$pending_permissions <- list()
      state$active[[session_id]] <- turn
      on.exit({
        if (identical(state$active[[session_id]], turn)) state$active[[session_id]] <- NULL
      }, add = TRUE)

      cancelled <- FALSE
      register_cancel(function() {
        if (cancelled) return(invisible(NULL))
        cancelled <<- TRUE
        client$notify("session/cancel", list(sessionId = session_id))
        pending <- turn$pending_permissions
        turn$pending_permissions <- list()
        for (cancel_permission in pending) {
          if (is.function(cancel_permission)) {
            tryCatch(cancel_permission(), error = function(error) NULL)
          }
        }
        invisible(NULL)
      })

      response <- coro::await(client$request("session/prompt", list(
        sessionId = session_id,
        prompt = list(list(type = "text", text = message %||% ""))
      )))
      if (is.function(on_done)) on_done()
      invisible(response)
    }, error = function(error) {
      if (is.function(on_error)) on_error(conditionMessage(error))
      invisible(NULL)
    })
  })

  attr(handler, ".coroutine_source") <- .coro_source(handler)
  attr(handler, "supports_concurrent_threads") <- TRUE
  attr(handler, "teardown") <- function() {
    if (isTRUE(state$closed)) return(invisible(FALSE))
    state$closed <- TRUE
    active <- state$active
    state$active <- list()
    for (turn in active) {
      pending <- turn$pending_permissions %||% list()
      for (cancel_permission in pending) {
        if (is.function(cancel_permission)) {
          tryCatch(cancel_permission(), error = function(error) NULL)
        }
      }
    }
    client <- state$client
    state$client <- NULL
    state$initialize <- NULL
    state$sessions <- list()
    if (!is.null(client)) tryCatch(client$close(), error = function(error) NULL)
    invisible(TRUE)
  }

  handler
}

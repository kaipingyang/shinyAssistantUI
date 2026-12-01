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
#' @param mcp_servers MCP servers passed to ACP `session/new` and
#'   `session/load`, already in ACP shape (`list(name, command, args,
#'   env = list(list(name, value)))` for stdio). Either a list, or a
#'   `function(thread_id)` returning one (per-thread environment, e.g. a thread
#'   id for routing). Defaults to none.
#'
#' @return A coroutine handler suitable for [assistantUIServer()]. Its
#'   `teardown` attribute closes the ACP child process. Further attributes:
#'   `load_session(session_id, thread_id, cwd)` (ACP `session/load`; resolves to
#'   the replayed `session/update` payloads and binds the thread to that
#'   session), `commands()` (latest `_kiro.dev/commands/available` command
#'   list) and `set_permission_mode(mode)` (`"ask"` or `"trust_all"`).
#' @export
make_kiro_handler <- function(command = "kiro-cli", args = "acp",
                              cwd = getwd(), env = NULL, approval = TRUE,
                              client_factory = .acp_client,
                              mcp_servers = NULL) {
  if (!is.character(command) || length(command) != 1L || !nzchar(command)) {
    stop("make_kiro_handler(): `command` must be one non-empty string.", call. = FALSE)
  }
  if (!is.function(client_factory)) {
    stop("make_kiro_handler(): `client_factory` must be a function.", call. = FALSE)
  }
  if (!is.logical(approval) || length(approval) != 1L || is.na(approval)) {
    stop("make_kiro_handler(): `approval` must be TRUE or FALSE.", call. = FALSE)
  }
  if (!is.null(mcp_servers) && !is.list(mcp_servers) && !is.function(mcp_servers)) {
    stop("make_kiro_handler(): `mcp_servers` must be NULL, a list or a function.",
         call. = FALSE)
  }

  state <- new.env(parent = emptyenv())
  state$client <- NULL
  state$initialize <- NULL
  state$sessions <- list()
  state$active <- list()
  state$replays <- list()   # session id -> env collecting session/load replay
  state$commands <- list()
  state$approval <- approval
  cwd_default <- cwd
  state$closed <- FALSE

  scalar_text <- .kiro_scalar_text

  servers_for <- function(thread_id) {
    servers <- if (is.function(mcp_servers)) mcp_servers(thread_id) else mcp_servers
    if (is.null(servers)) list() else unname(servers)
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

  result_text <- .kiro_tool_result_text

  # Tool cards. A card is announced once per toolCallId and then updated in
  # place (same id, idempotent re-emit) when a later snapshot adds arguments the
  # card does not have yet, or when the call starts to need approval. Keys that
  # the card already has are never overwritten by a later, partial snapshot.
  merge_args <- function(known, incoming) {
    if (!is.list(incoming) || !length(incoming) || is.null(names(incoming))) return(known)
    if (!length(known)) return(incoming)
    for (key in names(incoming)) {
      if (nzchar(key) && is.null(known[[key]])) known[key] <- list(incoming[[key]])
    }
    known
  }

  emit_tool <- function(turn, id) {
    card <- turn$tools[[id]]
    if (is.function(turn$on_tool_call)) {
      turn$on_tool_call(
        tool_call_id = id,
        tool_name = card$name,
        args = card$args,
        annotations = list(
          requiresApproval = isTRUE(card$requires_approval),
          kind = card$kind,
          status = card$status
        )
      )
    }
    invisible(TRUE)
  }

  # A card asks for approval only once Kiro actually sends
  # session/request_permission (on_request), never because a tool_call arrives
  # with status "pending": Kiro announces many pending calls it never asks about
  # (trusted reads, tool loading), and a decision clicked before the request
  # exists has no resolver and is dropped, leaving the later request waiting
  # forever (real kiro-cli 3.7.1, spec 2.1).
  show_tool <- function(turn, tool, requires_approval = FALSE) {
    id <- scalar_text(tool$toolCallId)
    if (!nzchar(id)) return(invisible(FALSE))
    card <- turn$tools[[id]]
    if (is.null(card)) {
      name <- scalar_text(tool$title)
      if (!nzchar(name)) name <- scalar_text(tool$kind, "Kiro tool")
      turn$tools[[id]] <- list(
        name = name, args = merge_args(list(), tool$rawInput),
        requires_approval = isTRUE(requires_approval),
        kind = tool$kind, status = tool$status
      )
      turn$open_tools <- c(turn$open_tools, id)
      return(emit_tool(turn, id))
    }
    args <- merge_args(card$args, tool$rawInput)
    needs <- isTRUE(card$requires_approval) || isTRUE(requires_approval)
    if (identical(args, card$args) && identical(needs, isTRUE(card$requires_approval))) {
      return(invisible(FALSE))
    }
    card$args <- args
    card$requires_approval <- needs
    turn$tools[[id]] <- card
    emit_tool(turn, id)
  }

  # Every card of a turn that ended abnormally (Stop, error) gets one terminal
  # result, like interrupt_tool_blocks() in the Claude handler: the ACP agent
  # answers `cancelled` without a final tool_call_update.
  interrupt_open_tools <- function(turn) {
    open <- turn$open_tools
    turn$open_tools <- character()
    if (!is.function(turn$on_tool_result)) return(invisible(NULL))
    for (id in open) {
      tryCatch(turn$on_tool_result(tool_call_id = id, result = "Interrupted", is_error = TRUE),
               error = function(error) NULL)
    }
    invisible(NULL)
  }

  settle_permissions <- function(turn) {
    pending <- turn$pending_permissions
    turn$pending_permissions <- list()
    for (cancel_permission in pending) {
      if (is.function(cancel_permission)) {
        tryCatch(cancel_permission(), error = function(error) NULL)
      }
    }
    invisible(NULL)
  }

  # Runs synchronously when the session/prompt response line is dispatched, so
  # updates that follow it in the same read batch no longer reach this turn.
  close_turn <- function(session_id, turn) {
    turn$closed <- TRUE
    if (identical(state$active[[session_id]], turn)) state$active[[session_id]] <- NULL
    invisible(NULL)
  }

  on_notification <- function(method, params) {
    if (identical(method, "_kiro.dev/commands/available")) {
      if (is.list(params$commands)) state$commands <- params$commands
      return(invisible(NULL))
    }
    if (!identical(method, "session/update")) return(invisible(NULL))
    session_id <- scalar_text(params$sessionId)
    turn <- state$active[[session_id]]
    if (is.null(turn)) {
      replay <- state$replays[[session_id]]
      if (!is.null(replay) && is.list(params$update)) {
        replay$updates[[length(replay$updates) + 1L]] <- params$update
      }
      return(invisible(NULL))
    }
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
      id <- scalar_text(update$toolCallId)
      turn$open_tools <- setdiff(turn$open_tools, id)
      if (is.function(turn$on_tool_result)) {
        turn$on_tool_result(
          tool_call_id = id,
          result = result_text(update),
          is_error = identical(update$status, "failed")
        )
      }
    } else if (identical(kind, "tool_call_update") && !is.null(update$rawInput) &&
               !is.null(turn$tools[[scalar_text(update$toolCallId)]])) {
      show_tool(turn, update, requires_approval = FALSE)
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
    show_tool(turn, tool, requires_approval = isTRUE(state$approval))
    options <- params$options %||% list()

    if (!isTRUE(state$approval)) return(selected_outcome(options, TRUE))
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
        # Also retire this turn's own approval request (only this tool id).
        expire <- attr(decision, "cancel", exact = TRUE)
        if (is.function(expire)) tryCatch(expire(), error = function(error) NULL)
        invisible(TRUE)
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
      client$request("session/new", list(cwd = cwd, mcpServers = servers_for(thread_id)))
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

  # Synchronous turn setup, kept out of the coroutine body (CLAUDE.md: small,
  # pure-orchestration async). Registers the turn, the Stop hook and sends the
  # prompt; the turn is closed in stream order by the response hook.
  open_turn <- function(client, session_id, message, callbacks, register_cancel) {
    turn <- new.env(parent = emptyenv())
    for (name in names(callbacks)) assign(name, callbacks[[name]], envir = turn)
    turn$tools <- list()
    turn$open_tools <- character()
    turn$pending_permissions <- list()
    turn$cancelled <- FALSE
    turn$closed <- FALSE
    state$active[[session_id]] <- turn

    if (is.function(register_cancel)) register_cancel(function() {
      if (isTRUE(turn$cancelled)) return(invisible(NULL))
      turn$cancelled <- TRUE
      if (!isTRUE(turn$closed)) client$notify("session/cancel", list(sessionId = session_id))
      settle_permissions(turn)
      invisible(NULL)
    })

    turn$prompt <- client$request(
      "session/prompt",
      list(sessionId = session_id, prompt = list(list(type = "text", text = message %||% ""))),
      on_response = function(response) close_turn(session_id, turn)
    )
    turn
  }

  # Terminal bookkeeping before on_done/on_error (all synchronous).
  end_turn <- function(session_id, turn, response = NULL, failed = FALSE) {
    if (is.null(turn)) return(invisible(NULL))
    close_turn(session_id, turn)
    settle_permissions(turn)
    stop_reason <- scalar_text(response$stopReason)
    if (isTRUE(failed) || isTRUE(turn$cancelled) || identical(stop_reason, "cancelled")) {
      interrupt_open_tools(turn)
    }
    invisible(NULL)
  }

  handler <- coro::async(function(
    message, thread_id, attachments,
    on_chunk, on_done, on_error,
    on_tool_call, on_tool_result, on_thinking = NULL,
    is_cancelled, wait_for_approval = NULL, register_cancel
  ) {
    session_id <- NULL
    turn <- NULL
    tryCatch({
      client <- ensure_client()
      session_id <- coro::await(ensure_session(thread_id))
      turn <- open_turn(client, session_id, message, list(
        on_chunk = on_chunk, on_tool_call = on_tool_call,
        on_tool_result = on_tool_result, on_thinking = on_thinking,
        wait_for_approval = wait_for_approval
      ), register_cancel)
      response <- coro::await(turn$prompt)
      end_turn(session_id, turn, response)
      if (is.function(on_done)) on_done()
      invisible(response)
    }, error = function(error) {
      end_turn(session_id, turn, failed = TRUE)
      if (is.function(on_error)) on_error(conditionMessage(error))
      invisible(NULL)
    })
  })

  attr(handler, ".coroutine_source") <- .coro_source(handler)
  attr(handler, "supports_concurrent_threads") <- TRUE
  # History (spec addin-backend-decoupling R2.2): ACP `session/load` replays the
  # whole conversation as `session/update` notifications before it answers.
  # They are collected (not rendered live) and the thread is bound to the
  # loaded session, so the next prompt on that thread continues it (R2.3).
  attr(handler, "load_session") <- function(session_id, thread_id, cwd = NULL) {
    session_id <- scalar_text(session_id)
    thread_id <- scalar_text(thread_id)
    if (!nzchar(session_id) || !nzchar(thread_id)) {
      return(promises::promise_reject(simpleError(
        "Kiro load_session(): `session_id` and `thread_id` are required.")))
    }
    if (!is.null(state$active[[session_id]])) {
      return(promises::promise_reject(simpleError(
        "Kiro session is running a turn; load it after the turn ends.")))
    }
    target_cwd <- scalar_text(cwd, cwd_default)
    client <- tryCatch(ensure_client(), error = function(error) error)
    if (inherits(client, "error")) return(promises::promise_reject(client))
    promises::then(state$initialize, function(value) {
      replay <- new.env(parent = emptyenv())
      replay$updates <- list()
      state$replays[[session_id]] <- replay
      stop_collecting <- function(...) {
        if (identical(state$replays[[session_id]], replay)) state$replays[[session_id]] <- NULL
        invisible(NULL)
      }
      promises::then(
        client$request(
          "session/load",
          list(sessionId = session_id, cwd = target_cwd, mcpServers = servers_for(thread_id)),
          on_response = stop_collecting
        ),
        function(response) {
          state$sessions[[thread_id]] <- session_id
          replay$updates
        },
        function(error) {
          stop_collecting()
          stop(error)
        }
      )
    })
  }
  attr(handler, "commands") <- function() state$commands
  attr(handler, "set_permission_mode") <- function(mode) {
    mode <- scalar_text(mode)
    if (!mode %in% c("ask", "trust_all")) {
      stop("Kiro permission mode must be \"ask\" or \"trust_all\".", call. = FALSE)
    }
    state$approval <- identical(mode, "ask")
    invisible(mode)
  }
  attr(handler, "teardown") <- function() {
    if (isTRUE(state$closed)) return(invisible(FALSE))
    state$closed <- TRUE
    active <- state$active
    state$active <- list()
    for (turn in active) settle_permissions(turn)
    client <- state$client
    state$client <- NULL
    state$initialize <- NULL
    state$sessions <- list()
    state$replays <- list()
    if (!is.null(client)) tryCatch(client$close(), error = function(error) NULL)
    invisible(TRUE)
  }

  handler
}

.kiro_scalar_text <- function(value, default = "") {
  if (is.character(value) && length(value) && !is.na(value[[1L]])) {
    return(value[[1L]])
  }
  default
}

# Text of a Kiro tool_call_update: text content blocks, else rawOutput (live
# updates carry `content`; session/load replays carry only `rawOutput`).
.kiro_tool_result_text <- function(update) {
  values <- character()
  for (part in update$content %||% list()) {
    content <- part$content %||% part
    if (identical(content$type, "text")) {
      text <- .kiro_scalar_text(content$text)
      if (nzchar(text)) values <- c(values, text)
    }
  }
  if (length(values)) return(paste(values, collapse = "\n"))
  raw <- update$rawOutput
  if (is.null(raw)) return("")
  if (is.character(raw)) return(paste(raw, collapse = "\n"))
  .acp_json(raw)
}

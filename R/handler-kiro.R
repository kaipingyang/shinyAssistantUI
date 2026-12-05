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
#' @param env Optional environment entries passed to the ACP process, or a
#'   function returning them, called each time the ACP process is started.
#' @param approval Whether Kiro permission requests should wait for widget
#'   approval. When `FALSE`, requests select Kiro's `allow_once` option.
#' @param client_factory ACP client constructor. This is injectable for tests.
#' @param mcp_servers MCP servers passed to ACP `session/new` and
#'   `session/load`, already in ACP shape (`list(name, command, args,
#'   env = list(list(name, value)))` for stdio). Either a list, or a
#'   `function(thread_id)` returning one (per-thread environment, e.g. a thread
#'   id for routing). Defaults to none.
#' @param pin_tools Optional character vector of MCP tool ids
#'   (`"server::tool"`, e.g. `"r_session::run_r"`) that Kiro must keep in the
#'   model's tool list instead of deferring them behind its tool search
#'   (Kiro 3.7 defers every MCP tool by default, so the model has to load a tool
#'   before it can call it). Sent once per ACP process in `initialize` as
#'   `clientCapabilities._meta.kiro.settings.toolSearch.neverDefer`; does not
#'   change the user's Kiro settings. Defaults to none.
#' @param steering Optional short instructions for the model, as one string or
#'   a `function(thread_id)` returning one. Sent with `session/new` and
#'   `session/load` as a Kiro client steering document
#'   (`_meta.kiro.steering`, inclusion `"always"`) — session context, not user
#'   text, so it is never prepended to prompts or shown in replayed history.
#'   `NULL` or `""` sends nothing.
#' @param mcp_ready_timeout Seconds the first turn of a session waits for the
#'   injected `mcp_servers` to report ready before it sends the prompt (Kiro
#'   answers `session/new` before stdio servers have connected, and a turn
#'   started earlier does not see their tools). Readiness is
#'   `_kiro.dev/mcp/server_initialized` (v1 engine) or a settled server status
#'   in `_kiro/mcp/status` (v2 engine). After the wait (or the timeout) the
#'   session never waits again. `0` disables it.
#'
#' @return A coroutine handler suitable for [assistantUIServer()]. Its
#'   `teardown` attribute closes the ACP child process. Further attributes:
#'   `load_session(session_id, thread_id, cwd)` (ACP `session/load`; resolves to
#'   the replayed `session/update` payloads and binds the thread to that
#'   session), `bind_session(session_id, thread_id, cwd)` (bind a thread to a
#'   saved session without loading it; the first prompt on that thread runs
#'   `session/load` first), `prewarm()` (start the process and `initialize`
#'   now, creating no session), `commands()` (latest Kiro command list) and
#'   `set_permission_mode(mode)` (`"ask"` or `"trust_all"`).
#' @export
make_kiro_handler <- function(command = "kiro-cli", args = "acp",
                              cwd = getwd(), env = NULL, approval = TRUE,
                              client_factory = .acp_client,
                              mcp_servers = NULL, pin_tools = NULL,
                              steering = NULL, mcp_ready_timeout = 10) {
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

  if (!is.null(pin_tools)) {
    if (!is.character(pin_tools) || anyNA(pin_tools)) {
      stop("make_kiro_handler(): `pin_tools` must be a character vector.", call. = FALSE)
    }
    if (!all(grepl("^[^:]+::[^:]+$", pin_tools))) {
      stop("make_kiro_handler(): `pin_tools` entries must look like \"server::tool\".",
           call. = FALSE)
    }
  }
  client_capabilities <- .kiro_client_capabilities(pin_tools)
  if (!is.null(steering) && !is.function(steering) &&
      !(is.character(steering) && length(steering) == 1L && !is.na(steering))) {
    stop("make_kiro_handler(): `steering` must be NULL, one string or a function.",
         call. = FALSE)
  }

  if (!is.numeric(mcp_ready_timeout) || length(mcp_ready_timeout) != 1L ||
      is.na(mcp_ready_timeout) || mcp_ready_timeout < 0) {
    stop("make_kiro_handler(): `mcp_ready_timeout` must be one number >= 0.", call. = FALSE)
  }

  state <- new.env(parent = emptyenv())
  state$client <- NULL
  state$initialize <- NULL
  state$sessions <- list()
  state$active <- list()
  state$replays <- list()   # session id -> env collecting session/load replay
  state$commands <- list()
  state$mcp_ready <- list()     # session id -> MCP server names Kiro reported initialized
  state$mcp_checked <- list()   # session id -> TRUE once the first turn waited
  state$mcp_view <- list()      # session id -> MCP server views for the inspector (Plan 201)
  state$pending_loads <- list() # thread id -> list(session_id, cwd): session/load on first send
  state$approval <- approval
  cwd_default <- cwd
  state$closed <- FALSE

  scalar_text <- .kiro_scalar_text

  servers_for <- function(thread_id) {
    servers <- if (is.function(mcp_servers)) mcp_servers(thread_id) else mcp_servers
    if (is.null(servers)) list() else unname(servers)
  }

  # session/new and session/load parameters: MCP servers plus the optional
  # steering doc (OPT-015), resolved for this thread.
  session_params <- function(thread_id, params) {
    params$mcpServers <- servers_for(thread_id)
    text <- if (is.function(steering)) steering(thread_id) else steering
    meta <- .kiro_steering_meta(text)
    if (!is.null(meta)) params[["_meta"]] <- meta
    params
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
    # OPT-016: the v2 engine (`sess_` ids) reports every server's status in one
    # list instead; a server that is no longer "connecting" (connected, failed,
    # disabled, ...) will not change the first tool list any more.
    if (identical(method, "_kiro/mcp/status")) {
      sid <- scalar_text(params$sessionId)
      if (!nzchar(sid)) return(invisible(NULL))
      settled <- character()
      for (server in params$servers %||% list()) {
        name <- scalar_text(if (is.list(server)) server$name else NULL)
        status <- scalar_text(if (is.list(server)) server$status else NULL)
        if (nzchar(name) && nzchar(status) &&
            !status %in% c("connecting", "pending", "starting", "initializing")) {
          settled <- c(settled, name)
        }
      }
      if (length(settled)) state$mcp_ready[[sid]] <- union(state$mcp_ready[[sid]], settled)
      # Plan 201: the inspector's MCP tab (display fields only).
      state$mcp_view[[sid]] <- .kiro_mcp_servers_view(params$servers)
      return(invisible(NULL))
    }
    if (identical(method, "_kiro.dev/mcp/server_initialized")) {
      sid <- scalar_text(params$sessionId)
      name <- scalar_text(params$serverName)
      if (nzchar(sid) && nzchar(name)) {
        state$mcp_ready[[sid]] <- union(state$mcp_ready[[sid]], name)
        state$mcp_view[[sid]] <- .kiro_mcp_upsert(state$mcp_view[[sid]], name, "connected")
      }
      return(invisible(NULL))
    }
    if (identical(method, "_kiro.dev/mcp/server_init_failure")) {
      sid <- scalar_text(params$sessionId)
      name <- scalar_text(params$serverName)
      if (nzchar(sid) && nzchar(name)) {
        state$mcp_ready[[sid]] <- union(state$mcp_ready[[sid]], name)
        error <- params$error
        if (is.list(error)) error <- error$message
        state$mcp_view[[sid]] <- .kiro_mcp_upsert(
          state$mcp_view[[sid]], name, "failed",
          error = if (is.character(error) && length(error) == 1L) error else NULL)
      }
      return(invisible(NULL))
    }
    if (identical(method, "_kiro.dev/commands/available")) {
      if (is.list(params$commands)) state$commands <- params$commands
      return(invisible(NULL))
    }
    if (!identical(method, "session/update")) return(invisible(NULL))
    # v2 engine: the command list is the standard ACP session update.
    if (identical(scalar_text(params$update$sessionUpdate), "available_commands_update")) {
      if (is.list(params$update$availableCommands)) state$commands <- params$update$availableCommands
      return(invisible(NULL))
    }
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
      env = if (is.function(env)) env() else env,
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
      clientCapabilities = client_capabilities,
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
    load <- state$pending_loads[[thread_id]]
    pending <- promises::then(state$initialize, function(value) {
      if (!is.null(load)) {
        # OPT-016: a thread opened from history continues its saved session.
        # The replay is not collected (the history is already on screen).
        return(promises::then(
          client$request("session/load", session_params(
            thread_id, list(sessionId = load$session_id, cwd = load$cwd %||% cwd))),
          function(response) list(sessionId = load$session_id)
        ))
      }
      client$request("session/new", session_params(thread_id, list(cwd = cwd)))
    })
    pending <- promises::then(
      pending,
      function(value) {
        session_id <- scalar_text(value$sessionId)
        if (!nzchar(session_id)) stop("Kiro ACP session/new returned no sessionId.", call. = FALSE)
        state$sessions[[thread_id]] <- session_id
        state$pending_loads[[thread_id]] <- NULL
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

  # OPT-015: the first turn of a session waits (bounded) until Kiro reports the
  # injected MCP servers initialized, so pinned tools are in the model's first
  # tool list. Resolves TRUE to go on, FALSE when the turn was stopped meanwhile.
  servers_ready <- function(session_id, thread_id, is_cancelled, register_cancel) {
    if (isTRUE(state$mcp_checked[[session_id]]) || mcp_ready_timeout <= 0) {
      return(promises::promise_resolve(TRUE))
    }
    expected <- vapply(servers_for(thread_id), function(server) {
      scalar_text(if (is.list(server)) server$name else NULL)
    }, character(1))
    expected <- expected[nzchar(expected)]
    missing <- function() setdiff(expected, state$mcp_ready[[session_id]] %||% character())
    if (!length(missing())) {
      state$mcp_checked[[session_id]] <- TRUE
      return(promises::promise_resolve(TRUE))
    }
    stopped <- FALSE
    if (is.function(register_cancel)) register_cancel(function() {
      stopped <<- TRUE
      invisible(NULL)
    })
    deadline <- Sys.time() + mcp_ready_timeout
    promises::promise(function(resolve, reject) {
      poll <- function() {
        cancelled <- isTRUE(stopped) || isTRUE(state$closed) ||
          (is.function(is_cancelled) && isTRUE(tryCatch(is_cancelled(), error = function(e) FALSE)))
        if (cancelled) return(resolve(FALSE))
        if (!length(missing()) || Sys.time() >= deadline) {
          state$mcp_checked[[session_id]] <- TRUE
          return(resolve(TRUE))
        }
        later::later(poll, 0.1)
      }
      poll()
    })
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

  # OPT-016: the connect phase (process start, initialize, session/new or the
  # lazy session/load) is shown as "connecting" with a working Stop. Stop
  # there settles the turn at once and no prompt is sent; the session keeps
  # being created in the background and is reused by the next message.
  connect_gate <- function(thread_id, register_cancel, on_warming) {
    gate <- new.env(parent = emptyenv())
    gate$cold <- !(is.character(state$sessions[[thread_id]]) &&
                     length(state$sessions[[thread_id]]) == 1L)
    gate$warming <- FALSE
    gate$promise <- promises::promise(function(resolve, reject) gate$resolve <- resolve)
    if (is.function(register_cancel)) register_cancel(function() {
      gate$resolve(structure(list(), class = "kiro_connect_cancelled"))
      invisible(NULL)
    })
    if (isTRUE(gate$cold) && is.function(on_warming)) {
      resuming <- !is.null(state$pending_loads[[thread_id]])
      tryCatch(on_warming(TRUE, resuming), error = function(error) NULL)
      gate$warming <- TRUE
    }
    gate
  }

  connect_session <- function(thread_id, gate) {
    promises::promise_race(ensure_session(thread_id), gate$promise)
  }

  connect_done <- function(gate, on_warming) {
    if (!is.null(gate) && isTRUE(gate$warming) && is.function(on_warming)) {
      gate$warming <- FALSE
      tryCatch(on_warming(FALSE), error = function(error) NULL)
    }
    invisible(NULL)
  }

  stop_requested <- function(value, is_cancelled) {
    inherits(value, "kiro_connect_cancelled") ||
      (is.function(is_cancelled) && isTRUE(tryCatch(is_cancelled(), error = function(e) FALSE)))
  }

  # The prompt is with Kiro: the run is "running" (Stop button) from here on,
  # not only from the first streamed token.
  mark_sent <- function(on_run_phase) {
    if (is.function(on_run_phase)) tryCatch(on_run_phase("streaming"), error = function(error) NULL)
    invisible(NULL)
  }

  handler <- coro::async(function(
    message, thread_id, attachments,
    on_chunk, on_done, on_error,
    on_tool_call, on_tool_result, on_thinking = NULL,
    is_cancelled, wait_for_approval = NULL, register_cancel,
    on_warming = NULL, on_run_phase = NULL
  ) {
    session_id <- NULL
    turn <- NULL
    gate <- NULL
    tryCatch({
      client <- ensure_client()
      gate <- connect_gate(thread_id, register_cancel, on_warming)
      connected <- coro::await(connect_session(thread_id, gate))
      connect_done(gate, on_warming)
      response <- NULL
      if (!stop_requested(connected, is_cancelled)) {
        session_id <- connected
        ready <- coro::await(servers_ready(session_id, thread_id, is_cancelled, register_cancel))
        if (isTRUE(ready) && !stop_requested(NULL, is_cancelled)) {
          turn <- open_turn(client, session_id, message, list(
            on_chunk = on_chunk, on_tool_call = on_tool_call,
            on_tool_result = on_tool_result, on_thinking = on_thinking,
            wait_for_approval = wait_for_approval
          ), register_cancel)
          mark_sent(on_run_phase)
          response <- coro::await(turn$prompt)
          end_turn(session_id, turn, response)
        }
      }
      if (is.function(on_done)) on_done()
      invisible(response)
    }, error = function(error) {
      connect_done(gate, on_warming)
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
          session_params(thread_id, list(sessionId = session_id, cwd = target_cwd)),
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
  # OPT-016: a thread opened from history is bound to its saved session; the
  # first prompt on it runs session/load first (see ensure_session()).
  attr(handler, "bind_session") <- function(session_id, thread_id, cwd = NULL) {
    session_id <- scalar_text(session_id)
    thread_id <- scalar_text(thread_id)
    if (!nzchar(session_id) || !nzchar(thread_id) || isTRUE(state$closed)) {
      return(invisible(FALSE))
    }
    existing <- state$sessions[[thread_id]]
    if (identical(existing, session_id) || promises::is.promising(existing)) {
      return(invisible(FALSE))
    }
    state$sessions[[thread_id]] <- NULL
    state$pending_loads[[thread_id]] <- list(session_id = session_id,
                                             cwd = scalar_text(cwd, cwd_default))
    invisible(TRUE)
  }
  # OPT-016: start kiro-cli and `initialize` before the first message.
  attr(handler, "prewarm") <- function() {
    if (isTRUE(state$closed)) return(invisible(FALSE))
    tryCatch({
      ensure_client()
      # A failed or closed initialize surfaces on the first turn, not here.
      promises::catch(state$initialize, function(error) NULL)
      invisible(TRUE)
    }, error = function(error) invisible(FALSE))
  }
  attr(handler, "commands") <- function() state$commands
  # Plan 201: MCP view of the thread's session (NULL before the session exists)
  # and a reconnect through Kiro's `_kiro/mcp/resetServer`.
  attr(handler, "mcp_status") <- function(thread_id) {
    sid <- state$sessions[[thread_id]]
    if (!is.character(sid) || length(sid) != 1L) return(NULL)
    state$mcp_view[[sid]] %||% list()
  }
  attr(handler, "mcp_reset") <- function(thread_id, name) {
    sid <- state$sessions[[thread_id]]
    if (!is.character(sid) || length(sid) != 1L || is.null(state$client)) {
      stop("No active Kiro session yet", call. = FALSE)
    }
    # Only the v3 engine (`sess_` ids) is known to offer this (probe, kiro-cli 3.8.1).
    if (!startsWith(sid, "sess_")) stop("Reconnect needs the current Kiro engine (kiro-cli 3)", call. = FALSE)
    state$client$request("_kiro/mcp/resetServer", list(sessionId = sid, serverName = name, startOAuth = FALSE))
  }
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
    state$mcp_ready <- list()
    state$mcp_checked <- list()
    state$pending_loads <- list()
    if (!is.null(client)) tryCatch(client$close(), error = function(error) NULL)
    invisible(TRUE)
  }

  handler
}

# ACP clientCapabilities for `initialize`. OPT-015: Kiro (3.7.1, v3 engine)
# defers every MCP tool behind tool search, so the model often answered that
# run_r / AskUserForm were not available. Kiro reads
# `_meta.kiro.settings.toolSearch.neverDefer` (tool ids "server::tool") from the
# client's initialize capabilities and keeps those tools in the model's tool
# list. Process-wide and client-supplied: the user's own Kiro settings files are
# not touched, and other MCP servers stay deferred. `enabled = TRUE` keeps tool
# search itself as it is (the schema requires the flag).
.kiro_client_capabilities <- function(pin_tools = NULL) {
  capabilities <- list(
    fs = list(readTextFile = FALSE, writeTextFile = FALSE),
    terminal = FALSE
  )
  pin_tools <- unique(as.character(pin_tools))
  if (length(pin_tools)) {
    capabilities[["_meta"]] <- list(kiro = list(settings = list(
      toolSearch = list(enabled = TRUE, neverDefer = as.list(pin_tools))
    )))
  }
  capabilities
}

# `_meta` carrying one Kiro client steering document (OPT-015), or NULL when
# there is no text. Kiro adds it to the session's steering context (inclusion
# "always") for both session/new and session/load; it is not a message.
.kiro_steering_meta <- function(text) {
  text <- .kiro_scalar_text(text)
  if (!nzchar(trimws(text))) return(NULL)
  list(kiro = list(steering = list(list(
    name = "shinyassistantui-tools", inclusion = "always", content = text
  ))))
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

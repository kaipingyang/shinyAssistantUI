# Per-run message callbacks of assistantUIServer() (on_chunk, on_done, the
# tool-call events, the proactive/background events, usage, tasks, warming,
# state ...). Moved out of server.R unchanged (0.5.9.9031, decouple plan step 16).
# server.R builds `callback_ctx` once per session and keeps
# `make_callbacks <- function(...) .new_run_callbacks(callback_ctx, ...)`, so the
# public send_tool_call()/send_tool_result() and execute_run() are unchanged.
#
# `ctx` is an environment holding only session-scoped objects that server.R never
# rebinds (session, input_id, the lazy stores and their per-thread envs, the run
# state/diagnostics/git helpers, the a2ui transport, the run-id env). Values that
# server.R mutates with `<<-` are reached through functions: `diagnostics_emit`
# reads `diagnostics_closing` itself and `is_finalized()` reads
# `session_finalized`. Per-run values (thread, run, project, queued time) stay
# arguments, so a finished run is never retained by the ctx.
#
# The ctx members are bound to locals once per run; the per-chunk callbacks then
# look them up in this frame, one level up, as they did in server.R. Keep these
# plain functions: they are called from handler coroutines (Plan 138/140) and on
# every streamed chunk, so do not wrap them or add layers per call. Message names
# stay literal strings (input_id, colon, name) for the protocol scanner.
.new_run_callbacks <- function(ctx, thread_id, run_id = NULL, project = NULL,
                               queued_ms = 0) {
  session <- ctx$session
  input_id <- ctx$input_id
  handler <- ctx$handler
  working_dir <- ctx$working_dir
  on_edits <- ctx$on_edits
  on_open_file <- ctx$on_open_file
  send_run_state <- ctx$send_run_state
  refresh_git_branch <- ctx$refresh_git_branch
  forget_run_project <- ctx$forget_run_project
  diagnostics_emit <- ctx$diagnostics_emit
  diagnostics_owned <- ctx$diagnostics_owned
  diagnostics_service <- ctx$diagnostics_service
  diagnostics_writer <- ctx$diagnostics_writer
  normalize_continuation_kind <- ctx$normalize_continuation_kind
  prepare_lazy_history_results <- ctx$prepare_lazy_history_results
  lazy_tool_results <- ctx$lazy_tool_results
  lazy_tool_full <- ctx$lazy_tool_full
  lazy_full_threshold <- ctx$lazy_full_threshold
  tool_delta_bytes <- ctx$tool_delta_bytes
  tool_result_annotations <- ctx$tool_result_annotations
  tool_result_key <- ctx$tool_result_key
  a2ui_transport <- ctx$a2ui_transport
  active_run_ids <- ctx$active_run_ids
  # 任务 D：per-run 编辑揭示 tracker——run 结束只揭示最近一次成功编辑的文件。
  edit_reveal <- .new_edit_reveal_tracker()
  settled <- FALSE
  mark_running <- function() {
    if (settled) return(invisible(FALSE))
    send_run_state(thread_id, run_id, "running", stage = "streaming")
  }
  settle_run <- function(phase) {
    if (settled) return(invisible(FALSE))
    accepted <- send_run_state(thread_id, run_id, phase)
    settled <<- TRUE
    invisible(accepted)
  }
  on_diagnostics <- function(event, metrics = list()) {
    # 0.5.9.9003: the handler cannot see the scheduler queue; fill it in here.
    if (identical(event, "send_timing") && "queuedMs" %in% names(metrics)) {
      metrics$queuedMs <- queued_ms
    }
    diagnostics_emit(event, metrics, thread_id = thread_id, run_id = run_id)
  }
  # Global observations use the sink identity, not the per-run wrapper identity.
  attr(on_diagnostics, "diagnostics_sink") <- if (!diagnostics_owned) {
    diagnostics_service$emit
  } else {
    diagnostics_writer$write_event
  }
  list(
    on_diagnostics = on_diagnostics,
    on_run_phase = function(stage) {
      if (settled) return(invisible(FALSE))
      phase <- if (stage %in% c("streaming", "finalizing")) "running" else "connecting"
      send_run_state(thread_id, run_id, phase, stage = stage)
    },
    on_chunk = function(text) {
      mark_running()
      session$sendCustomMessage(paste0(input_id, ":chunk"),
                                list(text = text, threadId = thread_id))
    },
    on_done = function(suggestions = list()) {
      if (!settle_run("complete")) return(invisible(NULL))
      diagnostics_emit("turn_done", list(success = TRUE), thread_id, run_id)
      refresh_git_branch(project)
      forget_run_project(run_id)
      reveal_path <- edit_reveal$flush()
      # 本轮所有成功编辑 → on_edits。始终 take 以清空累积；callback 显式
      # 返回 FALSE 时，host 选择隐藏整套 IDE edit presentation（markers + 自动 reveal）。
      run_edits <- edit_reveal$take_edits()
      reveal_edits <- TRUE
      if (!is.null(on_edits) && length(run_edits)) {
        edit_result <- tryCatch(.call_compatible_callback(on_edits, list(
          edits = run_edits,
          thread_id = thread_id,
          project = project
        )), error = function(e) NULL)
        if (identical(edit_result, FALSE)) reveal_edits <- FALSE
      }
      if (isTRUE(reveal_edits) && !is.null(on_open_file) && !is.null(reveal_path)) {
        tryCatch(.call_compatible_callback(on_open_file, list(
          path = reveal_path,
          line = NULL,
          thread_id = thread_id,
          project = project,
          focus = FALSE
        )), error = function(e) NULL)
      }
      session$sendCustomMessage(paste0(input_id, ":done"),
                                list(suggestions = suggestions, threadId = thread_id,
                                     runId = run_id))
    },
    # Plan 48B: handler 可随时推送 follow-up 建议(不必等 on_done),渲染在最新回复下方。
    # suggestions = 字符列表 或 list(list(prompt=, text=))；前端归一化。
    on_suggestions = function(suggestions = list()) {
      session$sendCustomMessage(paste0(input_id, ":suggestions"),
                                list(suggestions = suggestions, threadId = thread_id))
    },
    on_error_fn = function(msg) {
      if (!settle_run("error")) return(invisible(NULL))
      diagnostics_emit(
        "turn_error", list(success = FALSE, reason_category = "closed"),
        thread_id, run_id
      )
      refresh_git_branch(project)
      forget_run_project(run_id)
      session$sendCustomMessage(paste0(input_id, ":error"),
                                list(message = msg, threadId = thread_id,
                                     runId = run_id))
    },
    on_auto_continue = function(notice, prompt, kind = NULL) {
      payload <- list(
        notice = notice, prompt = prompt, threadId = thread_id,
        runId = run_id
      )
      kind <- normalize_continuation_kind(kind)
      if (!is.null(kind)) payload$kind <- kind
      session$sendCustomMessage(
        paste0(input_id, ":auto-continue"),
        payload
      )
    },
    on_tool_call = function(tool_call_id, tool_name, args = list(), annotations = list()) {
      mark_running()
      # 注入 inputId，使前端审批 UI 能定位到本 widget 实例的 approval handler
      # （多 widget 同页时模块级单例会串台，靠 inputId 路由隔离）。
      annotations$inputId <- input_id
      annotations$threadId <- thread_id
      assign(
        tool_result_key(thread_id, tool_call_id),
        annotations,
        envir = tool_result_annotations
      )
      # Edit 工具：算 old_string 在文件里的真实起始行 → 前端 diff 显示真实行号(非从 1)。
      # 仅单个 Edit;MultiEdit 多段不同起始行,暂不注入(前端退回 1-based)。
      if (identical(tool_name, "Edit") && is.null(annotations$diffStartLine)) {
        sl <- tryCatch(
          .tool_edit_start_line(
            args$file_path, args$old_string, project %||% working_dir
          ),
          error = function(e) NULL
        )
        if (!is.null(sl)) annotations$diffStartLine <- sl
      }
      metadata_recorder <- attr(handler, "record_tool_metadata")
      if (is.function(metadata_recorder)) {
        tryCatch(
          .call_compatible_callback(metadata_recorder, list(
            tool_call_id = tool_call_id,
            tool_name = tool_name,
            annotations = annotations,
            thread_id = thread_id,
            project = project %||% working_dir
          )),
          error = function(e) NULL
        )
      }
      edit_reveal$note_call(tool_call_id, tool_name, args)
      args_text <- as.character(jsonlite::toJSON(args, auto_unbox = TRUE, pretty = FALSE))
      delta_key <- tool_result_key(thread_id, tool_call_id)
      if (exists(delta_key, envir = tool_delta_bytes, inherits = FALSE)) {
        rm(list = delta_key, envir = tool_delta_bytes)
      }
      # OPT-005: everything above (metadata, diff start line, edit reveal) used the
      # complete args; the browser gets a bounded preview plus a lazy descriptor.
      lazy_args <- if (is.list(args) && !.lazy_tool_args_exempt(tool_name)) .lazy_tool_args_part(
        args, args_text, lazy_tool_full, thread_id, tool_call_id
      ) else NULL
      ui_args <- args
      if (!is.null(lazy_args)) {
        ui_args <- lazy_args$args
        args_text <- lazy_args$argsText
        annotations$lazyArgs <- lazy_args$descriptor
      }
      session$sendCustomMessage(
        paste0(input_id, ":tool-call"),
        list(
          toolCallId  = tool_call_id,
          toolName    = tool_name,
          args        = ui_args,
          argsText    = args_text,
          annotations = annotations,
          threadId    = thread_id
        )
      )
    },
    on_tool_call_start = function(tool_call_id, tool_name, annotations = list()) {
      mark_running()
      annotations$inputId <- input_id
      annotations$threadId <- thread_id
      assign(
        tool_result_key(thread_id, tool_call_id),
        annotations,
        envir = tool_result_annotations
      )
      session$sendCustomMessage(
        paste0(input_id, ":tool-call-start"),
        list(
          toolCallId  = tool_call_id,
          toolName    = tool_name,
          annotations = annotations,
          threadId    = thread_id
        )
      )
    },
    on_tool_call_delta = function(tool_call_id, delta) {
      mark_running()
      # OPT-005: stop forwarding input_json_delta once the streamed preview reaches
      # the lazy threshold; the final tool-call replaces it with preview + descriptor.
      delta_key <- tool_result_key(thread_id, tool_call_id)
      sent <- get0(delta_key, envir = tool_delta_bytes, inherits = FALSE) %||% 0
      if (sent > lazy_full_threshold) return(invisible(NULL))
      delta_bytes <- if (is.character(delta) && length(delta) == 1L && !is.na(delta)) {
        nchar(delta, type = "bytes")
      } else 0
      assign(delta_key, sent + delta_bytes, envir = tool_delta_bytes)
      session$sendCustomMessage(
        paste0(input_id, ":tool-call-delta"),
        list(toolCallId = tool_call_id, delta = delta, threadId = thread_id)
      )
    },
    on_tool_result = function(tool_call_id, result, is_error = FALSE) {
      mark_running()
      edit_reveal$note_result(tool_call_id, is_error)
      annotation_key <- tool_result_key(thread_id, tool_call_id)
      annotations <- get0(annotation_key, envir = tool_result_annotations, inherits = FALSE)
      if (exists(annotation_key, envir = tool_result_annotations, inherits = FALSE)) {
        rm(list = annotation_key, envir = tool_result_annotations)
      }
      result_type <- as.character(annotations$resultType %||% "auto")[[1L]]
      progressive_type <- !(result_type %in% c("html", "image", "file", "table"))
      source_bytes <- tryCatch(
        .claude_tool_result_source_bytes(result),
        error = function(e) NA_real_
      )
      ui_result <- tryCatch(
        .claude_ui_tool_result(result),
        error = function(e) "[UI preview unavailable because the tool result could not be bounded safely.]"
      )
      descriptor <- if (progressive_type) {
        tryCatch(
          lazy_tool_results$put(
            ui_result, thread_id, tool_call_id, source_bytes = source_bytes
          ),
          error = function(e) NULL
        )
      } else .lazy_tool_full_result(
        ui_result, result_type, lazy_tool_full, thread_id, tool_call_id,
        source_bytes = source_bytes
      )
      session$sendCustomMessage(
        paste0(input_id, ":tool-result"),
        list(
          toolCallId = tool_call_id,
          result = descriptor %||% ui_result,
          isError = is_error,
          threadId = thread_id
        )
      )
    },
    on_thinking = function(text) {
      mark_running()
      session$sendCustomMessage(paste0(input_id, ":thinking"),
                                list(text = text, threadId = thread_id))
    },
    on_source = function(url, title = NULL, id = NULL) {
      mark_running()
      session$sendCustomMessage(paste0(input_id, ":source"),
                                list(url = url, title = title, id = id, threadId = thread_id))
    },
    on_image = function(image) {
      mark_running()
      session$sendCustomMessage(paste0(input_id, ":image"),
                                list(image = image, threadId = thread_id))
    },
    # Plan 47 A0 — Data UI:把一个具名数据事件下发为当前 assistant 消息的一个
    # `data-<name>` part(前端 DATA_UI_BY_NAME[name] 渲染)。`data` 为任意 R 列表
    # (经 Shiny 序列化);表格/流程图用 gui_table()/gui_flow() 构造更省心。
    on_data_ui = function(name, data = NULL) {
      mark_running()
      session$sendCustomMessage(paste0(input_id, ":data-ui"),
                                list(name = name, data = data, threadId = thread_id))
    },
    # Plan 47 A1 — Generative-UI primitive:下发一个 {root:{component,props,children}} 布局
    # spec 为当前消息的 generative-ui part(前端用 shinyAllowlist 渲染,未知组件走 Fallback)。
    on_generative_ui = function(spec) {
      mark_running()
      session$sendCustomMessage(paste0(input_id, ":generative-ui"),
                                list(spec = spec, threadId = thread_id))
    },
    on_a2ui = function(operations, event_id = NULL, sequence = NULL) {
      mark_running()
      a2ui_transport$send(
        thread_id, run_id, operations,
        event_id = event_id, sequence = sequence
      )
    },
    on_ag_ui_activity = function(event, event_id = NULL, sequence = NULL) {
      mark_running()
      a2ui_transport$send_activity(
        thread_id, run_id, event,
        event_id = event_id, sequence = sequence,
        allow_new_surfaces = identical(
          get0(thread_id, envir = active_run_ids, inherits = FALSE), run_id
        )
      )
    },
    on_artifact = function(id, title, content, type = "markdown", lang = NULL) {
      mark_running()
      session$sendCustomMessage(paste0(input_id, ":artifact"),
                                list(id = id, title = title, type = type,
                                     content = content, lang = lang, threadId = thread_id))
    },
    # ── ClaudeAgentSDK 能力对齐 ────────────────────────────────────────────
    # Persistent/proactive SDK events are not owned by the foreground run.
    # Keep these closures alive after the handler returns, but never mutate run
    # state: the browser reconciles the full transcript independently.
    on_proactive_messages = function(messages, revision, after_run_id = NULL) {
      # OPT-012: a bounded tail of a huge transcript carries the loader
      # cursor for its older units; full snapshots carry none.
      history_page <- attr(messages, "history_page", exact = TRUE)
      attr(messages, "history_page") <- NULL
      messages <- prepare_lazy_history_results(messages, thread_id)
      payload <- list(
        version = 1L,
        operation = "replace",
        threadId = thread_id,
        revision = as.integer(revision),
        afterRunId = after_run_id,
        messages = messages
      )
      if (is.list(history_page) && isTRUE(history_page$has_more) &&
          is.character(history_page$cursor) && length(history_page$cursor) == 1L &&
          !is.na(history_page$cursor) && nzchar(history_page$cursor)) {
        payload$cursor <- history_page$cursor
        payload$hasMore <- TRUE
      }
      session$sendCustomMessage(paste0(input_id, ":proactive-messages"), payload)
      # 0.5.9.9002: one diagnostics row per snapshot sent (the page records
      # whether it showed it); thread hash and count only.
      diagnostics_emit("history_snapshot", .history_snapshot_metrics(
        "backend", "sent", thread_id, length(messages)
      ), thread_id)
    },
    on_proactive_task = function(task_id, kind, description = NULL, status = NULL,
                                 tool_name = NULL, summary = NULL, ...) {
      session$sendCustomMessage(
        paste0(input_id, ":task"),
        .task_message_payload(task_id, kind, description, status, tool_name, summary,
                              thread_id, run_id = NULL, ...)
      )
    },
    on_proactive_rate_limit = function(status = NULL, resets_at = NULL,
                                       utilization = NULL, type = NULL) {
      session$sendCustomMessage(
        paste0(input_id, ":rate-limit"),
        list(status = status, resetsAt = resets_at, utilization = utilization,
             type = type, threadId = thread_id)
      )
    },
    on_proactive_status = function(status, text = NULL) {
      session$sendCustomMessage(
        paste0(input_id, ":status"),
        list(status = status, text = text, threadId = thread_id)
      )
    },
    # 0.5.9.9008: permission requests waiting behind the shown approval card
    # (lightweight entries: requestId, toolCallId, toolName, agentId, agentLabel).
    on_approval_queue = function(entries = list()) {
      session$sendCustomMessage(
        paste0(input_id, ":approval-queue"),
        list(threadId = thread_id, entries = unname(as.list(entries %||% list())))
      )
    },
    # 0.5.9.9009: a turn the CLI started by itself runs (TRUE) or ended (FALSE).
    on_background_run = function(running = FALSE) {
      session$sendCustomMessage(
        paste0(input_id, ":background-run"),
        list(threadId = thread_id, running = isTRUE(running), source = "cli")
      )
    },
    # #1 成本/用量:ResultMessage 的 total_cost_usd / tokens / turns / duration。
    # 0.5.8.9021: optional input / cache-read / cache-write split of `tokens`
    # (inputTokens, cacheReadTokens, cacheWriteTokens; omitted when unknown).
    on_usage = function(cost_usd = NULL, tokens = NULL, context_tokens = NULL, turns = NULL,
                        duration_ms = NULL, model = NULL, context_window = NULL,
                        input_tokens = NULL, cache_read_tokens = NULL,
                        cache_write_tokens = NULL) {
      payload <- list(costUsd = cost_usd, tokens = tokens,
                      contextTokens = context_tokens, turns = turns,
                      durationMs = duration_ms, model = model,
                      contextWindow = context_window,
                      threadId = thread_id)
      split <- list(inputTokens = input_tokens, cacheReadTokens = cache_read_tokens,
                    cacheWriteTokens = cache_write_tokens)
      split <- Filter(Negate(is.null), split)
      if (length(split)) payload <- c(payload, split)
      session$sendCustomMessage(paste0(input_id, ":usage"), payload)
    },
    # #2 子agent/Task 进度:kind = "started" | "progress" | "notification"。
    on_task = function(task_id, kind, description = NULL, status = NULL,
                       tool_name = NULL, summary = NULL, ...) {
      session$sendCustomMessage(
        paste0(input_id, ":task"),
        .task_message_payload(task_id, kind, description, status, tool_name, summary,
                              thread_id, run_id = run_id, ...)
      )
    },
    # #3 限流告警。
    on_rate_limit = function(status = NULL, resets_at = NULL, utilization = NULL, type = NULL) {
      session$sendCustomMessage(paste0(input_id, ":rate-limit"),
                                list(status = status, resetsAt = resets_at,
                                     utilization = utilization, type = type,
                                     threadId = thread_id))
    },
    # #4 系统状态行:subtype = status/thinking_tokens/init 等。
    on_status = function(status, text = NULL) {
      session$sendCustomMessage(paste0(input_id, ":status"),
                                list(status = status, text = text, threadId = thread_id))
    },
    # #5 命令自动发现:get_server_info() 拉到的 CLI slash 命令 + output styles。
    # 0.5.8.9019: `models` (optional) = the CLI's model list as picker options
    # (value/label/description); omitted when the backend has none to offer.
    on_commands = function(commands = list(), output_styles = list(), models = NULL) {
      payload <- list(commands = commands, outputStyles = output_styles,
                      threadId = thread_id)
      if (length(models)) payload$models <- models
      session$sendCustomMessage(paste0(input_id, ":server-commands"), payload)
    },
    # 每线程冷启动指示:client 首次连接(spawn CLI 子进程)期间 active=TRUE。
    on_warming = function(active, resuming = FALSE) {
      if (isTRUE(active)) {
        send_run_state(thread_id, run_id, "connecting", stage = "cold-connect")
      }
      session$sendCustomMessage(paste0(input_id, ":warming"),
                                list(active = isTRUE(active), resuming = isTRUE(resuming),
                                     threadId = thread_id))
    },
    # Agent 共享状态(Plan 36):handler 调 on_state(list) 推送任意 per-thread 状态快照,
    # 前端 useShinyAgentState() 订阅。
    on_state = function(state) {
      session$sendCustomMessage(paste0(input_id, ":state-snapshot"),
                                list(state = state, threadId = thread_id))
    }
  )
}

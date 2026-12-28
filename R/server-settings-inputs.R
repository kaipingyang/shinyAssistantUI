# Settings and workspace inputs of assistantUIServer(), moved out of server.R
# (0.5.9.9020, pure move). `.bind_settings_inputs()` is called inside the server
# at the place these observers used to be created, so their creation order is
# unchanged. Message and input names stay literal (inst/protocol/manifest.json
# is built by scanning R/*.R for them).

.bind_settings_inputs <- function(session, input_id,
                                  ide_context_provider = NULL,
                                  on_pick_working_dir = NULL,
                                  on_set_working_dir = NULL,
                                  on_save_project = NULL,
                                  on_remove_project = NULL,
                                  on_toggle_files_pane_follow = NULL,
                                  on_toggle_auto_run = NULL,
                                  on_set_default_permission_mode = NULL,
                                  on_set_mode_visibility = NULL,
                                  on_set_composer_density = NULL,
                                  on_set_assistant_text_size = NULL,
                                  on_toggle_run_r = NULL,
                                  on_toggle_claude_edits_in_rstudio = NULL,
                                  workspace_search_provider = NULL) {
  # ── IDE context / workspace mention RPC ─────────────────────────────────────
  # Preview responses contain metadata only. The selection body is sampled again
  # at submit time and is never round-tripped through the browser.
  if (is.function(ide_context_provider)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_ide_context_refresh")]], {
      msg <- session$input[[paste0(input_id, "_ide_context_refresh")]]
      if (is.null(msg)) return()
      context <- .read_ide_context(
        ide_context_provider,
        selection_visible = TRUE,
        thread_id = msg$threadId,
        project = msg$project
      )
      payload <- .ide_context_metadata(context) %||% list()
      payload$requestId <- msg$requestId
      payload$threadId <- msg$threadId
      session$sendCustomMessage(paste0(input_id, ":ide-context"), payload)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  # 工作目录选择器：UI 请求原生弹窗 / 手输路径 → 交回调（addin 负责切目录+重连+重推）。
  if (is.function(on_pick_working_dir)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_pick_working_dir")]], {
      tryCatch(on_pick_working_dir(), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  if (is.function(on_set_working_dir)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_set_working_dir")]], {
      msg <- session$input[[paste0(input_id, "_set_working_dir")]]
      if (is.null(msg)) return()
      path <- if (is.list(msg)) msg$path else msg
      tryCatch(on_set_working_dir(as.character(path %||% "")), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  # 收藏夹：保存当前目录 / 删除某收藏（addin 持久化 + 回推列表）。
  if (is.function(on_save_project)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_save_project")]], {
      tryCatch(on_save_project(), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  if (is.function(on_remove_project)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_remove_project")]], {
      msg <- session$input[[paste0(input_id, "_remove_project")]]
      if (is.null(msg)) return()
      path <- if (is.list(msg)) msg$path else msg
      tryCatch(on_remove_project(as.character(path %||% "")), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  # Files 面板跟随开关切换（addin 持久化偏好）。
  if (is.function(on_toggle_files_pane_follow)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_files_pane_follow")]], {
      msg <- session$input[[paste0(input_id, "_files_pane_follow")]]
      if (is.null(msg)) return()
      value <- if (is.list(msg)) msg$value else msg
      tryCatch(on_toggle_files_pane_follow(isTRUE(value)), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  # 角度 B:自动批准 run_r 开关切换 → 委派给 addin(set_autorun → reset_clients)。
  if (is.function(on_toggle_auto_run)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_auto_run_enabled")]], {
      msg <- session$input[[paste0(input_id, "_auto_run_enabled")]]
      if (is.null(msg)) return()
      value <- if (is.list(msg)) msg$value else msg
      tryCatch(on_toggle_auto_run(isTRUE(value)), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  # Plan 45:Settings 偏好回调 —— 新会话默认模式 / 危险模式可见性。
  if (is.function(on_set_default_permission_mode)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_default_permission_mode")]], {
      msg <- session$input[[paste0(input_id, "_default_permission_mode")]]
      if (is.null(msg)) return()
      value <- if (is.list(msg)) msg$value else msg
      tryCatch(on_set_default_permission_mode(as.character(value)), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  if (is.function(on_set_mode_visibility)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_mode_visibility")]], {
      msg <- session$input[[paste0(input_id, "_mode_visibility")]]
      if (is.null(msg)) return()
      tryCatch(on_set_mode_visibility(list(
        showBypass = isTRUE(msg$showBypass), showYolo = isTRUE(msg$showYolo)
      )), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  if (is.function(on_set_composer_density)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_composer_density")]], {
      msg <- session$input[[paste0(input_id, "_composer_density")]]
      if (is.null(msg)) return()
      value <- if (is.list(msg)) msg$value else msg
      tryCatch(on_set_composer_density(as.character(value)), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  if (is.function(on_set_assistant_text_size)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_assistant_text_size")]], {
      msg <- session$input[[paste0(input_id, "_assistant_text_size")]]
      if (is.null(msg)) return()
      value <- .normalize_assistant_text_size(if (is.list(msg)) msg$value else msg)
      if (is.null(value)) return()
      tryCatch(on_set_assistant_text_size(value), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  if (is.function(on_toggle_run_r)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_run_r_enabled")]], {
      msg <- session$input[[paste0(input_id, "_run_r_enabled")]]
      if (is.null(msg)) return()
      value <- if (is.list(msg)) msg$value else msg
      tryCatch(on_toggle_run_r(isTRUE(value)), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  if (is.function(on_toggle_claude_edits_in_rstudio)) {
    shiny::observeEvent(
      session$input[[paste0(input_id, "_show_claude_edits_in_rstudio")]],
      {
        msg <- session$input[[paste0(input_id, "_show_claude_edits_in_rstudio")]]
        if (is.null(msg)) return()
        value <- if (is.list(msg)) msg$value else msg
        tryCatch(
          on_toggle_claude_edits_in_rstudio(isTRUE(value)),
          error = function(e) NULL
        )
      },
      ignoreNULL = TRUE,
      ignoreInit = TRUE
    )
  }
  if (is.function(workspace_search_provider)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_workspace_search")]], {
      msg <- session$input[[paste0(input_id, "_workspace_search")]]
      if (is.null(msg)) return()
      limit <- suppressWarnings(as.integer(msg$limit %||% 50L))
      if (is.na(limit)) limit <- 50L
      args <- list(
        query = as.character(msg$query %||% ""),
        kinds = as.character(msg$kinds %||% c("file", "folder")),
        limit = max(1L, min(100L, limit)),
        thread_id = msg$threadId,
        project = msg$project
      )
      search <- function() tryCatch(
        .call_compatible_callback(workspace_search_provider, args),
        error = function(e) list()
      )
      # 0.5.8.9042: results marked `indexing` (the file index is still being
      # built off the main loop) are sent at once and again, for the same
      # request, when the provider's `when_ready` callback fires.
      send_results <- function(items) {
        indexing <- isTRUE(attr(items, "indexing"))
        when_ready <- attr(items, "when_ready")
        items <- items %||% list()
        attributes(items) <- NULL
        payload <- list(requestId = msg$requestId, threadId = msg$threadId,
                        items = items %||% list())
        if (indexing) payload$indexing <- TRUE
        tryCatch(session$sendCustomMessage(paste0(input_id, ":workspace-results"), payload),
                 error = function(e) NULL)
        if (indexing && is.function(when_ready)) {
          tryCatch(when_ready(function() {
            if (isTRUE(tryCatch(session$isClosed(), error = function(e) FALSE))) return(invisible(NULL))
            again <- search()
            # Ask once more at most: a list still building is shown as it is.
            if (isTRUE(attr(again, "indexing"))) attr(again, "when_ready") <- NULL
            send_results(again)
          }), error = function(e) NULL)
        }
        invisible(NULL)
      }
      send_results(search())
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  invisible(NULL)
}

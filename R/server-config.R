# Widget `config` sent to the page by assistantUIServer() (renderAssistantUI()).
# Moved out of assistantUIServer() unchanged (0.5.9.9017). Arguments are the server's
# arguments and locals of the same name, already normalized where the server does it
# (`persistence`, `effective_concurrency`, ...). `usage_style` arrives as the
# server's lazy `match.arg(usage_style)` promise, so it is matched against the
# server's choices and only when usage is shown, as before. Message and input
# names are not built here (inst/protocol/manifest.json scans literals).

.assistantui_server_config <- function(show_thread_list, persistence, suggestions,
                                       commands, tools, action_items, code_theme,
                                       dark_mode, show_timestamps, on_feedback, modal,
                                       workspace_mode, effective_concurrency, theme,
                                       .ui_addons, strings, warming_label,
                                       welcome_message, assistant_avatar,
                                       .ui_capabilities, working_dir, native_picker,
                                       git_branch, projects, files_pane_follow,
                                       auto_run, default_permission_mode,
                                       mode_visibility, composer_density,
                                       assistant_text_size, run_r_enabled,
                                       show_claude_edits_in_rstudio, thread_max_width,
                                       show_usage, context_window, usage_style, latex,
                                       on_run_in_console, on_open_file, dir_references,
                                       on_reveal_file, file_preview_reader,
                                       document_preview, html_preview,
                                       project_tree_reader, on_delete_session,
                                       turn_files_checker, handler_task_output,
                                       diagnostics_active, diagnostics_config) {
  # dark_mode 归一化:TRUE/FALSE/"auto"
  if (is.logical(dark_mode)) dark_mode <- isTRUE(dark_mode)
  else if (!identical(dark_mode, "auto"))
    stop("`dark_mode` must be TRUE, FALSE, or \"auto\".")
  # OPT-018 (Plan 186): the built-in dark palette is incomplete (unreadable composer
  # and tool results), so dark is temporarily disabled: TRUE and "auto" render light.
  dark_mode <- .aui_resolve_dark_mode(dark_mode)

  config <- list(
    show_thread_list = show_thread_list,
    persistence      = persistence,
    suggestions      = suggestions,
    commands         = commands,
    tools            = tools,
    action_items     = action_items,
    code_theme       = code_theme,
    dark_mode        = dark_mode,
    show_timestamps  = show_timestamps,
    feedback_enabled = is.function(on_feedback),
    modal            = modal,
    workspace_mode   = isTRUE(workspace_mode),
    run_state_protocol = 1L,
    max_concurrent_runs = effective_concurrency
  )
  normalized_theme <- .normalize_theme(theme)
  if (!is.null(.ui_addons))       config$addons           <- .ui_addons
  config$a2ui <- list(
      transportVersion = 1L,
      protocolVersion = "v0.9",
      wireVersions = list("v0.9.1", "v0.9"),
      mimeType = "application/a2ui+json",
      supportedCatalogIds = list("urn:shinyassistantui:a2ui:catalog:v1"),
      acceptedCatalogIds = list(
        "urn:shinyassistantui:a2ui:catalog:v1",
        "https://a2ui.org/specification/v0_9_1/catalogs/basic/catalog.json",
        "https://a2ui.org/specification/v0_9/catalogs/basic/catalog.json"
      ),
      supportedComponents = as.list(c(
        "Text", "Image", "Icon", "Row", "Column", "List", "Card", "Divider",
        "Button", "TextField", "CheckBox", "ChoicePicker", "DateTimeInput", "Slider"
      )),
      supportedLocalFunctions = list("openUrl"),
      validationChecks = FALSE,
      sendDataModel = FALSE,
      schemaVersion = 1L,
      experimental = TRUE
    )
  if (!is.null(normalized_theme))  config$theme            <- normalized_theme
  if (!is.null(strings))          config$strings          <- strings
  if (!is.null(warming_label))    config$warming_label    <- as.character(warming_label)[[1L]]
  if (!is.null(welcome_message))  config$welcome_message  <- as.character(welcome_message)[[1L]]
  if (!is.null(assistant_avatar)) config$assistant_avatar <- assistant_avatar
  if (!is.null(.ui_capabilities)) config$ui_capabilities  <- .ui_capabilities
  # 工作目录选择器（addin）：初始目录 + 是否有原生目录选择弹窗（RStudio）。
  if (!is.null(working_dir)) {
    config$working_dir   <- as.character(working_dir)[[1L]]
    config$native_picker <- isTRUE(native_picker)
    if (!is.null(git_branch) && length(git_branch) &&
        !is.na(git_branch[[1L]]) && nzchar(as.character(git_branch[[1L]]))) {
      config$git_branch <- as.character(git_branch[[1L]])
    }
  }
  # 工作目录收藏夹初始列表（addin）。
  if (!is.null(projects)) config$projects <- as.list(as.character(projects))
  # Files 面板跟随开关初始态（addin/RStudio；NULL = 不显示该开关）。
  if (!is.null(files_pane_follow)) config$files_pane_follow <- isTRUE(files_pane_follow)
  # 角度 B:自动批准 run_r 开关(仅当能力存在,即 on_toggle_auto_run 提供时暴露)。
  if (!is.null(auto_run)) config$auto_run <- isTRUE(auto_run)
  # Settings 偏好(Plan 45):新会话默认权限模式 + 危险模式可见性(隐藏 Bypass/YOLO)。
  # 仅当 addin 提供对应回调时暴露(非 addin 用法 config 不含 → 前端行为不变)。
  if (!is.null(default_permission_mode))
    config$default_permission_mode <- as.character(default_permission_mode)[[1L]]
  if (!is.null(mode_visibility))
    config$mode_visibility <- list(
      showBypass = isTRUE(mode_visibility$showBypass %||% mode_visibility$show_bypass),
      showYolo   = isTRUE(mode_visibility$showYolo   %||% mode_visibility$show_yolo)
    )
  # Plan 45:输入框高度预设(comfortable/compact)。
  if (!is.null(composer_density))
    config$composer_density <- as.character(composer_density)[[1L]]
  # Plan 89: Small/Medium/Default assistant + tool typography. Keep legacy
  # `medium` as Default and normalize old `large` to Default.
  if (!is.null(assistant_text_size)) {
    normalized_text_size <- .normalize_assistant_text_size(assistant_text_size)
    if (is.null(normalized_text_size)) {
      stop(
        "`assistant_text_size` must be \"small\", \"compact\" (Medium), or \"medium\" (Default).",
        call. = FALSE
      )
    }
    config$assistant_text_size <- normalized_text_size
  }
  # Plan 45:run_r MCP 开关(仅当 run_r 可用,即 on_toggle_run_r 提供时暴露)。
  if (!is.null(run_r_enabled)) config$run_r_enabled <- isTRUE(run_r_enabled)
  # Addin-only RStudio marker preference. NULL means the host has no capability.
  if (!is.null(show_claude_edits_in_rstudio))
    config$show_claude_edits_in_rstudio <- isTRUE(show_claude_edits_in_rstudio)
  # 对话内容最大宽度(Plan 23)。NULL = 满宽(默认,像 CLI/VS Code);传 CSS 长度(如
  # "44rem"/"800px")= 居中限宽。前端缺省解析为 "none"(满宽)。
  if (!is.null(thread_max_width)) {
    config$thread_max_width <- as.character(thread_max_width)[[1L]]
  }
  # Token 用量显示(Plan 33,opt-in)。context_window 由调用方按模型给(Claude 200k 等)。
  if (isTRUE(show_usage) && !is.null(context_window)) {
    config$show_usage     <- TRUE
    config$context_window <- as.integer(context_window)[[1L]]
    config$usage_style    <- usage_style
  }
  # LaTeX 数学(Plan 34,opt-in)。开启后前端加载 KaTeX CSS(CDN)并启用 remark-math/rehype-katex。
  if (isTRUE(latex)) config$latex <- TRUE
  # R console 交互（addin/RStudio）：提供 on_run_in_console 时,前端在 R 代码块上显示"Run in Console"。
  if (is.function(on_run_in_console)) config$console_run <- TRUE
  if (is.function(on_open_file)) {
    config$file_open <- TRUE
    config$file_open_protocol <- 1L
    config$file_reference_protocol <- 1L
    # 0.5.8.9046: folder references, when the Files pane or the Project tab can show them.
    if (dir_references) config$dir_reference <- TRUE
  }
  # 0.5.8.9041: images in the Files preview offer "Show in Files pane" instead of an editor.
  if (is.function(on_reveal_file)) config$file_reveal <- TRUE
  # 0.5.8.9003: the Files tab of the inspector reads file content through this reader.
  if (is.function(file_preview_reader)) config$file_preview_protocol <- .file_preview_config(file_preview_reader)
  # 0.5.8.9050: the eye on a folder reference lists the folder in the Files tab
  # (op = "list" on the file-preview channel, `.dir_list_read()`).
  dir_listing <- isTRUE(config$dir_reference) && is.function(file_preview_reader)
  if (dir_listing) config$dir_list_protocol <- 1L
  # 0.5.9.9014: RTF / DOCX / DOC / PDF views in the Files tab (op = "document").
  documents_on <- document_preview && is.function(file_preview_reader)
  if (documents_on) {
    pdfjs <- .document_pdfjs_config()
    config$document_preview <- c(list(protocol = 1L), if (!is.null(pdfjs)) list(pdfjs = pdfjs))
  }
  # 0.5.9.9016: HTML files are served from their folder (R/html-preview.R).
  if (html_preview && is.function(file_preview_reader)) config$html_preview <- list(protocol = 1L)
  # 0.5.8.9011: the Project tab lists project folders; it previews through the Files tab.
  config$project_tree_protocol <- .project_tree_config(project_tree_reader, file_preview_reader)
  # 0.5.8.9042: the page waits for `<id>:delete-session-result` before removing
  # a deleted conversation (the delete may take seconds off the main loop).
  if (is.function(on_delete_session)) config$delete_session_protocol <- 1L
  # 0.5.8.9020: files changed by commands (Bash) in a turn, checked with git once.
  config$turn_files_protocol <- .turn_files_config(turn_files_checker)
  if (is.function(handler_task_output)) config$task_output_protocol <- 1L
  if (diagnostics_active) {
    config$diagnostics <- list(
      version = 2L,
      enabled = TRUE,
      schema = 1L,
      batchMax = diagnostics_config$frontend_batch_max,
      queueMax = diagnostics_config$frontend_queue_max,
      batchMaxBytes = diagnostics_config$frontend_batch_max_bytes,
      eventMaxBytes = diagnostics_config$event_max_bytes
    )
  }
  config
}

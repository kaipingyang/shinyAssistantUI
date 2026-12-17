# RStudio addin — Claude Code chat inside RStudio
# 在 RStudio(Viewer/对话框)里启动 shinyAssistantUI + ClaudeAgentSDK 聊天,以当前项目为根
# (cwd),让 Claude 的 Read/Edit/Bash 工具直接作用于用户的项目文件。上下文(当前文件/选区)
# 经 ClaudeAgentSDK::SystemPromptPreset(append=) 追加到 Claude Code 预设提示词(不覆盖)。
#
# 本文件仅保留 orchestrator（claude_addin / .claude_chat_app / .addin_project / gadget runner）。
# IDE 上下文见 addin-context.R；workspace 搜索见 addin-workspace.R；UI/动作项见 addin-ui.R。
# `%||%` 已是包内函数(见 handlers.R),此处直接复用。

# ── addin 持久化存储：统一放 ~/.claude_addin/ 目录（原来散落 $HOME 根） ──────────
.claude_addin_dir <- function(home = Sys.getenv("HOME", unset = "~")) {
  file.path(home, ".claude_addin")
}
.claude_addin_path <- function(name, home = Sys.getenv("HOME", unset = "~")) {
  file.path(.claude_addin_dir(home), name)
}
# 把 RStudio Files 面板导航到某目录（纯前端 rstudioapi 调用，gadget 占用 console 也生效）。
# rstudioapi 不可用/无该函数/非目录时安全无操作。抽出以便复用（切目录 + 开启同步时）与测试。
# 0.5.8.9050: `activate = TRUE` (an explicit "Show in Files pane") also brings the
# Files pane to the front ("activateFiles", View > Show Files). filesPaneNavigate()
# only changes the folder: in a real RStudio the Files tab stays behind the Viewer
# tab that shows the addin (both sit in the same pane by default), so the click
# looked like it did nothing. Following the working folder never activates.
.addin_files_pane_navigate <- function(path, activate = FALSE) {
  if (!is.character(path) || length(path) != 1L || is.na(path) || !nzchar(path) ||
      !dir.exists(path)) return(invisible(FALSE))
  ok <- requireNamespace("rstudioapi", quietly = TRUE) &&
    isTRUE(tryCatch(rstudioapi::isAvailable(child_ok = TRUE), error = function(e) FALSE)) &&
    ("filesPaneNavigate" %in% getNamespaceExports("rstudioapi"))
  if (!ok) return(invisible(FALSE))
  moved <- tryCatch({ rstudioapi::filesPaneNavigate(path); TRUE },
                    error = function(e) FALSE)
  if (moved && isTRUE(activate)) {
    tryCatch(rstudioapi::executeCommand("activateFiles", quiet = TRUE), error = function(e) NULL)
  }
  moved
}

# Run an RStudio dialog (folder/file picker) from the background Job and wait for
# the user. rstudioapi's job-to-IDE call gives up after `rstudioapi.remote.timeout`
# (10 s by default); a slower pick then failed silently and its answer, written
# later, was read by the *next* call, so switching folders needed a second click.
# Wait as long as a person may take, and drop a stale answer left by an earlier
# timed-out call. Returns the single non-empty string chosen, or NULL.
.addin_rstudio_dialog <- function(select, timeout = 600) {
  stale <- Sys.getenv("RSTUDIOAPI_IPC_RESPONSE_FILE", unset = "")
  if (nzchar(stale) && file.exists(stale)) unlink(stale)
  old <- options(rstudioapi.remote.timeout = timeout)
  on.exit(options(old), add = TRUE)
  picked <- tryCatch(select(), error = function(e) NULL)
  if (is.character(picked) && length(picked) == 1L && !is.na(picked) && nzchar(picked)) picked else NULL
}

.addin_select_directory <- function(path = NULL,
                                    select = function() rstudioapi::selectDirectory(
                                      caption = "Select working directory", path = path),
                                    timeout = 600) {
  .addin_rstudio_dialog(select, timeout = timeout)
}

# 0.5.8.9041: "Show in Files pane" for a file (images, which the editor refuses):
# the Files pane goes to the file's folder. rstudioapi 0.19 has no call that selects
# a file there (filesPaneNavigate() on a file also goes to its folder).
.addin_reveal_file <- function(path, project = NULL, workspace_index_peek = NULL,
                               navigate = function(dir) .addin_files_pane_navigate(dir, activate = TRUE)) {
  # 0.5.8.9046: a folder reference outside the project shows the folder itself.
  folder <- .addin_resolve_dir_path(path, project)
  if (!is.null(folder)) return(invisible(isTRUE(navigate(folder))))
  resolved <- .addin_resolve_file_path(path, project, workspace_index_peek)
  if (is.null(resolved) || !isTRUE(file_test("-f", resolved))) return(invisible(FALSE))
  invisible(isTRUE(navigate(dirname(resolved))))
}

# 延迟一拍再导航 Files 面板：修复"selectDirectory 模态返回后紧跟 filesPaneNavigate 被吞"
# (background job 里两个子进程 rstudioapi 调用相邻时,第二个不被主会话处理)。用 later 在
# 下一个事件循环 tick 执行,让模态的 RPC 上下文完全退出;收藏/手输路径(无模态)也照常工作。
.addin_files_pane_navigate_soon <- function(path, delay = 0.1) {
  if (requireNamespace("later", quietly = TRUE)) {
    force(path)
    later::later(function() .addin_files_pane_navigate(path), delay)
    invisible(TRUE)
  } else {
    .addin_files_pane_navigate(path)
  }
}

# 在用户的活 R 会话执行代码(代码块"Run in Console")。child_ok 环境 + sendToConsole 可用才执行;
# 从 background job 已验证可用。返回 TRUE/FALSE。
.addin_send_to_console <- function(code) {
  if (is.null(code) || !nzchar(code)) return(invisible(FALSE))
  ok <- requireNamespace("rstudioapi", quietly = TRUE) &&
    isTRUE(tryCatch(rstudioapi::isAvailable(child_ok = TRUE), error = function(e) FALSE)) &&
    ("sendToConsole" %in% getNamespaceExports("rstudioapi"))
  if (!ok) return(invisible(FALSE))
  tryCatch({ rstudioapi::sendToConsole(code, execute = TRUE); TRUE },
           error = function(e) FALSE)
}
# 一次性迁移：把旧的 ~/.claude_addin_*.rds 搬进 ~/.claude_addin/<name>.rds。
# 新文件已存在则不覆盖（保护当前数据）。启动时调用一次。
.migrate_addin_storage <- function(home = Sys.getenv("HOME", unset = "~")) {
  dir <- .claude_addin_dir(home)
  if (!dir.exists(dir)) dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  moves <- list(
    c(".claude_addin_session_map.rds",     "session_map.rds"),
    c(".claude_addin_archived.rds",        "archived.rds"),
    c(".claude_addin_workspace_cache.rds", "workspace_cache.rds"),
    c(".claude_addin_recent_dirs.rds",     "recent_dirs.rds"),
    c(".claude_addin_projects.rds",        "projects.rds")
  )
  for (m in moves) {
    old <- file.path(home, m[[1]]); new <- file.path(dir, m[[2]])
    if (file.exists(old) && !file.exists(new)) {
      ok <- isTRUE(tryCatch(file.rename(old, new), error = function(e) FALSE))
      if (!ok) tryCatch({ file.copy(old, new, overwrite = FALSE); file.remove(old) },
                        error = function(e) NULL)
    }
  }
  invisible(dir)
}

# 当前项目根:RStudio 项目 → 否则 getwd()。无 rstudioapi 时安全回落。
.addin_project <- function() {
  proj <- NULL
  if (requireNamespace("rstudioapi", quietly = TRUE) &&
      isTRUE(tryCatch(rstudioapi::isAvailable(child_ok = TRUE), error = function(e) FALSE))) {
    proj <- tryCatch(rstudioapi::getActiveProject(), error = function(e) NULL)
  }
  if (is.null(proj) || !nzchar(proj)) getwd() else proj
}

#' Build the Claude Code chat app (internal, RStudio-free so it is unit/browser testable)
#'
#' @param project Project root used as Claude's working directory.
#' @param ctx Deprecated startup context retained for internal compatibility.
#'   Live context is sampled by `ide_context_provider` for each new submission.
#' @param options Optional [ClaudeAgentSDK::ClaudeAgentOptions]; a project-rooted default with
#'   the context appended to the Claude Code preset system prompt is built when `NULL`.
#' @param permission_mode Claude permission mode: `"default"` (approval cards),
#'   `"plan"` (read-only planning), `"acceptEdits"` (auto-approve file edits,
#'   prompt shell), or `"bypassPermissions"` (no prompts). Ignored when
#'   `options` is supplied.
#' @param prewarm Passed to [assistantUIServer()] (default `TRUE`).
#'   Set `FALSE` to defer the Claude CLI connection until the first message.
#' @return A [shiny::shinyApp] object.
#' @keywords internal
#' @noRd
.claude_once_handler_cleanup <- function(handler) {
  cleaned <- FALSE
  function() {
    if (cleaned) return(invisible(FALSE))
    cleaned <<- TRUE
    adapter <- .addin_as_adapter(handler)
    if (adapter_supports(adapter, "cleanup")) {
      .run_handler_cleanup(function() .addin_adapter_call(adapter, "cleanup"))
    } else if (!identical(adapter$id, "claude") && adapter_supports(adapter, "teardown")) {
      # Kiro (spec 3.1): no `cleanup`; `teardown` closes every ACP process.
      .run_handler_cleanup(function() .addin_adapter_call(adapter, "teardown"))
    }
    invisible(TRUE)
  }
}

# Apply only the current-process effects that historically accompanied addin
# setting callbacks. Durable state and frontend canonical state are updated by
# the CAS coordinator; diagnostics deliberately remains restart-bound.
.apply_addin_setting_side_effect <- function(
    field, value, handler = NULL, copilot_plugins = list(),
    run_r_available = TRUE, adapter = NULL, diagnostics_service = NULL) {
  normalized <- .addin_setting_value(field, value, invalid_default = FALSE)
  if (is.null(normalized)) return(FALSE)
  invoke <- function(callback, ...) {
    if (!is.function(callback)) return(invisible(FALSE))
    tryCatch({ callback(...); TRUE }, error = function(error) FALSE)
  }
  plugins <- if (is.environment(copilot_plugins)) {
    mget(ls(copilot_plugins, all.names = TRUE), envir = copilot_plugins,
         inherits = FALSE)
  } else if (is.list(copilot_plugins)) {
    copilot_plugins
  } else {
    list()
  }
  if (identical(field, "autoStartCopilotApi")) {
    for (plugin in plugins) {
      setter <- if (is.list(plugin)) plugin$set_auto_start else NULL
      invoke(setter, isTRUE(normalized))
    }
  } else if (identical(field, "defaultPermissionMode")) {
    .addin_adapter_call(adapter %||% .addin_as_adapter(handler),
                        "set_permission_mode", normalized,
                        diagnostics_service = diagnostics_service)
  } else if (identical(field, "runREnabled") && isTRUE(run_r_available)) {
    .addin_adapter_call(adapter %||% .addin_as_adapter(handler),
                        "set_run_r_enabled", isTRUE(normalized),
                        diagnostics_service = diagnostics_service)
  }
  TRUE
}

.addin_diagnostics_launch_config <- function(
    launch_values, diagnostics_service = NULL,
    captured_diagnostics = list(), launch_kind = c("job", "foreground")) {
  launch_kind <- match.arg(launch_kind)
  launch_enabled <- is.list(launch_values) &&
    is.list(launch_values$diagnostics) &&
    isTRUE(launch_values$diagnostics$enabled)
  service_snapshot <- if (is.list(diagnostics_service) &&
      is.function(diagnostics_service$snapshot)) {
    tryCatch(diagnostics_service$snapshot(), error = function(error) NULL)
  } else {
    NULL
  }
  service_state <- if (is.list(service_snapshot) &&
      is.character(service_snapshot$state) && length(service_snapshot$state) == 1L) {
    service_snapshot$state[[1L]]
  } else {
    "failed"
  }
  # 0.5.8.9039: a started writer that later stopped is "failed", one waiting for
  # the retention lock is "busy"; `writerReason` says why (category).
  scalar <- function(x) if (is.character(x) && length(x) == 1L && !is.na(x) && nzchar(x)) x else NULL
  writer_reason <- NULL
  writer_startup <- if (!launch_enabled) {
    "off"
  } else if (identical(service_state, "started")) {
    stopped <- scalar(service_snapshot$disabled_category) %||%
      (if (isFALSE(service_snapshot$enabled)) scalar(service_snapshot$category) %||% "closed")
    if (!is.null(stopped)) {
      writer_reason <- stopped; "failed"
    } else if (identical(service_snapshot$category, "busy")) {
      writer_reason <- "busy"; "busy"
    } else "started"
  } else if (identical(service_state, "pending")) {
    "pending"
  } else {
    writer_reason <- scalar(service_snapshot$start_category) %||% "start_failed"
    "failed"
  }
  environment_override <- if (identical(captured_diagnostics$source, "env")) {
    if (isTRUE(captured_diagnostics$value)) "on" else "off"
  } else {
    "none"
  }
  out <- list(
    version = 2L,
    launchEnabled = launch_enabled,
    environmentOverride = environment_override,
    launchKind = launch_kind,
    writerStartup = writer_startup
  )
  if (!is.null(writer_reason)) out$writerReason <- writer_reason
  out
}

.claude_chat_app <- function(project, ctx = NULL, options = NULL,
                              permission_mode = "default", prewarm = TRUE,
                              models = NULL, console_url = NULL,
                              workspace = FALSE, workspace_projects = NULL,
                              lifecycle_nonce = NULL, lifecycle_mode = NULL,
                              memory_guard_config = NULL,
                              memory_sampler = NULL,
                              diagnostics = NULL,
                              launch_contract = NULL,
                              backend = "claude",
                              viewer_pane = NULL,
                              viewer_restore_request = NULL,
                              package_watch = NULL) {
  # OPT-024: `viewer_pane` = the page is shown in the RStudio Viewer pane. NULL (the
  # Background Job app, always opened with rstudioapi::viewer()) means "when RStudio
  # is available"; the foreground gadget passes viewer == "pane".
  # Spec addin-backend-decoupling 3.1: the same shell serves Claude (default,
  # unchanged) and Kiro. Claude-only construction stays in the Claude branch.
  backend <- match.arg(backend, c("claude", "kiro"))
  is_claude <- identical(backend, "claude")
  # LOCAL-011: read once per app (find.package + DESCRIPTION), not per page.
  version_info <- tryCatch(.aui_addin_version_info(backend, workspace),
                           error = function(e) list(package = "unknown", mode = "", library = "other library"))
  if (is_claude && !requireNamespace("ClaudeAgentSDK", quietly = TRUE))
    stop("The Claude Code addin needs the 'ClaudeAgentSDK' package. Install it first.",
         call. = FALSE)
  kiro_cli_service <- NULL
  if (!is_claude) {
    # Kiro process options (command / args / env); `mcp_servers` (shell format)
    # are user servers merged with the shell's run_r / ui servers below.
    options <- if (is.list(options)) options else list()
    kiro_command <- .kiro_addin_command(options)
    kiro_cli_available <- function() .kiro_cli_available(kiro_command)
    if (!isTRUE(kiro_cli_available())) message(.kiro_cli_missing_message(kiro_command))
    # OPT-022: the default launch needs a v3-engine kiro-cli (probe cached by
    # path + mtime); custom `options$args` mean the caller owns the ACP launch.
    app_env <- environment()
    kiro_cli_service <- if (is.null(options$args)) {
      .new_kiro_cli_service(
        command = kiro_command,
        # After a successful upgrade: stop the old Kiro processes (new ones
        # start with the new CLI; each browser session prewarms its project).
        on_upgraded = function() {
          current <- get0("adapter", envir = app_env, inherits = FALSE)
          if (is.list(current) && is.function(current$teardown)) current$teardown()
        }
      )
    } else NULL
    kiro_cli_gate <- function() if (is.null(kiro_cli_service)) NULL else kiro_cli_service$gate()
    gate_text <- kiro_cli_gate()
    if (!is.null(gate_text)) message(gate_text)
  } else if (is.null(options)) {
    options <- ClaudeAgentSDK::ClaudeAgentOptions(
      cwd                         = project,
      system_prompt               = ClaudeAgentSDK::SystemPromptPreset(
        append = .addin_context_text(NULL, project)),
      permission_mode             = permission_mode,
      permission_prompt_tool_name = "stdio",
      include_partial_messages    = TRUE
    )
  }
  # Plan 176: reconcile old-file drift (cheap stats) and pin this process to the
  # layout it starts with; background migration starts in onStart, never here.
  .aui_storage_startup(pin = TRUE)
  if (!.aui_layout_complete()) .migrate_addin_storage()
  # Plan 45/46:持久化 UI 偏好 —— 合并到 ~/.claude_addin/addin_settings.json(JSON,可手改)。
  # 首次运行若发现旧的 *_.rds 偏好,一次性迁移进 json 并删除旧文件(老用户无感)。
  .migrate_addin_settings()
  settings_document <- .read_addin_settings_document()
  settings_state <- new.env(parent = emptyenv())
  settings_state$v <- settings_document$settings
  settings_state$revisions <- settings_document$revisions
  if (is.null(settings_state$revisions)) {
    settings_state$revisions <- setNames(
      as.list(rep(0, length(.addin_settings_fields()))), .addin_settings_fields()
    )
  }
  if (is.null(launch_contract)) {
    launch_contract <- .capture_addin_launch_contract(
      settings_state$v, settings_state$revisions
    )
  }
  launch_values <- .resolve_addin_launch_contract(
    launch_contract,
    diagnostics_override = if (is.null(diagnostics)) NULL else {
      isTRUE(diagnostics) || (is.list(diagnostics) && isTRUE(diagnostics$enabled))
    }
  )
  diagnostics_config <- if (!is.null(diagnostics)) diagnostics else launch_values$diagnostics
  # 0.5.8.9039: the Job's lifecycle log (next to the Viewer request file); NULL
  # outside a Background Job.
  lifecycle_log <- if (is.character(viewer_restore_request) && length(viewer_restore_request) == 1L &&
                       !is.na(viewer_restore_request) && nzchar(viewer_restore_request))
    sub("\\.viewer-request$", "", viewer_restore_request) else NULL
  diagnostics_service <- if (isTRUE(diagnostics_config) ||
      (is.list(diagnostics_config) && isTRUE(diagnostics_config$enabled))) {
    tryCatch(.new_diagnostics_service(
      diagnostics_config,
      on_event = function(event, category) .diagnostics_lifecycle_note(lifecycle_log, event, category)
    ), error = function(error) NULL)
  } else NULL
  # Plan 201: one restorer per Job app (process), shared by all of its pages.
  # `viewer_restore_request`: the Job's request file (see .viewer_restore_request_path);
  # the main session's watcher shows the page again.
  viewer_restore <- if (is.character(viewer_restore_request) && length(viewer_restore_request) == 1L &&
                        !is.na(viewer_restore_request) && nzchar(viewer_restore_request)) {
    grace <- .viewer_restore_grace_secs()
    # 0.5.8.9002: each ask, the page coming back and why the asks stopped go to the
    # Job's lifecycle log (the request file sits next to it).
    .new_viewer_restore(
      reopen = function(left_at) .viewer_restore_request(viewer_restore_request, left_at = left_at),
      emit = if (!is.null(diagnostics_service)) diagnostics_service$emit else NULL,
      grace = grace,
      allow = function() .aui_package_watch_allows_restore(package_watch),
      retry_max = .viewer_restore_retry_max_secs(),
      skipped = function() .viewer_restore_read_skip(viewer_restore_request),
      # 0.5.8.9039: same heartbeat as the network watch below (0 = off).
      heartbeat_secs = .network_heartbeat_secs(),
      log_event = function(event, ...) .claude_bg_log_event(lifecycle_log, event, ...)
    )
  } else NULL
  # Plan 212: heartbeat + network events around a blank Viewer (Job only, like the restorer).
  # 0.5.8.9039: storage key fixed per addin mode and user (see .network_watch_key()).
  network_watch <- if (!is.null(viewer_restore))
    .new_network_watch(mode = paste(backend, if (isTRUE(workspace)) "workspace" else "chat", sep = "-"))
  else NULL
  # Plan 210: package-change events go to diagnostics too.
  if (!is.null(package_watch) && is.function(package_watch$set_emit) && !is.null(diagnostics_service))
    package_watch$set_emit(diagnostics_service$emit)
  export_capability <- .diagnostics_export_capability()
  export_root <- .normalize_diagnostics_config(
    if (isTRUE(diagnostics_config)) list(enabled = TRUE) else diagnostics_config %||% list(enabled = TRUE),
    sample_uniform = function() 0
  )$directory %||% .diagnostics_default_dir()
  support_bundle_controller <- if (isTRUE(export_capability$available))
    .new_support_bundle_controller(export_root) else NULL
  handler <- NULL
  adapter <- NULL
  run_r_server <- NULL
  copilot_plugins <- new.env(hash = TRUE, parent = emptyenv())
  copilot_plugin_serial <- 0L
  apply_confirmed_setting <- function(field, value) {
    .apply_addin_setting_side_effect(
      field, value, handler = handler, copilot_plugins = copilot_plugins,
      run_r_available = !is.null(run_r_server), adapter = adapter,
      diagnostics_service = diagnostics_service
    )
  }
  settings_coordinator <- .new_addin_settings_coordinator(
    document = settings_document,
    transact = function(field, expected_revision, value) {
      tx <- .transact_addin_setting(field, expected_revision, value)
      if (isTRUE(tx$ok)) {
        settings_state$v <- tx$settings
        settings_state$revisions <- .read_addin_settings_document()$revisions
      }
      tx
    },
    on_confirmed = function(field, value, transaction) {
      apply_confirmed_setting(field, value)
    }
  )
  if (is_claude) {
    options$permission_mode <- settings_state$v$defaultPermissionMode  # handler initial + new-thread default
  }
  # session_map stored in user home to survive project switches
  # (claude/ in the new layout; tool_decisions/tool_metadata follow its directory)
  session_map_path <- .aui_storage_path("session_map")
  # 归档软隐藏存储（per-project，存于 home 以跨会话保留）
  # Plan 176: per backend in the new layout (claude/ or kiro/archived.rds).
  archived_path <- .aui_storage_path("archived", backend = backend)
  # Ordinary Chat keeps its historical single mutable cwd. Workspace uses a
  # thread-bound router so changing the selected project cannot reroute existing
  # or queued conversations.
  projects_path <- .aui_storage_path("projects")
  dir_state <- new.env(parent = emptyenv())
  dir_state$cwd <- project
  workspace_router <- if (isTRUE(workspace)) {
    .new_workspace_project_router(
      c(workspace_projects, .read_saved_projects(projects_path)),
      initial = project
    )
  } else {
    NULL
  }
  cur_dir <- if (isTRUE(workspace)) workspace_router$current else function() dir_state$cwd
  project_for <- function(thread_id = NULL, project = NULL) {
    if (isTRUE(workspace)) {
      workspace_router$project_for(thread_id, project)
    } else {
      cur_dir()
    }
  }
  # Files 面板跟随偏好（持久化，默认 TRUE）：切目录时是否同步 RStudio Files 面板。
  follow_pref <- new.env(parent = emptyenv())
  follow_pref$on <- {
    p <- .aui_storage_path("follow_files")
    v <- if (file.exists(p)) tryCatch(readRDS(p), error = function(e) TRUE) else TRUE
    if (is.logical(v) && length(v) == 1L && !is.na(v)) v else TRUE
  }
  # 角度 B(Plan 22):bg 模式下(console_url 存在且 SDK 支持进程内 MCP)把 run_r
  # 工具注入 options$mcp_servers,让 Claude 能在你的活 .GlobalEnv 执行 R(经角度 A
  # env-server,可见)。gadget 模式无 console_url → run_r_server 为 NULL,不注册。
  run_r_server <- if (!is.null(console_url)) .addin_run_r_server(console_url) else NULL
  # Spec addin-backend-decoupling 1.4: shell MCP servers (run_r, ui) are converted
  # by the backend. The handler (and so the adapter) does not exist yet because it
  # captures these options, so the handler-independent Claude part is used here.
  # Kiro keeps the shell format here; its adapter converts per thread (ACP).
  backend_static <- if (is_claude) .claude_backend_static() else
    list(id = "kiro", mcp_config = function(servers) servers)
  # Plan 163: run_r output is reviewed in the browser before it reaches Claude.
  # The URL is always passed: if the endpoint cannot start, requests fail and the
  # subprocess declines to share the output (fail closed).
  run_r_review_service <- NULL
  run_r_review_server <- NULL
  if (!is.null(run_r_server)) {
    run_r_review_service <- .new_run_r_review_service(
      enabled = function() .read_run_r_output_review_enabled()
    )
    review_url <- paste0("ipc://", tempfile("claude-addin-review-", fileext = ".sock"))
    run_r_review_server <- .start_run_r_review_server(review_url, run_r_review_service)
    run_r_server <- .addin_run_r_review_env(run_r_server, review_url)
  }
  run_r_review_bindings <- new.env(parent = emptyenv())
  if (!is.null(run_r_server)) {
    options$mcp_servers <- .addin_merge_mcp_servers(
      options$mcp_servers, list(r_session = run_r_server), backend_static$mcp_config
    )
  }
  # Plan 166: AskUserForm — Claude-callable form rendered as an A2UI surface.
  ask_form_emitters <- .new_ask_form_emitters()
  ask_form_service <- NULL
  ask_form_endpoint <- NULL
  form_url <- paste0("ipc://", tempfile("claude-addin-form-", fileext = ".sock"))
  ask_form_config <- .addin_ask_form_server(form_url)
  if (!is.null(ask_form_config) && "ui" %in% names(options$mcp_servers)) {
    # Never replace a user-configured server named "ui"; the form tool stays off.
    message("[shinyAssistantUI] An MCP server named 'ui' is already configured; AskUserForm is disabled.")
    ask_form_config <- NULL
  }
  if (!is.null(ask_form_config)) {
    ask_form_service <- .new_ask_form_service(ask_form_emitters)
    ask_form_endpoint <- .start_run_r_review_server(form_url, ask_form_service)
    if (is.null(ask_form_endpoint)) {
      ask_form_service <- NULL
    } else {
      options$mcp_servers <- .addin_merge_mcp_servers(
        options$mcp_servers, list(ui = ask_form_config), backend_static$mcp_config
      )
      # Kiro approves MCP tools through ACP permission requests instead.
      if (is_claude) options$allowed_tools <- .addin_form_allowed_tools(options$allowed_tools)
    }
  }
  # Plan 167: prefer UI cards whenever Claude needs the user's input.
  # (Claude only: ACP `session/new` has no system-prompt field.)
  if (is_claude) {
    options$system_prompt <- .addin_append_system_prompt(
      options$system_prompt, .addin_ui_first_guidance(form_available = !is.null(ask_form_service))
    )
  }
  effective_memory_guard_config <- .normalize_memory_guard_config(
    memory_guard_config %||% list(enabled = FALSE)
  )
  memory_monitor_plugin <- if (isTRUE(effective_memory_guard_config$enabled)) {
    .new_memory_monitor_addin_plugin(effective_memory_guard_config)
  } else {
    NULL
  }
  # Model backend: "kiro" (claude-kiro's local kiro.rs proxy, default) or
  # "copilot" (copilot-api). The Kiro overlay path is known once the session's
  # backend service has run `claude-kiro --ensure-proxy`.
  backend_rt <- new.env(parent = emptyenv())
  backend_rt$value <- .read_addin_backend()
  backend_rt$overlay <- NULL
  claude_kiro_plugins <- new.env(parent = emptyenv())
  backend_provider <- function(thread_id) {
    if (!identical(backend_rt$value, "kiro")) return(NULL)
    if (is.null(backend_rt$overlay)) {
      stop("The Kiro proxy is not ready yet. Wait for it to start, or click Retry.", call. = FALSE)
    }
    .claude_kiro_backend(backend_rt$overlay)
  }
  if (is_claude) {
  handler <- .call_compatible_callback(make_claude_handler, list(
    options          = options,
    backend_provider = backend_provider,
    cwd_provider     = if (isTRUE(workspace)) project_for else cur_dir,
    models           = models,
    session_map_path = session_map_path,
    memory_guard_config = effective_memory_guard_config,
    memory_sampler = memory_sampler,
    on_memory_observation = if (is.null(memory_monitor_plugin)) {
      NULL
    } else {
      memory_monitor_plugin$observe
    }
  ))
  # Spec addin-backend-decoupling 1.3: the shell reaches backend controls only
  # through the adapter; member failures are recorded, then degrade as before.
  adapter <- claude_adapter(handler, session_map_path = session_map_path,
                            archived_path = archived_path)
  } else {
    # Kiro: one ACP process per project, created by the adapter on first use.
    # Shell MCP servers (run_r, ui) are filtered per thread at session creation
    # (run_r toggle applies to new sessions) and converted to ACP by the adapter.
    shell_mcp_servers <- options$mcp_servers
    kiro_options <- options
    kiro_options$mcp_servers <- function(thread_id) {
      .filter_run_r_mcp(shell_mcp_servers, isTRUE(settings_state$v$runREnabled), thread_id)
    }
    # Plan 176: an explicit ask/trust_all wins; otherwise the persisted mode.
    kiro_options$permission_mode <- .kiro_resolve_permission_mode(permission_mode)
    adapter <- kiro_adapter(options = kiro_options)
    handler <- .kiro_shell_handler(
      adapter, project_for,
      cli_available = kiro_cli_available, command = kiro_command,
      permission_mode = kiro_options$permission_mode,
      cli_gate = kiro_cli_gate,
      # Plan 189: "not logged in" -> the "Set Kiro API key" notice.
      on_auth_error = function() {
        if (!is.null(kiro_cli_service)) kiro_cli_service$report_auth()
      }
    )
    # Plan 176: the composer switch persists to kiro/settings.json.
    handler <- .kiro_persist_permission_mode(handler)
  }
  backend_call <- function(member, ...) {
    .addin_adapter_call(adapter, member, ...,
                        diagnostics_service = diagnostics_service)
  }
  # 应用持久化的 run_r 开关(仅当 run_r 可用;首次连接前设置,reset_clients 无 client 时无副作用)。
  if (!is.null(run_r_server))
    backend_call("set_run_r_enabled", settings_state$v$runREnabled)
  skills <- backend_call("commands", cur_dir(), default = list())
  if (isTRUE(workspace)) {
    workspace_searchers <- new.env(parent = emptyenv())
    searcher_for <- function(project) {
      project <- .canonical_workspace_project(project)
      if (is.null(project)) return(NULL)
      searcher <- get0(project, envir = workspace_searchers, inherits = FALSE)
      if (is.null(searcher)) {
        searcher <- .make_addin_workspace_search_provider(project)
        assign(project, searcher, envir = workspace_searchers)
      }
      searcher
    }
    workspace_search <- function(query = "", kinds = c("file", "folder"),
                                 limit = 50L, thread_id = NULL, project = NULL) {
      target <- project_for(thread_id, project)
      searcher <- searcher_for(target)
      if (is.null(searcher)) return(list())
      searcher(query = query, kinds = kinds, limit = limit)
    }
    workspace_index_peek <- function(project) {
      searcher <- searcher_for(project)
      if (is.null(searcher)) return(NULL)
      peek <- attr(searcher, "peek_index")
      if (is.function(peek)) peek() else NULL
    }
  } else {
    workspace_search <- .make_addin_workspace_search_provider(cur_dir)
    workspace_index_peek <- attr(workspace_search, "peek_index")
  }

  # Inert per-generation markers let the main R session distinguish this exact
  # Shiny app from an unrelated process or an old app that reused the same port.
  ui_head <- NULL
  if (is.character(lifecycle_nonce) && length(lifecycle_nonce) == 1L &&
      !is.na(lifecycle_nonce) && nzchar(lifecycle_nonce) &&
      is.character(lifecycle_mode) && length(lifecycle_mode) == 1L &&
      lifecycle_mode %in% c("chat", "workspace")) {
    ui_head <- shiny::tags$head(
      shiny::tags$meta(name = "shinyassistant-bg-nonce", content = lifecycle_nonce),
      shiny::tags$meta(name = "shinyassistant-bg-mode", content = lifecycle_mode)
    )
  }
  # LOCAL-010: built per request, so a page the Viewer restore brings back says
  # "Restoring your conversation…" on its boot screen from the first paint.
  ui <- .addin_page_ui(viewer_restore, head = ui_head)
  server <- function(input, output, session) {
    # Plan 166: forms shown by runs of this browser session belong to it.
    ask_form_owner <- paste0("session-", .diagnostics_hex_token())
    if (!is.null(ask_form_service)) {
      .bind_ask_form(ask_form_service, session, "chat_input", ask_form_owner)
    }
    # runGadget(stopOnCancel = TRUE) implements cancellation by deliberately
    # raising "User cancel". Shiny invokes options(shiny.error) before an outer
    # tryCatch can catch that error, which opens RStudio's debugger. Handle the
    # same input as a normal stopApp return instead.
    shiny::observeEvent(input$cancel, {
      .stop_claude_gadget_normally()
    }, ignoreInit = TRUE)

    # 启动时把 Files 面板同步到初始工作目录(受开关控制;延迟以确保会话就绪 + 避开 RPC 竞争)。
    if (isTRUE(follow_pref$on)) .addin_files_pane_navigate_soon(cur_dir(), delay = 0.8)

    # 工作目录选择器：RStudio 有原生目录弹窗；apply_working_dir 由下方定义（惰性引用 ctrl/push_sessions）。
    native_picker <- requireNamespace("rstudioapi", quietly = TRUE) &&
      isTRUE(tryCatch(rstudioapi::isAvailable(child_ok = TRUE), error = function(e) FALSE))
    on_pick_wd <- function() {
      if (!native_picker) return(invisible(NULL))
      d <- .addin_select_directory(path = cur_dir())
      if (!is.null(d)) apply_working_dir(d)
    }
    on_set_wd <- function(path) apply_working_dir(path)

    # 收藏夹（持久化 home）。保存当前目录 / 删除，改后回推列表。apply/ctrl 惰性引用。
    on_save_project <- function() {
      saved <- .add_saved_project(projects_path, cur_dir())
      # Workspace membership is session-local; Favorites are explicit and
      # persisted. Saving may ensure registry membership, but only `saved` is UI.
      if (isTRUE(workspace)) workspace_router$add(cur_dir())
      ctrl$send_projects(saved)
    }
    on_remove_project <- function(path) {
      saved <- .remove_saved_project(projects_path, path)
      # Unstarring must not remove the folder or its history from this Workspace.
      ctrl$send_projects(saved)
    }

    # The inner handler reconnects the current CLI thread after /reload-skills.
    # Only after that promise succeeds do we rescan direct local skills from the
    # current working directory and replace the local command snapshot.
    server_handler <- function(...) {
      args <- list(...)
      handler_params <- names(formals(handler))
      call_args <- if ("..." %in% handler_params) args
                   else args[names(args) %in% handler_params]
      # Plan 166: while this foreground run executes, AskUserForm may show its
      # A2UI surface through the run's own on_a2ui (active-run authority).
      release_form_emitter <- if (!is.null(ask_form_service) && is.function(args$on_a2ui)) {
        ask_form_emitters$register(args$thread_id, args$run_id, args$on_a2ui,
                                   owner = ask_form_owner)
      } else NULL
      result <- tryCatch(do.call(handler, call_args), error = function(error) {
        if (is.function(release_form_emitter)) release_form_emitter()
        stop(error)
      })
      if (is.function(release_form_emitter)) {
        if (inherits(result, "promise")) {
          result <- promises::finally(result, release_form_emitter)
        } else {
          release_form_emitter()
        }
      }
      if (!is_claude) {
        # Kiro announces its slash commands per ACP session: refresh the menu
        # once a turn on this project has created one.
        target <- project_for(args$thread_id, args$project)
        if (inherits(result, "promise")) {
          return(promises::finally(result, function() refresh_kiro_commands(target)))
        }
        refresh_kiro_commands(target)
        return(result)
      }
      if (!identical(args$message, "/reload-skills")) return(result)
      refresh_local <- function(value = NULL) {
        ctrl$send_commands(backend_call(
          "commands", project_for(args$thread_id, args$project), default = list()
        ))
        value
      }
      if (inherits(result, "promise")) promises::then(result, refresh_local)
      else refresh_local(result)
    }
    for (attribute_name in names(attributes(handler)))
      attr(server_handler, attribute_name) <- attr(handler, attribute_name)
    if (!is_claude) {
      caps <- attr(server_handler, "ui_capabilities")
      caps$permission_mode$value <- attr(handler, "permission_mode")()
      attr(server_handler, "ui_capabilities") <- caps
    }
    base_action_handler <- attr(server_handler, "action_handler")
    if (!is.null(support_bundle_controller)) {
      attr(server_handler, "action_handler") <- function(id, ...) {
        if (identical(as.character(id)[[1L]], "export-support-bundle"))
          return(support_bundle_controller$pick())
        if (is.function(base_action_handler))
          return(.call_compatible_callback(base_action_handler, c(list(id = id), list(...))))
        invisible(NULL)
      }
    }

    # Every production settings write captures one target-field revision and
    # schedules a zero-delay one-shot. Shiny/chat callbacks never acquire the
    # cross-process lock or perform filesystem I/O on their own stack.
    enqueue_setting_write <- function(field, value, on_success = NULL) {
      normalized <- .addin_setting_value(field, value, invalid_default = FALSE)
      expected <- settings_state$revisions[[field]]
      if (is.null(normalized) || is.null(expected) ||
          !requireNamespace("later", quietly = TRUE)) return(FALSE)
      later::later(function() {
        tx <- .transact_addin_setting(field, expected, normalized)
        if (!isTRUE(tx$ok)) return(invisible(FALSE))
        settings_state$v <- tx$settings
        settings_state$revisions <- .read_addin_settings_document()$revisions
        apply_confirmed_setting(field, normalized)
        if (is.function(on_success)) tryCatch(on_success(normalized), error = function(e) NULL)
        invisible(TRUE)
      }, delay = 0)
      TRUE
    }

    # Kiro slash menu: send the adapter's commands for the current project when
    # they first appear (or change); other projects wait for their own switch.
    kiro_menu <- new.env(parent = emptyenv())
    kiro_menu$sent <- NULL
    refresh_kiro_commands <- function(project) {
      if (is_claude || !identical(project, cur_dir())) return(invisible(NULL))
      cmds <- backend_call("commands", project, default = NULL)
      if (!is.list(cmds) || !length(cmds) || identical(cmds, kiro_menu$sent)) {
        return(invisible(NULL))
      }
      kiro_menu$sent <- cmds
      tryCatch(ctrl$send_commands(cmds), error = function(e) NULL)
      invisible(NULL)
    }
    # OPT-016: start the current project's kiro-cli + ACP initialize in the
    # background (after this flush), so the first message skips that cold
    # start. No ACP session is created, so nothing is written to ~/.kiro.
    prewarm_kiro <- function(project) {
      if (is_claude || !isTRUE(kiro_cli_available())) return(invisible(FALSE))
      if (!is.null(kiro_cli_gate())) return(invisible(FALSE))
      if (!is.character(project) || length(project) != 1L || is.na(project) ||
          !nzchar(project)) return(invisible(FALSE))
      later::later(function() backend_call("warmup", project), 0.2)
      invisible(TRUE)
    }
    prewarm_kiro(cur_dir())
    # OPT-022: kiro-cli v3 requirement / update notice (app-level service).
    if (!is.null(kiro_cli_service)) {
      kiro_cli_service$bind(session, "chat_input", on_restart = function() prewarm_kiro(cur_dir()))
    }

    # The copilot-api / claude-kiro proxy services belong to the Claude CLI
    # (spec 3.1: Claude-only construction stays in the Claude branch).
    claude_kiro_plugin <- NULL
    copilot_plugin <- NULL
    if (is_claude) {
    # Notice when ~/.local/bin/claude-kiro is an earlier release than the
    # installer copy shipped with this package (see R/addin-claude-kiro.R).
    retry_backend_services <- function() {
      for (key in ls(copilot_plugins, all.names = TRUE)) {
        plugin <- get0(key, envir = copilot_plugins, inherits = FALSE)
        if (is.list(plugin) && is.function(plugin$retry)) tryCatch(plugin$retry(), error = function(e) NULL)
      }
      invisible(NULL)
    }
    claude_kiro_plugin <- .new_claude_kiro_addin_plugin(
      backend = function() backend_rt$value,
      set_backend = function(value) {
        if (identical(value, backend_rt$value) || !.write_addin_backend(value)) return(FALSE)
        backend_rt$value <- value
        backend_rt$overlay <- NULL
        retry_backend_services()
        # Connected CLIs keep their old backend; reconnect (resuming) on the next turn.
        backend_call("reset")
        TRUE
      },
      on_launcher_current = function() {
        if (identical(backend_rt$value, "kiro")) retry_backend_services()
      },
      registry = claude_kiro_plugins
    )
    session$onSessionEnded(function() claude_kiro_plugin$dispose())

    # The status banner and send gating follow the chosen backend: copilot-api
    # (auto-start setting applies) or the Kiro proxy (always ensured).
    copilot_plugin <- .new_copilot_addin_plugin(
      auto_start = identical(backend_rt$value, "kiro") || isTRUE(settings_state$v$autoStartCopilotApi),
      persist_auto_start = function(value, on_confirmed) {
        enqueue_setting_write("autoStartCopilotApi", isTRUE(value))
      },
      service_factory = function(auto_start, publish) {
        svc <- NULL
        svc <- .new_backend_service(
          auto_start = settings_state$v$autoStartCopilotApi,
          publish = function(value) {
            if (identical(value$status, "ready") && identical(backend_rt$value, "kiro")) {
              backend_rt$overlay <- svc$overlay()
            }
            publish(value)
          },
          backend = function() backend_rt$value
        )
        svc
      }
    )
    copilot_plugin_serial <- copilot_plugin_serial + 1L
    copilot_plugin_key <- paste0("copilot-", copilot_plugin_serial)
    assign(copilot_plugin_key, copilot_plugin, envir = copilot_plugins)
    session$onSessionEnded(function() {
      if (exists(copilot_plugin_key, envir = copilot_plugins, inherits = FALSE)) {
        rm(list = copilot_plugin_key, envir = copilot_plugins)
      }
      invisible(NULL)
    })
    }
    settings_binding <- settings_coordinator$bind(session, "chat_input")
    memory_binding <- if (!is.null(memory_monitor_plugin)) {
      memory_monitor_plugin$bind(session, "chat_input")
    } else NULL
    if (!is.null(diagnostics_service)) {
      attr(server_handler, "diagnostics_service") <- diagnostics_service
    }
    ui_addons <- attr(server_handler, "ui_addons") %||% list()
    if (is_claude) {
      ui_addons$copilotService <- copilot_plugin$config()
      ui_addons$claudeKiro <- claude_kiro_plugin$config()
    }
    if (!is.null(kiro_cli_service)) ui_addons$kiroCli <- kiro_cli_service$config()
    if (.addin_viewer_zoom_available(viewer_pane %||% native_picker)) {
      ui_addons$viewerZoom <- .bind_viewer_zoom(session, "chat_input")
    }
    # Plan 192: only a Background Job outlives its Viewer page, so only it offers Quit.
    if (is.character(lifecycle_nonce) && length(lifecycle_nonce) == 1L &&
        !is.na(lifecycle_nonce) && nzchar(lifecycle_nonce)) {
      ui_addons$addinQuit <- .bind_addin_quit(
        session, "chat_input",
        on_quit = function() if (!is.null(viewer_restore)) viewer_restore$disable()
      )
    }
    # Plan 210: a banner when the package is reinstalled while this Job runs.
    if (!is.null(package_watch)) {
      ui_addons$packageWatch <- .bind_package_watch(package_watch, session, "chat_input")
    }
    # Plan 201: the Job shows its page again when an IDE reload leaves the Viewer blank.
    if (!is.null(viewer_restore)) {
      network_binding <- if (!is.null(network_watch))
        .bind_network_watch(network_watch, session, "chat_input") else NULL
      if (!is.null(network_binding)) ui_addons$networkWatch <- network_binding$addon
      ui_addons$viewerRestore <- .bind_viewer_restore(
        viewer_restore, session, "chat_input",
        network = if (!is.null(network_binding)) network_binding$stats else NULL
      )
    }
    # 0.5.8.9048: idle CLI reclaim keeps the conversation this page shows.
    if (is_claude) tryCatch(.bind_cli_viewing(handler, session, "chat_input"), error = function(e) NULL)
    # Plan 194: after a lost connection (long idle, laptop sleep) the page reloads
    # itself once the user is back and the app still answers.
    ui_addons$connectionRecovery <- list(version = 1L)
    # Plan 214: optional desktop notifications (browser-local preference, off by default).
    ui_addons$desktopNotify <- list(version = 1L)
    # LOCAL-011: the version line in Settings and the Quit confirmation.
    ui_addons$addinVersion <- .aui_addin_version_addon(version_info)
    if (!is.null(settings_binding)) {
      ui_addons$diagnosticsSettings <- settings_binding$config
    }
    if (!is.null(memory_binding)) ui_addons$memoryMonitor <- memory_binding$config
    if (!is.null(run_r_review_service)) {
      review_key <- paste0("review-", .diagnostics_hex_token())
      review_binding <- .bind_run_r_review(
        run_r_review_service, session, "chat_input",
        on_enabled_changed = function(enabled) {
          for (key in ls(run_r_review_bindings, all.names = TRUE)) {
            binding <- get0(key, envir = run_r_review_bindings, inherits = FALSE)
            if (!is.null(binding)) tryCatch(binding$broadcast_enabled(enabled),
                                            error = function(e) NULL)
          }
        }
      )
      assign(review_key, review_binding, envir = run_r_review_bindings)
      session$onSessionEnded(function() {
        if (exists(review_key, envir = run_r_review_bindings, inherits = FALSE)) {
          rm(list = review_key, envir = run_r_review_bindings)
        }
      })
      ui_addons$runROutputReview <- review_binding$config
    }
    captured_diagnostics <- launch_contract$captured_addin$diagnostics %||% list()
    ui_addons$diagnosticsLaunch <- .addin_diagnostics_launch_config(
      launch_values = launch_values,
      diagnostics_service = diagnostics_service,
      captured_diagnostics = captured_diagnostics,
      launch_kind = if (!is.null(lifecycle_nonce)) "job" else "foreground"
    )
    attr(server_handler, "ui_addons") <- ui_addons

    # Created eagerly per browser session (as before), through the adapter.
    base_session_loader <- if (adapter_supports(adapter, "new_session_loader")) {
      adapter$new_session_loader()
    } else NULL
    session_loader <- if (!is_claude) {
      # Kiro: ACP session/load through the adapter, routed to the thread's
      # project; Kiro announces commands per session, so refresh the menu after.
      .kiro_shell_session_loader(
        adapter, project_for, cli_available = kiro_cli_available,
        command = kiro_command, on_loaded = refresh_kiro_commands
      )
    } else if (isTRUE(workspace)) {
      function(session_id, thread_id, send_thread, cursor = NULL, limit = 50L,
               project = NULL) {
        target <- project_for(thread_id, project)
        .call_compatible_callback(base_session_loader, list(
          session_id = session_id,
          thread_id = thread_id,
          send_thread = send_thread,
          cursor = cursor,
          limit = limit,
          project = target
        ))
      }
    } else {
      base_session_loader
    }

    ctrl <- assistantUIServer(
      "chat", handler = server_handler,
      a2ui_action_handler = if (!is.null(ask_form_service)) {
        function(name, context, thread_id, surface_id, on_a2ui, on_error) {
          ask_form_service$handle_action(name, context, thread_id, surface_id, on_error, on_a2ui,
                                         owner = ask_form_owner)
        }
      } else NULL,
      show_thread_list = TRUE,
      # Plan 203: only a Background Job outlives its page, so only it keeps a
      # running reply when the page goes away (Viewer cleared, reload).
      keep_runs_on_disconnect = is.character(lifecycle_nonce) && length(lifecycle_nonce) == 1L &&
        !is.na(lifecycle_nonce) && nzchar(lifecycle_nonce),
      persistence      = "server",
      latex            = TRUE,   # Claude Code 常输出数学公式 → 默认启用 KaTeX 渲染
      show_usage       = is_claude,   # 组合框下方环形显示上下文用量(Kiro 无 usage 事件)
      context_window   = 200000L, # Claude 默认上下文窗口
      usage_style      = "ring",
      workspace_mode    = isTRUE(workspace),
      working_dir      = cur_dir(),
      git_branch       = .addin_git_branch(cur_dir()),
      git_branch_provider = function(project) .addin_git_branch(project),
      native_picker    = native_picker,
      on_pick_working_dir = on_pick_wd,
      on_set_working_dir  = on_set_wd,
      # `projects` is the Favorites protocol consumed by WorkingDirBar. The
      # Workspace registry remains private to workspace_router.
      projects          = .read_saved_projects(projects_path),
      on_save_project   = on_save_project,
      on_remove_project = on_remove_project,
      # Plan 45:Settings 偏好 —— 新会话默认权限模式 + 危险模式可见性。
      # Claude permission modes only; Kiro (ask / trust_all) switches in the composer.
      default_permission_mode = if (is_claude) settings_state$v$defaultPermissionMode,
      on_set_default_permission_mode = if (is_claude) function(m) {
        enqueue_setting_write(
          "defaultPermissionMode", as.character(m)[[1L]]
        )
      },
      mode_visibility = if (is_claude) settings_state$v$modeVisibility,
      on_set_mode_visibility = if (is_claude) function(v) {
        enqueue_setting_write("modeVisibility", list(
          showBypass = isTRUE(v$showBypass), showYolo = isTRUE(v$showYolo)
        ))
      },
      composer_density = settings_state$v$composerDensity,
      on_set_composer_density = function(d) {
        value <- .addin_normalize_composer_density(d)
        enqueue_setting_write("composerDensity", value)
      },
      assistant_text_size = settings_state$v$assistantTextSize,
      on_set_assistant_text_size = function(value) {
        enqueue_setting_write(
          "assistantTextSize",
          .normalize_assistant_text_size(value) %||% .addin_settings_defaults()$assistantTextSize
        )
      },
      run_r_enabled = if (!is.null(run_r_server)) settings_state$v$runREnabled else NULL,
      on_toggle_run_r = if (!is.null(run_r_server)) function(v) {
        enqueue_setting_write(
          "runREnabled", isTRUE(v)
        )
      } else NULL,
      show_claude_edits_in_rstudio = if (native_picker && is_claude)
        settings_state$v$showClaudeEditsInRStudio else NULL,
      on_toggle_claude_edits_in_rstudio = if (native_picker && is_claude) function(v) {
        enqueue_setting_write("showClaudeEditsInRStudio", isTRUE(v))
      } else NULL,
      files_pane_follow = if (native_picker) follow_pref$on else NULL,
      on_toggle_files_pane_follow = function(v) {
        follow_pref$on <- isTRUE(v)
        tryCatch(saveRDS(follow_pref$on, .aui_storage_path("follow_files")),
                 error = function(e) NULL)
        # 刚开启 → 立即把 Files 面板跟到当前目录（Bug2：开启动作本身也导航）。
        if (isTRUE(v)) .addin_files_pane_navigate_soon(cur_dir())
      },
      # 角度 B:自动批准 run_r 开关(仅当 run_r 已注册才暴露;初始关)。
      # Kiro has no autorun member; "Trust all" covers auto-approval.
      auto_run = if (!is.null(run_r_server) && is_claude) FALSE else NULL,
      on_toggle_auto_run = if (!is.null(run_r_server) && is_claude) function(v) {
        backend_call("set_autorun", isTRUE(v))
      } else NULL,
      on_session_load  = session_loader,
      commands         = skills,
      action_items     = if (is_claude) .claude_action_items(
        include_export = !is.null(support_bundle_controller)
      ) else .kiro_action_items(include_export = !is.null(support_bundle_controller)),
      on_open_file     = if (native_picker) {
        function(path, line = NULL, thread_id = NULL, project = NULL, focus = TRUE) {
          target <- project_for(thread_id, project)
          peek <- if (isTRUE(workspace)) {
            function() workspace_index_peek(target)
          } else {
            workspace_index_peek
          }
          .addin_open_file(path, line, target, peek, focus = focus)
        }
      } else NULL,
      # 0.5.8.9041: images: show the file's folder in RStudio's Files pane
      # (rstudioapi has no call that selects a file there).
      on_reveal_file = if (native_picker) {
        function(path, thread_id = NULL, project = NULL) {
          target <- project_for(thread_id, project)
          peek <- if (isTRUE(workspace)) {
            function() workspace_index_peek(target)
          } else workspace_index_peek
          .addin_reveal_file(path, target, peek)
        }
      } else NULL,
      file_reference_resolver = if (native_picker) {
        function(path, thread_id = NULL, project = NULL) {
          target <- project_for(thread_id, project)
          peek <- if (isTRUE(workspace)) {
            function() workspace_index_peek(target)
          } else workspace_index_peek
          .addin_resolve_reference(path, target, peek)
        }
      } else NULL,
      # 0.5.8.9003 (LOCAL-016): the inspector's Files tab reads project files only.
      file_preview_reader = function(path, thread_id = NULL, project = NULL, cursor = NULL) {
        target <- project_for(thread_id, project)
        peek <- if (isTRUE(workspace)) {
          function() workspace_index_peek(target)
        } else workspace_index_peek
        .file_preview_read(path, target, resolve = function(path, project) {
          .addin_resolve_file_path(path, project, peek)
        }, cursor = cursor)
      },
      # 0.5.8.9011: the inspector's Project tab lists the conversation's project
      # folder one level at a time; its filter reuses the `@` mention index.
      project_tree_reader = function(op, path = "", cursor = NULL, show_hidden = FALSE,
                                     query = NULL, thread_id = NULL, project = NULL) {
        target <- project_for(thread_id, project)
        if (identical(op, "search")) {
          if (isTRUE(workspace)) {
            searcher <- searcher_for(target)
            search <- if (is.null(searcher)) NULL else function(...) searcher(...)
            peek <- function() workspace_index_peek(target)
          } else {
            search <- function(...) workspace_search(...)
            peek <- workspace_index_peek
          }
          return(.project_tree_search(target, query %||% "", search, peek, show_hidden = show_hidden))
        }
        .project_tree_list(target, path, cursor = cursor, show_hidden = show_hidden)
      },
      # 0.5.8.9020: files commands (Bash) changed in a turn, from git in child processes.
      # 0.5.8.9041: plus the paths the turn named, found by mtime when git does not list them.
      turn_files_checker = function(since, exclude = character(), thread_id = NULL,
                                    project = NULL, on_done, candidates = character(),
                                    on_partial = NULL) {
        .turn_files_check(project_for(thread_id, project), since = since,
                          exclude = exclude, on_done = on_done, candidates = candidates,
                          on_partial = on_partial)
      },
      on_run_in_console =if (requireNamespace("rstudioapi", quietly = TRUE) &&
                              isTRUE(tryCatch(rstudioapi::isAvailable(child_ok = TRUE),
                                              error = function(e) FALSE))) {
        if (!is.null(console_url))
          function(code) .addin_run_r_remote(console_url, code)          # 主会话 .GlobalEnv + 捕获回传
        else
          function(code) { .addin_send_to_console(code); list(ok = TRUE, output = "", error = NULL) }
      } else NULL,
      on_edits         = .addin_make_edit_marker_callback(
        settings_state = settings_state,
        project_for = project_for
      ),
      # Unsupported adapter members hide the entry (NULL callback).
      on_rename        = if (adapter_supports(adapter, "rename_session")) {
        function(thread_id, title, project = NULL)
          adapter$rename_session(thread_id, title, project_for(thread_id, project))
      },
      on_archive_session = function(session_id, archived, project = NULL) {
        # 仅服务端持久化软隐藏；前端已本地乐观更新（移入/移出归档区）。
        # 不再重推会话列表——重推会把"当前对话已生成的 server session"与其客户端新线程
        # 双显（同标题两条）。重开时初始推送（带 archived 标记）才是权威来源。
        # Plan 208: a chat created in this page archives by its local id; store
        # the session it maps to so the catalog keeps the mark after a reload.
        if (is_claude) {
          .claude_archive_session(archived_path, session_map_path,
                                  project_for(session_id, project), session_id, archived)
        } else {
          .toggle_archived_id(
            archived_path, project_for(session_id, project), session_id, archived
          )
        }
      },
      on_delete_session = if (adapter_supports(adapter, "delete_session")) {
        function(session_id, project = NULL, on_done = NULL) {
        # 删前断开该 session 的 client（避免 CLI 写回）；真删失败不再静默——重推让它重现。
        # Plan 208: a local thread id deletes the session it maps to.
        target <- if (is_claude) .claude_resolve_session_id(session_map_path, session_id) else session_id
        # A local chat that never reached a session has nothing to delete on disk.
        if (is_claude && identical(target, session_id) && isTRUE(startsWith(as.character(session_id)[1], "t_"))) return(invisible(FALSE))
        args <- list(
          target, project = project_for(session_id, project),
          on_reappear = function() tryCatch(push_sessions(), error = function(e) NULL),
          diagnostics_service = diagnostics_service
        )
        # 0.5.8.9042: an adapter that takes `on_done` reports through it (the
        # delete does not block the main loop); others answer synchronously.
        if (is.function(on_done) && "on_done" %in% names(formals(adapter$delete_session))) {
          return(do.call(adapter$delete_session, c(args, list(on_done = on_done))))
        }
        ok <- do.call(adapter$delete_session, args)
        if (is.function(on_done)) on_done(!identical(ok, FALSE))
        ok
        }
      },
      ide_context_provider = function(thread_id = NULL, project = NULL) {
        # 提交前保存活动文档（有路径的；untitled 跳过）→ Claude 编辑基于最新、且不丢未保存改动。
        .addin_save_dirty_docs()
        .addin_editor_context(project_for(thread_id, project))
      },
      workspace_search_provider = workspace_search,
      warming_label    = if (is_claude) "Starting Claude Code\u2026" else "Starting Kiro\u2026",
      prewarm          = prewarm,
      max_concurrent_runs = if (isTRUE(workspace)) 4L else 2L,
      diagnostics      = if (is.null(diagnostics_service)) FALSE else NULL
    )

    # Binding is session-local. The plugin starts its independent service only
    # after the frontend addon channel reports that its status handler is ready.
    if (is_claude) {
      copilot_plugin$bind(session, "chat_input")
      claude_kiro_plugin$bind(session, "chat_input")
    }

    # 统一的会话推送：带 archived 标记（服务端权威）。闭包惰性引用 ctrl（用户点击时
    # 才运行，ctrl 已赋值）。按当前工作目录 cur_dir() 分桶。
    collect_sessions <- function() {
      if (isTRUE(workspace)) {
        .workspace_session_snapshot(
          workspace_router$projects(),
          archived_path = archived_path,
          list_sessions = function(directory, limit = NULL, archived_ids = character()) {
            .addin_adapter_list_sessions(adapter, directory, archived_ids)
          }
        )
      } else {
        .addin_adapter_list_sessions(
          adapter, cur_dir(), .read_archived_ids(archived_path, cur_dir())
        )
      }
    }
    send_collected <- function(collected) {
      payload <- if (isTRUE(workspace)) {
        snapshot <- collected
        if (!isTRUE(workspace_router$order_initialized())) {
          workspace_router$reorder(.workspace_project_activity_order(
            workspace_router$projects(),
            snapshot,
            current = cur_dir()
          ))
        }
        project_order <- workspace_router$projects()
        if (length(snapshot)) {
          snapshot_projects <- vapply(snapshot, `[[`, character(1), "project")
          snapshot <- snapshot[order(match(snapshot_projects, project_order))]
        }
        for (item in snapshot) {
          workspace_router$project_for(item$id, item$project)
        }
        list(sessions = snapshot, projectOrder = as.list(project_order))
      } else {
        list(sessions = collected)
      }
      # Plan 208: list the local thread ids of each session so a chat created in
      # this page and its catalog entry show as one row.
      if (is_claude) {
        aliases <- .claude_session_aliases(.read_claude_session_map(session_map_path))
        payload$sessions <- .addin_attach_session_aliases(
          payload$sessions, aliases,
          archived_ids_for = function(project) .read_archived_ids(archived_path, project %||% cur_dir())
        )
      }
      ctrl$send_sessions(payload)
    }
    # 0.5.8.9042: the scan runs in budgeted steps (`.session_list_budgeted()`,
    # 0.25 s each); a step that ran out of time or waits for `git worktree list`
    # schedules the next one (woken by the git child, or on the next loop turn)
    # and only a complete scan is sent. Until then the sidebar keeps what it
    # showed (the skeleton on first open). A push asked for while a scan is
    # pending is served by that scan. Sending partial catalogs would drop rows
    # and the Viewer restore target, which is matched on the first catalog.
    push_state <- new.env(parent = emptyenv())
    push_state$scheduled <- FALSE
    push_sessions <- function() {
      if (isTRUE(push_state$scheduled)) return(invisible(NULL))
      step <- .session_list_budgeted(collect_sessions)
      if (isTRUE(step$complete)) {
        send_collected(step$value)
        return(invisible(NULL))
      }
      push_state$scheduled <- TRUE
      .session_list_schedule(step$waits, function() {
        push_state$scheduled <- FALSE
        if (isTRUE(tryCatch(session$isClosed(), error = function(e) FALSE))) return(invisible(NULL))
        tryCatch(push_sessions(), error = function(e) NULL)
      })
      invisible(NULL)
    }

    # Session discovery can traverse several projects on shared storage. Running
    # it in the initial reactive flush delays the output binding itself and leaves
    # Workbench showing a blank pane. Wait until React has mounted and registered
    # its :sessions handler, then scan once; later directory changes push directly.
    shiny::observeEvent(session$input$chat_input_sessions_ready, {
      push_sessions()
    }, once = TRUE, ignoreNULL = TRUE, ignoreInit = TRUE)

    # 最近工作目录（存 home，跨会话保留；最近在前，上限 8）。
    recent_path <- .aui_storage_path("recent_dirs")
    read_recent <- function() {
      if (!file.exists(recent_path)) return(character(0))
      v <- tryCatch(readRDS(recent_path), error = function(e) character(0))
      if (is.character(v)) v else character(0)
    }
    add_recent <- function(d) {
      r <- utils::head(unique(c(d, read_recent())), 8L)
      tryCatch(.atomic_save_rds(r, recent_path), error = function(e) NULL)
      r
    }

    # Working-dir switch: reload slash commands from the adapter. A failing member
    # is recorded and, as before, the menu is left unchanged (no send).
    no_commands <- structure(list(), class = "aui_no_backend_commands")
    send_backend_commands <- function(project) {
      cmds <- backend_call("commands", project, default = no_commands)
      if (inherits(cmds, "aui_no_backend_commands")) return(invisible(NULL))
      if (!is_claude) kiro_menu$sent <- cmds
      tryCatch(ctrl$send_commands(cmds), error = function(e) NULL)
    }

    # 切换工作目录：校验 → 改 cwd → 断开所有 client（换目录=全部重连）→ 先发 :working-dir
    # （前端据此清本次实例本地线程）→ 再重推该目录 sessions（替换列表）。无效/未变则 no-op。
    apply_working_dir <- function(new_dir) {
      if (is.null(new_dir) || !nzchar(new_dir)) return(invisible(NULL))
      nd <- tryCatch(normalizePath(new_dir, winslash = "/", mustWork = FALSE),
                     error = function(e) new_dir)
      if (!dir.exists(nd)) return(invisible(NULL))
      # 显式点选目录：只要同步开就刷新 Files 面板——即使还是当前目录（Bug2）。
      # 用 _soon 延迟一拍,避开"selectDirectory 模态后紧跟调用被吞"。
      if (isTRUE(follow_pref$on)) .addin_files_pane_navigate_soon(nd)
      if (isTRUE(workspace)) {
        if (identical(nd, cur_dir())) return(invisible(nd))
        workspace_router$select(nd)
        if (!is_claude) prewarm_kiro(nd)
        send_backend_commands(nd)
        recent <- add_recent(nd)
        ctrl$send_working_dir(nd, as.list(recent))
        ctrl$send_git_branch(nd, .addin_git_branch(nd))
        ctrl$send_projects(.read_saved_projects(projects_path))
        push_sessions()
        return(invisible(nd))
      }
      if (identical(nd, dir_state$cwd)) return(invisible(nd))   # cwd 未变 → 跳过重连/收藏/推送
      dir_state$cwd <- nd
      backend_call("reset")
      if (!is_claude) prewarm_kiro(nd)
      # 切目录后重载新项目的 skills/commands 并热更新 slash 菜单(之前只在启动读一次 →
      # 切过去看不到新项目 .claude 的 skills)。
      send_backend_commands(nd)
      recent <- add_recent(nd)
      ctrl$send_working_dir(nd, as.list(recent))
      ctrl$send_git_branch(nd, .addin_git_branch(nd))
      push_sessions()
      invisible(nd)
    }
  }
  handler_cleanup <- .claude_once_handler_cleanup(adapter)
  storage_background <- new.env(parent = emptyenv())
  app_cleaned <- FALSE
  app_cleanup <- function() {
    if (app_cleaned) return(invisible(FALSE))
    app_cleaned <<- TRUE
    if (is.list(storage_background$job))
      tryCatch(storage_background$job$cancel(), error = function(error) NULL)
    tryCatch(settings_coordinator$dispose(), error = function(error) NULL)
    if (!is.null(ask_form_endpoint)) {
      tryCatch(ask_form_endpoint$close(), error = function(error) NULL)
    }
    if (!is.null(run_r_review_server)) {
      tryCatch(run_r_review_server$close(), error = function(error) NULL)
    } else if (!is.null(run_r_review_service)) {
      tryCatch(run_r_review_service$close(), error = function(error) NULL)
    }
    if (!is.null(memory_monitor_plugin)) {
      tryCatch(memory_monitor_plugin$dispose(), error = function(error) NULL)
    }
    if (!is.null(diagnostics_service)) {
      tryCatch(diagnostics_service$close(), error = function(error) NULL)
    }
    if (!is.null(support_bundle_controller)) {
      tryCatch(support_bundle_controller$close(), error = function(error) NULL)
    }
    if (.diagnostics_callr_supervisor$references == 0L)
      tryCatch(.release_package_callr_supervisor(), error = function(error) NULL)
    if (!is.null(kiro_cli_service)) tryCatch(kiro_cli_service$dispose(), error = function(error) NULL)
    handler_cleanup()
    invisible(TRUE)
  }
  cleanup_guard <- new.env(parent = emptyenv())
  reg.finalizer(cleanup_guard, function(environment) app_cleanup(), onexit = TRUE)
  app <- shiny::shinyApp(
    ui,
    server,
    onStart = function() {
      shiny::onStop(app_cleanup, session = NULL)
      # Plan 176: migration + job-log pruning run later, in small ticks, after
      # the app is serving; nothing here touches the disk.
      storage_background$job <- .aui_storage_start_background()
      # OPT-022: daily background `kiro-cli update --check` (after serving).
      if (!is.null(kiro_cli_service)) kiro_cli_service$start()
    }
  )
  attr(app, "shinyAssistantUI_cleanup") <- app_cleanup
  attr(app, "shinyAssistantUI_cleanup_guard") <- cleanup_guard
  app
}

# 删除一个会话：先断开仍连着它的 client（否则 CLI 会把 transcript 写回 → 删了又出现），
# 再真删磁盘 transcript。删除失败**不静默**：warning + on_reappear（重推列表，让该会话重新出现，
# 诚实反馈而非假装删了）。成功才清归档/映射。返回 TRUE/FALSE。
# `handler` may be the backend adapter (addin shell) or a bare Claude handler.
# 0.5.8.9042: with `on_done`, the tool_use ids are collected without blocking the
# main loop (`.session_tool_use_ids_async()`; a large transcript without a usable
# sidecar is read in a worker), the transcript is deleted afterwards and
# `on_done(ok)` is called once from the later loop; the call returns NA at once.
.claude_delete_session <- function(session_id, project, handler,
                                   archived_path, session_map_path,
                                   on_reappear = function() invisible(NULL),
                                   diagnostics_service = NULL,
                                   on_done = NULL) {
  .addin_adapter_call(.addin_as_adapter(handler), "release", session_id,
                      diagnostics_service = diagnostics_service)
  finish <- function(tool_ids) {
    ok <- tryCatch({ .delete_claude_session(session_id, directory = project); TRUE },
                   error = function(e) {
                     warning("[CLAUDE] delete_session failed: ", conditionMessage(e), call. = FALSE)
                     FALSE
                   })
    if (isTRUE(ok)) {
      .toggle_archived_id(archived_path, project, session_id, FALSE)
      tryCatch(.remove_claude_session_map(session_map_path, session_id), error = function(e) NULL)
      tryCatch(.prune_tool_decisions(.claude_decisions_path(session_map_path), tool_ids),
               error = function(e) NULL)
      tryCatch(.prune_tool_metadata(.claude_tool_metadata_path(session_map_path), tool_ids),
               error = function(e) NULL)
    } else {
      tryCatch(on_reappear(), error = function(e) NULL)
    }
    ok
  }
  if (!is.function(on_done)) {
    # 删前抓该 session 的 tool_use id（transcript 还在）；Workspace 必须在对应项目目录查找。
    tool_ids <- tryCatch(
      .session_tool_use_ids(session_id, directory = project),
      error = function(e) character(0)
    )
    return(invisible(finish(tool_ids)))
  }
  .session_tool_use_ids_async(session_id, directory = project, on_done = function(tool_ids) {
    ok <- tryCatch(finish(tool_ids), error = function(e) FALSE)
    tryCatch(on_done(isTRUE(ok)), error = function(e) NULL)
  })
  invisible(NA)
}

# ── 工作目录收藏夹（persistent，跨会话）：字符向量，最近保存在前、去重。─────────────
.read_saved_projects <- function(path) {
  if (!file.exists(path)) return(character(0))
  v <- tryCatch(readRDS(path), error = function(e) character(0))
  if (is.character(v)) v else character(0)
}
.add_saved_project <- function(path, dir) {
  if (is.null(dir) || !nzchar(dir)) return(invisible(.read_saved_projects(path)))
  cur <- .read_saved_projects(path)
  next_ids <- unique(c(as.character(dir), cur))   # 前插 + 去重
  tryCatch(.atomic_save_rds(next_ids, path), error = function(e) NULL)
  invisible(next_ids)
}
.remove_saved_project <- function(path, dir) {
  next_ids <- setdiff(.read_saved_projects(path), as.character(dir))
  tryCatch(.atomic_save_rds(next_ids, path), error = function(e) NULL)
  invisible(next_ids)
}

# 侧栏重命名 → 同步到 SDK session 存储（server 模式重开标题不丢）。按 thread 反查 session_id；
# 无映射（未生成 session 的新对话）则 no-op。返回 TRUE/FALSE。
.claude_rename_session <- function(thread_id, title, session_map_path, directory = NULL) {
  sid <- tryCatch(.read_claude_session_map(session_map_path)[[thread_id]], error = function(e) NULL)
  if (is.null(sid) || !nzchar(sid %||% "") || is.null(title) || !nzchar(title)) return(invisible(FALSE))
  ok <- tryCatch({ .rename_claude_session(sid, title, directory = directory); TRUE },
                 error = function(e) FALSE)
  invisible(ok)
}

# A5：把本轮编辑构建成 rstudioapi::sourceMarkers 的 markers 列表（去重、相对转绝对、file 级）。
# 纯函数，便于单测。edits = list(list(path=...), ...)。
.addin_edit_markers <- function(edits, project) {
  if (!length(edits)) return(list())
  paths <- unique(vapply(edits, function(e) as.character(e$path %||% ""), character(1)))
  paths <- paths[nzchar(paths)]
  lapply(paths, function(p) {
    abs_path <- if (isTRUE(startsWith(p, "/")) || grepl("^[A-Za-z]:", p) || is.null(project) || !nzchar(project))
      p else file.path(project, p)
    list(type = "info", file = abs_path, line = 1L, column = 1L, message = "Edited by Claude")
  })
}

# 构造 addin 最后一跳 edit-presentation callback。每次完成时读取当前偏好，因此运行中关闭
# 也立即生效；FALSE 同时让 server 抑制自动 reveal，publish 可注入以便无需 RStudio 测试。
.addin_make_edit_marker_callback <- function(
  settings_state,
  project_for,
  publish = .addin_show_edit_markers
) {
  force(settings_state)
  force(project_for)
  force(publish)
  function(edits, thread_id = NULL, project = NULL) {
    if (!isTRUE(settings_state$v$showClaudeEditsInRStudio))
      return(invisible(FALSE))
    publish(edits, project_for(thread_id, project))
    invisible(TRUE)
  }
}

# 把本轮编辑推进 RStudio Markers 面板（可点击跳转）。非 RStudio/空则 no-op。
.addin_show_edit_markers <- function(edits, project) {
  if (!requireNamespace("rstudioapi", quietly = TRUE) ||
      !isTRUE(tryCatch(rstudioapi::isAvailable(child_ok = TRUE), error = function(e) FALSE))) return(invisible(NULL))
  markers <- .addin_edit_markers(edits, project)
  if (!length(markers)) return(invisible(NULL))
  tryCatch(
    rstudioapi::sourceMarkers(name = "Claude edits", markers = markers,
                              basePath = project, autoSelect = "none"),
    error = function(e) NULL
  )
  invisible(NULL)
}

# Stop the gadget with a normal NULL return. This is deliberately separate so
# the input$cancel path is testable without mutating Shiny's global run state.
.stop_claude_gadget_normally <- function() {
  shiny::stopApp()
}

# Run an addin gadget while treating IDE-driven cancellation as normal shutdown.
# stopOnCancel = FALSE is essential: Shiny's default creates stop("User cancel")
# inside a calling handler, which reaches options(shiny.error) (and therefore the
# RStudio debugger) before this outer tryCatch can see it.
.run_claude_gadget <- function(app, viewer, run_gadget = shiny::runGadget) {
  tryCatch(
    run_gadget(app, viewer = viewer, stopOnCancel = FALSE),
    interrupt = function(e) NULL,
    error = function(e) {
      # Retain compatibility with injected/older runners that may still return
      # the historical cancellation condition.
      if (identical(conditionMessage(e), "User cancel")) return(NULL)
      stop(e)
    }
  )
}

# ── Background-job launcher (Plan 20 / Plan 93 lifecycle) ──────────────────
# 选一个空闲端口：httpuv::randomPort 优先,否则安全区间随机(排除已知不安全端口)。
.claude_random_port <- function() {
  if (requireNamespace("httpuv", quietly = TRUE) &&
      isTRUE(tryCatch(is.function(httpuv::randomPort), error = function(e) FALSE))) {
    p <- tryCatch(httpuv::randomPort(), error = function(e) NA_integer_)
    if (!is.na(p)) return(as.integer(p))
  }
  unsafe <- c(3659, 4045, 5060, 5061, 6000, 6566, 6665:6669, 6697)
  as.integer(sample(setdiff(3000:8000, unsafe), 1L))
}

# Legacy TCP waiter remains available for callers/tests that explicitly need it.
.claude_wait_for_port <- function(host, port, timeout = 30, interval = 0.25) {
  deadline <- Sys.time() + timeout
  repeat {
    ok <- isTRUE(tryCatch({
      con <- socketConnection(host = host, port = port, server = FALSE,
                              blocking = TRUE, open = "r+", timeout = 1)
      close(con); TRUE
    }, warning = function(w) FALSE, error = function(e) FALSE))
    if (ok) return(TRUE)
    if (Sys.time() >= deadline) return(FALSE)
    Sys.sleep(interval)
  }
}

.claude_bg_registry <- new.env(parent = emptyenv())

.claude_bg_mode <- function(spec) if (isTRUE(spec$workspace)) "workspace" else "chat"

# Spec addin-backend-decoupling 1.5: Background Job records are backend-aware.
# `backend` is the adapter (or any list with `id` + `job_record_prefix`, e.g.
# `.claude_backend_static()`); the main-session manager runs before any handler
# exists, so Claude uses its handler-independent descriptor by default.
.claude_bg_backend <- function(backend = NULL) {
  backend <- backend %||% .claude_backend_static()
  id <- backend$id
  prefix <- backend$job_record_prefix
  if (!is.character(id) || length(id) != 1L || is.na(id) || !nzchar(id) ||
      !is.character(prefix) || length(prefix) != 1L || is.na(prefix) || !nzchar(prefix)) {
    stop("Background Job backend needs an `id` and a `job_record_prefix`.", call. = FALSE)
  }
  list(id = id, prefix = prefix)
}

# Records written before 1.5 carry no backend id: they are Claude records.
.claude_bg_record_backend <- function(record) {
  id <- record$backend
  if (is.character(id) && length(id) == 1L && !is.na(id) && nzchar(id)) id else "claude"
}

# Prefix of a materialized launch spec. Legacy specs (and Claude) use
# ".claude_bg_"; another backend's spec is recognised by its `<prefix>nonce`.
.claude_bg_spec_prefix <- function(spec) {
  legacy <- .claude_backend_static()$job_record_prefix
  if (!is.null(spec[[paste0(legacy, "nonce")]])) return(legacy)
  hits <- grep("_bg_nonce$", names(spec), value = TRUE)
  if (length(hits)) sub("nonce$", "", hits[[1L]]) else legacy
}

.claude_bg_registry_key <- function(spec, backend_id = "claude") {
  project <- .canonical_workspace_project(spec$project) %||% as.character(spec$project %||% "")
  key <- paste(.claude_bg_mode(spec), project, sep = "::")
  # Claude keeps the historical key so records from before 1.5 are found.
  if (identical(backend_id, "claude")) key else paste(backend_id, key, sep = "::")
}

.claude_bg_request_snapshot <- function(spec, prefix = .claude_backend_static()$job_record_prefix) {
  out <- spec
  out$project <- .canonical_workspace_project(spec$project) %||% as.character(spec$project %||% "")
  out$workspace <- isTRUE(spec$workspace)
  out$workspace_projects <- if (out$workspace) {
    .canonical_workspace_projects(spec$workspace_projects)
  } else {
    NULL
  }
  for (name in c(
    "console_url", "job_name",
    paste0(prefix, c("nonce", "mode", "generation", "log_path", "backend"))
  )) out[[name]] <- NULL
  out
}

.claude_bg_request_fingerprint <- function(spec, prefix = .claude_backend_static()$job_record_prefix) {
  serialize(.claude_bg_request_snapshot(spec, prefix), NULL, version = 2L)
}

.claude_bg_nonce <- function() {
  alphabet <- c(letters, LETTERS, 0:9)
  random <- paste0(sample(alphabet, 24L, replace = TRUE), collapse = "")
  paste(Sys.getpid(), format(Sys.time(), "%Y%m%d%H%M%OS6", tz = "UTC"), random,
        sep = "-")
}

# Plan 176: <parent>/logs/jobs/<backend>-<mode>-<stamp>-g<n>-p<port>.log, pruned
# in the background (30 days / 200 files) by .aui_storage_start_background().
.claude_bg_log_path <- function(spec, port, nonce, generation,
                                home = NULL, backend = "claude") {
  directory <- .aui_storage_path("logs", home = home)
  suppressWarnings(dir.create(directory, recursive = TRUE, showWarnings = FALSE))
  stamp <- format(Sys.time(), "%Y%m%dT%H%M%S", tz = "UTC")
  backend <- gsub("[^a-z0-9]", "", tolower(as.character(backend %||% "claude")[[1L]]))
  if (!nzchar(backend)) backend <- "claude"
  file.path(directory, sprintf(
    "%s-%s-%s-g%d-p%d.log", backend, .claude_bg_mode(spec), stamp,
    as.integer(generation), as.integer(port)
  ))
}

.claude_bg_log_value <- function(value) {
  if (is.null(value) || !length(value)) return("")
  value <- as.character(value[[1L]])
  if (is.na(value) || !nzchar(value)) return("")
  gsub("[^A-Za-z0-9_.:+-]", "_", value)
}

# Explicit allowlisted lifecycle logger. Never redirect global output and never
# record specs, environment values, condition text, prompts, or responses.
.claude_bg_log_event <- function(path, event, mode = NULL, generation = NULL,
                                 nonce = NULL, port = NULL, condition = NULL,
                                 duration_ms = NULL, summary = NULL,
                                 reason = NULL, exit_code = NULL, signal = NULL,
                                 attempt = NULL, next_secs = NULL,
                                 open_sessions = NULL, category = NULL,
                                 last_refresh = NULL, project_key = NULL,
                                 session_key = NULL) {
  if (!is.numeric(duration_ms) || length(duration_ms) != 1L ||
      is.na(duration_ms) || !is.finite(duration_ms) || duration_ms < 0 ||
      duration_ms != floor(duration_ms) || duration_ms > 2^53 - 1) {
    duration_ms <- NULL
  }
  tryCatch({
    if (is.null(path) || !length(path) || is.na(path[[1L]]) || !nzchar(path[[1L]]))
      return(invisible(NULL))
    path <- as.character(path[[1L]])
    suppressWarnings(dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE))
    fields <- list(
      timestamp = format(Sys.time(), "%Y-%m-%dT%H:%M:%OS3Z", tz = "UTC"),
      event = event,
      mode = mode,
      generation = generation,
      nonce = nonce,
      port = port,
      duration_ms = duration_ms,
      package_version = tryCatch(
        as.character(utils::packageVersion("shinyAssistantUI")),
        error = function(e) "unknown"
      ),
      condition_class = if (!is.null(condition)) class(condition)[[1L]] else NULL,
      # Plan 204: a short, log-safe error summary (see .aui_condition_summary()).
      condition = summary,
      # Plan 204: exit records (normal/quit/error/killed/vanished).
      reason = reason,
      exit_code = exit_code,
      signal = signal,
      # 0.5.8.9002: Viewer restore asks (try number, seconds to the next ask).
      attempt = attempt,
      next_secs = next_secs,
      # 0.5.8.9039: pages open after a page start/end; diagnostics writer start
      # result or disable category; a vanished Job's last instance refresh.
      open_sessions = open_sessions,
      category = category,
      last_refresh = last_refresh,
      # 0.5.8.9048: cli_idle_close names the conversation by hashes only.
      project_key = project_key,
      session_key = session_key
    )
    values <- vapply(fields, .claude_bg_log_value, character(1), USE.NAMES = FALSE)
    keep <- !vapply(fields, is.null, logical(1))
    line <- paste0(names(fields)[keep], "=", values[keep], collapse = " ")
    cat(line, "\n", file = path, append = TRUE, sep = "")
  }, warning = function(w) NULL, error = function(e) NULL)
  invisible(NULL)
}

.claude_bg_response_matches <- function(lines, nonce, mode) {
  if (!is.character(lines) || !length(lines) ||
      !is.character(nonce) || length(nonce) != 1L || is.na(nonce) || !nzchar(nonce) ||
      !is.character(mode) || length(mode) != 1L || !mode %in% c("chat", "workspace")) {
    return(FALSE)
  }
  status <- grepl("^HTTP/1\\.[01] 2[0-9][0-9]( |$)", lines[[1L]], perl = TRUE)
  text <- paste(lines, collapse = "\n")
  nonce_marker <- paste0(
    'name="shinyassistant-bg-nonce" content="', nonce, '"'
  )
  mode_marker <- paste0(
    'name="shinyassistant-bg-mode" content="', mode, '"'
  )
  isTRUE(status) && grepl(nonce_marker, text, fixed = TRUE) &&
    grepl(mode_marker, text, fixed = TRUE)
}

.claude_bg_probe_instance <- function(host, port, nonce, mode, timeout = 1) {
  con <- tryCatch(
    socketConnection(
      host = host, port = as.integer(port), server = FALSE, blocking = TRUE,
      open = "r+", timeout = timeout, encoding = "UTF-8"
    ),
    warning = function(w) NULL, error = function(e) NULL
  )
  if (is.null(con)) return(FALSE)
  on.exit(try(close(con), silent = TRUE), add = TRUE)
  lines <- tryCatch({
    writeLines(c(
      "GET / HTTP/1.0",
      sprintf("Host: %s:%d", host, as.integer(port)),
      "Connection: close", ""
    ), con = con, sep = "\r\n", useBytes = TRUE)
    readLines(con, n = 4096L, warn = FALSE, encoding = "UTF-8")
  }, warning = function(w) character(), error = function(e) character())
  .claude_bg_response_matches(lines, nonce, mode)
}

.claude_bg_default_job_state <- function(job_id) {
  if (is.null(job_id) || !length(job_id) || is.na(job_id[[1L]]) ||
      !nzchar(as.character(job_id[[1L]])) ||
      !requireNamespace("rstudioapi", quietly = TRUE)) return(NA_character_)
  tryCatch(rstudioapi::jobGetState(as.character(job_id[[1L]])),
           error = function(e) NA_character_)
}

.claude_bg_safe_job_state <- function(job_id, job_state) {
  value <- tryCatch(
    .call_compatible_callback(job_state, list(job_id = job_id)),
    warning = function(w) NA_character_, error = function(e) NA_character_
  )
  if (is.list(value) && !is.null(value$state)) value <- value$state
  if (is.null(value) || !length(value)) return(NA_character_)
  value <- as.character(value[[1L]])
  if (is.na(value) || !value %in% c("idle", "running", "succeeded", "cancelled", "failed"))
    NA_character_
  else value
}

.claude_bg_active_state <- function(state) !is.na(state) && state %in% c("idle", "running")
.claude_bg_terminal_state <- function(state) !is.na(state) && state %in% c("succeeded", "cancelled", "failed")

.claude_bg_valid_record <- function(record) {
  is.list(record) && is.raw(record$fingerprint) &&
    is.character(record$mode) && length(record$mode) == 1L &&
    is.character(record$project) && length(record$project) == 1L &&
    is.numeric(record$generation) && length(record$generation) == 1L &&
    is.character(record$nonce) && length(record$nonce) == 1L && nzchar(record$nonce) &&
    is.numeric(record$port) && length(record$port) == 1L &&
    is.character(record$url) && length(record$url) == 1L &&
    is.character(record$status) && length(record$status) == 1L
}

.claude_bg_get_record <- function(registry, key, backend_id = NULL) {
  record <- get0(key, envir = registry, inherits = FALSE)
  if (!.claude_bg_valid_record(record)) return(NULL)
  # Never adopt another backend's record (a missing id means legacy Claude).
  if (!is.null(backend_id) && !identical(.claude_bg_record_backend(record), backend_id))
    return(NULL)
  record
}

.claude_bg_record_current <- function(registry, key, generation, identity = NULL) {
  current <- .claude_bg_get_record(registry, key)
  if (is.null(current) ||
      !identical(as.integer(current$generation), as.integer(generation))) return(FALSE)
  if (is.null(identity)) return(TRUE)
  identical(current$transaction_id %||% current$nonce, identity)
}

.claude_bg_result <- function(record, ready, reused = FALSE, superseded = FALSE,
                              in_progress = FALSE) {
  invisible(list(
    port = as.integer(record$port), url = record$url,
    script = record$script, spec_path = record$spec_path,
    ready = isTRUE(ready), job_id = record$job_id,
    nonce = record$nonce, mode = record$mode,
    generation = as.integer(record$generation),
    log_path = record$log_path, reused = isTRUE(reused),
    superseded = isTRUE(superseded), in_progress = isTRUE(in_progress),
    state = record$job_state
  ))
}

.claude_bg_wait_result <- function(wait_ready, record, instance_probe, job_state) {
  value <- tryCatch(
    .call_compatible_callback(wait_ready, list(
      host = record$host, port = record$port, nonce = record$nonce,
      mode = record$mode, job_id = record$job_id,
      instance_probe = instance_probe, job_state = job_state
    )),
    error = function(e) e
  )
  if (inherits(value, "error")) {
    return(list(ready = FALSE, state = .claude_bg_safe_job_state(record$job_id, job_state),
                condition = value))
  }
  if (is.list(value) && !is.null(value$ready)) {
    value$ready <- isTRUE(value$ready)
    value$state <- value$state %||% .claude_bg_safe_job_state(record$job_id, job_state)
    return(value)
  }
  list(ready = isTRUE(value), state = .claude_bg_safe_job_state(record$job_id, job_state),
       condition = NULL)
}

.claude_wait_for_instance <- function(host, port, nonce, mode, job_id = NULL,
                                      instance_probe = .claude_bg_probe_instance,
                                      job_state = .claude_bg_default_job_state,
                                      timeout = 30, interval = 0.25) {
  deadline <- Sys.time() + timeout
  repeat {
    state <- .claude_bg_safe_job_state(job_id, job_state)
    if (.claude_bg_terminal_state(state))
      return(list(ready = FALSE, state = state, reason = "terminal"))
    healthy <- isTRUE(tryCatch(
      .call_compatible_callback(instance_probe, list(
        host = host, port = port, nonce = nonce, mode = mode
      )),
      warning = function(w) FALSE, error = function(e) FALSE
    ))
    if (healthy) return(list(ready = TRUE, state = state, reason = "ready"))
    if (Sys.time() >= deadline)
      return(list(ready = FALSE, state = state, reason = "timeout"))
    Sys.sleep(interval)
  }
}

.claude_bg_startup_error <- function(record, state = NA_character_, existing = FALSE) {
  label <- if (identical(record$mode, "workspace")) "Claude Workspace" else "Claude Code Chat"
  prefix <- if (isTRUE(existing)) paste("The existing", label) else label
  state_text <- if (is.na(state)) "unknown" else state
  id_text <- if (is.null(record$job_id) || !length(record$job_id)) "unknown" else
    as.character(record$job_id[[1L]])
  paste0(
    prefix, " background job did not become ready at ", record$url,
    "; Job ID: ", id_text, "; state: ", state_text,
    "; lifecycle log: ", record$log_path,
    ". Inspect the existing RStudio Jobs entry, resolve the failure, then run the same existing Addin again."
  )
}

# Capture the exact package selected by the main session. The background Job
# uses this explicit identity rather than re-running the project's renv startup.
.claude_bg_package_identity <- function() {
  path <- normalizePath(
    find.package("shinyAssistantUI"), winslash = "/", mustWork = TRUE
  )
  list(
    path = path,
    version = as.character(utils::packageVersion("shinyAssistantUI")),
    library = dirname(path)
  )
}

.claude_bg_path_within <- function(path, parent) {
  if (is.null(path) || is.null(parent) || !length(path) || !length(parent)) return(FALSE)
  path <- normalizePath(path.expand(as.character(path[[1L]])), winslash = "/", mustWork = FALSE)
  parent <- normalizePath(path.expand(as.character(parent[[1L]])), winslash = "/", mustWork = FALSE)
  identical(path, parent) || startsWith(path, paste0(sub("/+$", "", parent), "/"))
}

# A neutral startup cwd prevents R from discovering the project's .Rprofile.
# Prefer the main-session temp root; if the project contains that root (for
# example a project opened at /tmp), fall back to plugin-owned HOME storage.
.claude_bg_startup_root <- function(project = NULL) {
  roots <- path.expand(c(
    file.path(tempdir(), "shinyAssistantUI-job-startup"),
    .aui_storage_path("job_startup")
  ))
  usable <- roots[!vapply(roots, .claude_bg_path_within, logical(1), parent = project)]
  if (!length(usable)) {
    stop("Could not allocate a neutral background-Job startup directory outside the project.",
         call. = FALSE)
  }
  usable[[1L]]
}

.claude_bg_startup_dir <- function(nonce, root = NULL, project = NULL,
                                   generation = NULL, transaction_id = NULL) {
  root <- if (is.null(root)) .claude_bg_startup_root(project) else
    path.expand(as.character(root[[1L]]))
  if (.claude_bg_path_within(root, project)) {
    stop("Could not allocate a neutral background-Job startup directory outside the project.",
         call. = FALSE)
  }
  if (!dir.exists(root) && !dir.create(root, recursive = TRUE, mode = "0700")) {
    stop("Could not create the background-Job startup root.", call. = FALSE)
  }
  identity <- Filter(function(value) !is.null(value) && length(value) &&
                       !is.na(value[[1L]]) && nzchar(as.character(value[[1L]])),
                     list(nonce, generation, transaction_id))
  safe_nonce <- gsub(
    "[^A-Za-z0-9._-]", "-",
    paste(vapply(identity, function(value) as.character(value[[1L]]), character(1)),
          collapse = "-")
  )
  if (!nzchar(safe_nonce)) stop("Background-Job startup nonce is empty.", call. = FALSE)
  path <- file.path(root, safe_nonce)
  if (file.exists(path) || dir.exists(path)) {
    stop("Background-Job startup directory already exists.", call. = FALSE)
  }
  if (!dir.create(path, mode = "0700")) {
    stop("Could not create the background-Job startup directory.", call. = FALSE)
  }
  try(Sys.chmod(path, mode = "0700"), silent = TRUE)
  normalizePath(path, winslash = "/", mustWork = TRUE)
}

.claude_bg_remove_startup_dir <- function(path) {
  if (is.null(path) || !length(path) || is.na(path[[1L]]) || !nzchar(path[[1L]])) {
    return(invisible(FALSE))
  }
  path <- normalizePath(path.expand(as.character(path[[1L]])),
                        winslash = "/", mustWork = FALSE)
  if (!dir.exists(path)) return(invisible(FALSE))
  if (.claude_bg_path_within(getwd(), path)) {
    fallback <- tempdir()
    if (.claude_bg_path_within(fallback, path)) fallback <- path.expand("~")
    try(setwd(fallback), silent = TRUE)
  }
  unlink(path, recursive = TRUE, force = TRUE)
  invisible(!dir.exists(path))
}

# Generate a background script with explicit identity/diagnostic parameters.
.claude_bg_launch_script <- function(spec_path, port, host, libpaths,
                                     log_path = NULL, nonce = NULL, mode = NULL,
                                     package_path = NULL, package_version = NULL,
                                     startup_dir = NULL) {
  args <- c(
    deparse(spec_path),
    sprintf("port = %dL", as.integer(port)),
    sprintf("host = %s", deparse(host))
  )
  if (!is.null(log_path)) args <- c(args, sprintf("log_path = %s", deparse(log_path)))
  if (!is.null(nonce)) args <- c(args, sprintf("nonce = %s", deparse(nonce)))
  if (!is.null(mode)) args <- c(args, sprintf("mode = %s", deparse(mode)))
  if (!is.null(startup_dir)) {
    args <- c(args, sprintf("startup_dir = %s", deparse(startup_dir)))
  }
  identity <- character()
  if (!is.null(package_path) && !is.null(package_version)) {
    identity <- c(
      sprintf(".claude_expected_package <- normalizePath(%s, winslash = \"/\", mustWork = TRUE)", deparse(package_path)),
      ".claude_resolved_package <- normalizePath(find.package(\"shinyAssistantUI\"), winslash = \"/\", mustWork = TRUE)",
      "if (!identical(.claude_resolved_package, .claude_expected_package)) stop(\"Background Job resolved a different shinyAssistantUI installation.\", call. = FALSE)",
      sprintf(".claude_expected_version <- %s", deparse(as.character(package_version))),
      "if (!identical(as.character(utils::packageVersion(\"shinyAssistantUI\")), .claude_expected_version)) stop(\"Background Job resolved a different shinyAssistantUI version.\", call. = FALSE)"
    )
  }
  body <- c(
    sprintf(".libPaths(%s)", paste(deparse(as.character(libpaths)), collapse = "")),
    identity,
    "library(shinyAssistantUI)",
    sprintf("utils::getFromNamespace(\".claude_run_in_job\", \"shinyAssistantUI\")(%s)", paste(args, collapse = ", "))
  )
  if (is.null(startup_dir)) return(body)
  c(
    "(function() {",
    sprintf(".claude_startup_dir <- %s", deparse(startup_dir)),
    "on.exit(unlink(.claude_startup_dir, recursive = TRUE, force = TRUE), add = TRUE)",
    body,
    "})()"
  )
}

# Job process: read immutable launch parameters, construct the shared app core,
# and append only allowlisted lifecycle events to the dedicated log.
.claude_run_in_job <- function(spec_path, port, host = "127.0.0.1",
                               log_path = NULL, nonce = NULL, mode = NULL,
                               startup_dir = NULL, diagnostics = NULL) {
  outcome <- "stopped"
  failure_summary <- NULL
  stop_instance <- function() invisible(FALSE)
  package_watch <- NULL
  on.exit(if (!is.null(package_watch)) package_watch$stop(), add = TRUE)
  on.exit(.claude_bg_remove_startup_dir(startup_dir), add = TRUE)
  # Plan 204: a Job killed by a signal earlier left its instance file behind.
  if (!is.null(log_path)) tryCatch(.aui_sweep_stale_instances(dirname(log_path)), error = function(e) NULL)
  .claude_bg_log_event(log_path, "starting", mode = mode, nonce = nonce, port = port)
  started <- proc.time()[["elapsed"]]
  on.exit({
    stop_instance()
    final <- .aui_exit_outcome(outcome)
    exit <- .aui_exit_details(final)
    .claude_bg_log_event(log_path, final, mode = mode, nonce = nonce, port = port,
                         summary = failure_summary, reason = exit$reason,
                         exit_code = exit$exit_code, signal = exit$signal,
                         duration_ms = round(max(0, proc.time()[["elapsed"]] - started) * 1000))
  }, add = TRUE)
  tryCatch({
    spec <- readRDS(spec_path)
    launch_contract <- spec$launch_contract
    diagnostics_value <- if (!is.null(diagnostics)) {
      diagnostics
    } else if (is.list(launch_contract) &&
               identical(launch_contract$launch_contract_version, 2L)) {
      .resolve_addin_launch_contract(launch_contract)$diagnostics
    } else {
      .diagnostics_launch_from_env()
    }
    # Reads legacy `.claude_bg_*` specs and backend-prefixed ones alike.
    prefix <- .claude_bg_spec_prefix(spec)
    nonce <- nonce %||% spec[[paste0(prefix, "nonce")]]
    mode <- mode %||% spec[[paste0(prefix, "mode")]] %||% .claude_bg_mode(spec)
    # Spec 3.1: the record's backend id picks the shell backend. Claude (and
    # legacy records without an id) keep the historical argument list.
    backend_id <- spec[[paste0(prefix, "backend")]] %||% "claude"
    backend_args <- if (identical(backend_id, "claude")) list() else list(backend = backend_id)
    # Plan 210: own copy of the page assets + watch for a reinstall of the package.
    package_watch <- tryCatch(.aui_package_watch_start(
      log_path = log_path, mode = mode, nonce = nonce, port = port
    ), error = function(e) NULL)
    app <- .call_compatible_callback(.claude_chat_app, c(list(
      project = spec$project,
      options = spec$options,
      permission_mode = spec$permission_mode %||% "default",
      prewarm = isTRUE(spec$prewarm),
      models = spec$models,
      console_url = spec$console_url,
      workspace = isTRUE(spec$workspace),
      workspace_projects = spec$workspace_projects,
      lifecycle_nonce = nonce,
      lifecycle_mode = mode,
      memory_guard_config = .memory_guard_default_config(),
      diagnostics = diagnostics_value,
      launch_contract = launch_contract,
      viewer_restore_request = .viewer_restore_request_path(log_path),
      package_watch = package_watch
    ), backend_args))
    .claude_bg_log_event(log_path, "app_built", mode = mode, nonce = nonce, port = port)
    # 0.5.8.9048: main-loop stalls of 2 s or more go to `<log>.stall`
    # (R/stall-recorder.R) plus a `main_loop_stall` row in this log.
    tryCatch(.aui_stall_configure(log_path, on_stall = function(duration_ms, category) {
      .claude_bg_log_event(log_path, "main_loop_stall", mode = mode, port = port,
                           duration_ms = duration_ms, category = category)
    }), error = function(e) NULL)
    # Plan 204: what addin_status() reads; refreshed every minute, removed at exit.
    stop_instance <- .aui_instance_start_writer(.aui_instance_path(log_path), list(
      version = 1L, pid = Sys.getpid(), start_token = .aui_process_token(Sys.getpid()),
      host = host, port = as.integer(port), mode = mode,
      nonce_prefix = substr(as.character(nonce %||% ""), 1L, 8L),
      # The full nonce is what the instance's page echoes; it is required to
      # confirm the identity before a later R session reuses the Job (it is
      # already in the lifecycle log of the same private directory).
      nonce = as.character(nonce %||% ""),
      generation = spec[[paste0(prefix, "generation")]] %||% NA_integer_,
      request_key = spec[[paste0(prefix, "request_key")]] %||% NA_character_,
      request_hash = spec[[paste0(prefix, "request_hash")]] %||% NA_character_,
      package_version = as.character(utils::packageVersion("shinyAssistantUI")),
      started_at = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
      log = log_path
    ), interval = .aui_instance_refresh_secs(),
    on_tick = if (!is.null(package_watch)) package_watch$check else NULL)
    # LOCAL-011: which shinyAssistantUI this Job runs (after Shiny's "Listening on").
    tryCatch(.aui_announce_version(.aui_addin_version_info(backend_id, identical(mode, "workspace"))),
             error = function(e) NULL)
    # LOCAL-014 (9056): shiny's loop mixes seconds and milliseconds; without this an
    # idle Job used ~7 s CPU a minute. Job process only (R/addin-shiny-loop.R).
    .aui_apply_shiny_service_fix()
    result <- shiny::runApp(app, port = as.integer(port), host = host, launch.browser = FALSE)
    outcome <- "completed"
    result
  }, interrupt = function(e) {
    # RStudio's "Stop" on the Job interrupts R first.
    outcome <<- "interrupted"
    invisible(NULL)
  }, error = function(e) {
    outcome <<- "failed"
    failure_summary <<- .aui_condition_summary(e)
    .claude_bg_log_event(log_path, "failed", mode = mode, nonce = nonce,
                         port = port, condition = e, summary = failure_summary)
    stop(e)
  })
}

# Main-session shared lifecycle manager for both Chat and Workspace.
.run_claude_bg_job <- function(
    spec, host = "127.0.0.1", port = NULL, libpaths = .libPaths(),
    job_run = NULL, show_viewer = NULL,
    watch_viewer_restore = is.null(show_viewer),
    reuse_instances = is.null(job_run),
    wait_ready = .claude_wait_for_instance,
    registry = .claude_bg_registry,
    port_factory = .claude_random_port,
    nonce_factory = .claude_bg_nonce,
    log_path = NULL,
    log_path_factory = .claude_bg_log_path,
    instance_probe = .claude_bg_probe_instance,
    job_state = .claude_bg_default_job_state,
    startup_dir_factory = .claude_bg_startup_dir,
    package_identity = .claude_bg_package_identity(),
    backend = NULL) {
  stopifnot(is.environment(registry))
  # Evaluate before `show_viewer` gets its default below (lazy default argument).
  watch_viewer_restore <- isTRUE(watch_viewer_restore)
  reuse_instances <- isTRUE(reuse_instances)  # evaluated before job_run gets a default
  bg <- .claude_bg_backend(backend)
  if (!is.list(package_identity) ||
      !is.character(package_identity$path) || length(package_identity$path) != 1L ||
      is.na(package_identity$path) || !nzchar(package_identity$path) ||
      !is.character(package_identity$version) || length(package_identity$version) != 1L ||
      is.na(package_identity$version) || !nzchar(package_identity$version)) {
    stop("Invalid shinyAssistantUI package identity for background Job.", call. = FALSE)
  }
  show_viewer <- show_viewer %||% function(u) {
    rstudioapi::viewer(tryCatch(
      rstudioapi::translateLocalUrl(u, absolute = TRUE), error = function(e) u
    ))
  }
  request <- spec
  request$project <- .canonical_workspace_project(spec$project) %||% as.character(spec$project %||% "")
  request$workspace <- isTRUE(spec$workspace)
  if (request$workspace)
    request$workspace_projects <- .canonical_workspace_projects(spec$workspace_projects)
  key <- .claude_bg_registry_key(request, bg$id)
  fingerprint <- .claude_bg_request_fingerprint(request, bg$prefix)
  existing <- .claude_bg_get_record(registry, key, bg$id)
  # A synchronous re-entrant invocation must observe the transaction reservation
  # instead of allocating another generation while the first submission callback
  # is still on the stack.
  if (!is.null(existing) && identical(existing$status, "submitting")) {
    return(.claude_bg_result(
      existing, ready = FALSE, reused = TRUE, in_progress = TRUE
    ))
  }
  console_matches <- !is.null(existing) && identical(
    existing$console_url %||% NULL, request$console_url %||% NULL
  )
  matches <- !is.null(existing) && console_matches &&
    identical(existing$fingerprint, fingerprint)

  probe_record <- function(record) isTRUE(tryCatch(
    .call_compatible_callback(instance_probe, list(
      host = record$host, port = record$port,
      nonce = record$nonce, mode = record$mode
    )), warning = function(w) FALSE, error = function(e) FALSE
  ))
  open_viewer <- function(record) {
    if (isTRUE(watch_viewer_restore)) tryCatch(.install_viewer_tracker(), error = function(e) NULL)
    .viewer_restore_own(function() .call_compatible_callback(show_viewer, list(u = record$url)),
                        owner = .viewer_restore_request_path(record$log_path),
                        url = record$url, kind = "open")
    # Plan 201: if an IDE reload later leaves the Viewer blank, the Job asks for the
    # page again and this (main) session shows it; the watcher ends with the Job.
    if (isTRUE(watch_viewer_restore)) {
      tryCatch(.watch_viewer_restore(
        .viewer_restore_request_path(record$log_path), record$url,
        show = function(u) .call_compatible_callback(show_viewer, list(u = u)),
        alive = function() probe_record(record),
        # 0.5.8.9039: say so (once) when this Job stops answering.
        watchdog = .new_job_watchdog(
          read_record = function() .aui_instance_read_json(.aui_instance_path(record$log_path)),
          log_event = function(event, ...) .claude_bg_log_event(record$log_path, event, ...)
        )
      ), error = function(e) NULL)
    }
    invisible(NULL)
  }

  if (matches) {
    state <- .claude_bg_safe_job_state(existing$job_id, job_state)
    healthy <- probe_record(existing)
    # Both callbacks above are injectable and can re-enter this manager. Never
    # publish the captured record if a newer transaction replaced it meanwhile.
    if (!.claude_bg_record_current(
      registry, key, existing$generation, existing$transaction_id %||% existing$nonce
    )) {
      return(.claude_bg_result(
        existing, ready = FALSE, reused = TRUE, superseded = TRUE
      ))
    }
    if (healthy && !.claude_bg_terminal_state(state)) {
      existing$status <- "ready"
      existing$job_state <- state
      existing$last_checked_at <- Sys.time()
      assign(key, existing, envir = registry)
      open_viewer(existing)
      return(.claude_bg_result(existing, ready = TRUE, reused = TRUE))
    }
    should_wait <- !healthy && (
      .claude_bg_active_state(state) ||
        (is.na(state) && existing$status %in% c("starting", "timeout"))
    )
    if (should_wait) {
      waited <- .claude_bg_wait_result(wait_ready, existing, instance_probe, job_state)
      if (!.claude_bg_record_current(
        registry, key, existing$generation, existing$transaction_id %||% existing$nonce
      ))
        return(.claude_bg_result(existing, ready = FALSE, reused = TRUE, superseded = TRUE))
      existing$job_state <- waited$state
      existing$last_checked_at <- Sys.time()
      if (isTRUE(waited$ready)) {
        existing$status <- "ready"
        assign(key, existing, envir = registry)
        open_viewer(existing)
        return(.claude_bg_result(existing, ready = TRUE, reused = TRUE))
      }
      existing$status <- "timeout"
      assign(key, existing, envir = registry)
      .claude_bg_log_event(existing$log_path, "timeout", mode = existing$mode,
                           generation = existing$generation, nonce = existing$nonce,
                           port = existing$port, condition = waited$condition)
      stop(.claude_bg_startup_error(existing, waited$state, existing = TRUE), call. = FALSE)
    }
  }

  # Plan 204: nothing in this R session's registry (e.g. after Restart R), but a
  # Job for the same request may still be running: reuse it when its process is
  # alive and its own port answers with its identity; otherwise drop the stale
  # instance file and never reuse its old address.
  if (is.null(existing) && isTRUE(reuse_instances)) {
    found <- tryCatch(.aui_find_live_instance(
      key, .aui_raw_hash(fingerprint),
      probe = function(instance) probe_record(instance)
    ), error = function(e) NULL)
    if (is.list(found)) {
      adopted <- list(
        backend = bg$id, fingerprint = fingerprint, mode = found$mode,
        project = request$project, workspace_projects = request$workspace_projects,
        console_url = request$console_url %||% NULL,
        generation = as.integer(found$generation %||% 1L), transaction_id = found$nonce,
        nonce = found$nonce, job_id = NULL, host = found$host, port = as.integer(found$port),
        url = sprintf("http://%s:%d", found$host, as.integer(found$port)),
        script = NULL, spec_path = NULL, log_path = found$log, startup_dir = NULL,
        status = "ready", job_state = NA_character_,
        created_at = Sys.time(), last_checked_at = Sys.time()
      )
      assign(key, adopted, envir = registry)
      .claude_bg_log_event(adopted$log_path, "adopted", mode = adopted$mode,
                           generation = adopted$generation, port = adopted$port)
      open_viewer(adopted)
      return(.claude_bg_result(adopted, ready = TRUE, reused = TRUE))
    }
  }

  previous <- existing
  generation <- if (!is.null(existing)) as.integer(existing$generation) + 1L else 1L
  mode <- .claude_bg_mode(request)
  transaction_id <- paste0("txn-", .claude_bg_nonce())
  # Publish a callback-free reservation before invoking any injectable allocator,
  # logger factory, Job submitter, or state provider. It is rolled back only when
  # this exact transaction still owns the key.
  record <- list(
    backend = bg$id,
    fingerprint = fingerprint, mode = mode, project = request$project,
    workspace_projects = request$workspace_projects,
    console_url = request$console_url %||% NULL,
    generation = generation, transaction_id = transaction_id,
    nonce = transaction_id, job_id = NULL,
    host = host, port = 0L, url = "",
    script = NULL, spec_path = NULL, log_path = NULL, startup_dir = NULL,
    status = "submitting", job_state = NA_character_,
    created_at = Sys.time(), last_checked_at = Sys.time()
  )
  assign(key, record, envir = registry)
  rollback <- function() {
    if (!.claude_bg_record_current(registry, key, generation, transaction_id))
      return(invisible(FALSE))
    if (!is.null(previous)) assign(key, previous, envir = registry)
    else if (exists(key, envir = registry, inherits = FALSE))
      rm(list = key, envir = registry)
    invisible(TRUE)
  }

  startup_value <- NULL
  prepared <- tryCatch({
    port_value <- as.integer(port %||% .call_compatible_callback(port_factory, list()))
    nonce_value <- as.character(.call_compatible_callback(nonce_factory, list()))[[1L]]
    startup_root <- .claude_bg_startup_root(request$project)
    startup_value <- .call_compatible_callback(startup_dir_factory, list(
      nonce = nonce_value, root = startup_root, project = request$project,
      generation = generation, transaction_id = transaction_id, spec = request
    ))
    startup_value <- normalizePath(as.character(startup_value)[[1L]],
                                   winslash = "/", mustWork = TRUE)
    if (.claude_bg_path_within(startup_value, request$project)) {
      stop("Background-Job startup directory must be outside the project.", call. = FALSE)
    }
    url_value <- sprintf("http://%s:%d", host, port_value)
    log_value <- log_path
    if (is.null(log_value)) {
      log_value <- .call_compatible_callback(log_path_factory, list(
        spec = request, port = port_value, nonce = nonce_value,
        generation = generation, backend = bg$id
      ))
    }
    log_value <- as.character(log_value)[[1L]]
    # Plan 204: the port is recorded before the Job is submitted, so a port the
    # Viewer points at can always be traced to the launch that got it.
    .claude_bg_log_event(log_value, "port_allocated", mode = mode, generation = generation,
                         port = port_value)
    spec_value <- tempfile("claude-addin-spec-", fileext = ".rds")
    script_value <- tempfile("claude-addin-job-", fileext = ".R")
    # Field names come from the backend (Claude: the historical `.claude_bg_*`).
    # `<prefix>backend` is new; readers look fields up by name, so older readers
    # simply ignore it (and the Job pins this exact package path + version).
    field <- function(name) paste0(bg$prefix, name)
    materialized <- request
    materialized[[field("nonce")]] <- nonce_value
    materialized[[field("mode")]] <- mode
    materialized[[field("generation")]] <- generation
    materialized[[field("log_path")]] <- log_value
    materialized[[field("startup_dir")]] <- startup_value
    materialized[[field("package_path")]] <- as.character(package_identity$path)[[1L]]
    materialized[[field("package_version")]] <- as.character(package_identity$version)[[1L]]
    materialized[[field("backend")]] <- bg$id
    # Plan 204: lets a later R session find this Job again from its instance file.
    materialized[[field("request_key")]] <- key
    materialized[[field("request_hash")]] <- .aui_raw_hash(fingerprint)
    saveRDS(materialized, spec_value)
    writeLines(.claude_bg_launch_script(
      spec_value, port_value, host, libpaths,
      log_path = log_value, nonce = nonce_value, mode = mode,
      package_path = materialized[[field("package_path")]],
      package_version = materialized[[field("package_version")]],
      startup_dir = startup_value
    ), script_value)
    list(
      port = port_value, nonce = nonce_value, url = url_value,
      log_path = log_value, spec_path = spec_value, script = script_value,
      startup_dir = startup_value
    )
  }, error = function(e) {
    .claude_bg_remove_startup_dir(startup_value)
    rollback()
    stop(e)
  })
  if (!.claude_bg_record_current(registry, key, generation, transaction_id)) {
    unlink(c(prepared$spec_path, prepared$script))
    .claude_bg_remove_startup_dir(prepared$startup_dir)
    return(.claude_bg_result(
      record, ready = FALSE, reused = FALSE, superseded = TRUE
    ))
  }
  record$port <- prepared$port
  record$nonce <- prepared$nonce
  record$url <- prepared$url
  record$log_path <- prepared$log_path
  record$spec_path <- prepared$spec_path
  record$script <- prepared$script
  record$startup_dir <- prepared$startup_dir
  assign(key, record, envir = registry)

  job_run <- job_run %||% function(path, name, workingDir) {
    tryCatch(
      rstudioapi::jobRunScript(path, name = name, workingDir = workingDir),
      error = function(e) stop(
        "Could not start an RStudio/Positron background job: ", conditionMessage(e),
        "\nUse `background = FALSE` for the classic gadget instead.", call. = FALSE
      )
    )
  }
  job_name <- as.character(request$job_name %||% if (mode == "workspace") {
    "Claude Workspace"
  } else {
    "Claude Code Chat"
  })[[1L]]

  launch_started <- proc.time()[["elapsed"]]
  launch_duration_ms <- function() {
    value <- (proc.time()[["elapsed"]] - launch_started) * 1000
    if (!is.finite(value) || value < 0) value <- 0
    as.numeric(min(2^53 - 1, round(value)))
  }
  .claude_bg_log_event(record$log_path, "submitting", mode = mode,
                       generation = generation, nonce = record$nonce,
                       port = record$port)
  job_id <- tryCatch(
    .call_compatible_callback(job_run, list(
      path = record$script, name = job_name, workingDir = record$startup_dir
    )),
    error = function(e) {
      .claude_bg_log_event(record$log_path, "submission_failed", mode = mode,
                           generation = generation, nonce = record$nonce,
                           port = record$port, condition = e,
                           duration_ms = launch_duration_ms())
      rollback()
      unlink(c(record$spec_path, record$script))
      .claude_bg_remove_startup_dir(record$startup_dir)
      stop(e)
    }
  )
  if (!.claude_bg_record_current(registry, key, generation, transaction_id)) {
    return(.claude_bg_result(
      record, ready = FALSE, reused = FALSE, superseded = TRUE
    ))
  }
  if (!is.null(job_id) && length(job_id)) {
    job_id <- as.character(job_id[[1L]])
    if (is.na(job_id) || !nzchar(job_id)) job_id <- NULL
  } else job_id <- NULL
  record$job_id <- job_id
  record$status <- "starting"
  record$job_state <- .claude_bg_safe_job_state(job_id, job_state)
  record$last_checked_at <- Sys.time()
  if (!.claude_bg_record_current(registry, key, generation, transaction_id)) {
    return(.claude_bg_result(
      record, ready = FALSE, reused = FALSE, superseded = TRUE
    ))
  }
  assign(key, record, envir = registry)
  .claude_bg_log_event(record$log_path, "starting", mode = mode,
                       generation = generation, nonce = record$nonce,
                       port = record$port)

  waited <- .claude_bg_wait_result(wait_ready, record, instance_probe, job_state)
  if (!.claude_bg_record_current(registry, key, generation, transaction_id))
    return(.claude_bg_result(record, ready = FALSE, reused = FALSE, superseded = TRUE))
  record$job_state <- waited$state
  record$last_checked_at <- Sys.time()
  if (isTRUE(waited$ready)) {
    record$status <- "ready"
    assign(key, record, envir = registry)
    .claude_bg_log_event(record$log_path, "ready", mode = mode,
                         generation = generation, nonce = record$nonce,
                         port = record$port, duration_ms = launch_duration_ms())
    open_viewer(record)
    return(.claude_bg_result(record, ready = TRUE, reused = FALSE))
  }

  record$status <- "timeout"
  assign(key, record, envir = registry)
  .claude_bg_log_event(record$log_path, "timeout", mode = mode,
                       generation = generation, nonce = record$nonce,
                       port = record$port, condition = waited$condition,
                       duration_ms = launch_duration_ms())
  stop(.claude_bg_startup_error(record, waited$state, existing = FALSE), call. = FALSE)
}

#' Open a Claude Code chat inside RStudio
#'
#' Launches the shinyAssistantUI chat (backed by ClaudeAgentSDK) in the RStudio Viewer pane or a
#' dialog, rooted at the current project so Claude's agentic tools (Read/Edit/Bash/Grep) act on
#' your project files. The active editor file and any selection are sampled again for each new
#' prompt (rather than frozen at startup); the composer can hide selection text while keeping the
#' active-file reference, so you can ask "explain this" / "refactor the selection".
#'
#' Thread history is stored in `~/.claude_addin_session_map.rds` (user home, not the project),
#' so conversations persist across project switches and RStudio restarts.
#'
#' Registered as the RStudio addin **"Claude Code Chat"**; also callable programmatically.
#'
#' @param project Project root (Claude's working directory). Defaults to the active RStudio
#'   project, else [getwd()].
#' @param viewer Where to show the gadget: `"pane"` (Viewer pane, default), `"dialog"`, or
#'   `"browser"`. Forced to `"browser"` when not running in RStudio.
#' @param permission_mode Claude tool-use permission policy:
#'   \describe{
#'     \item{`"default"`}{File edits and shell commands require per-action approval via the
#'       in-chat approval card (safest — recommended for shared/production projects).}
#'     \item{`"plan"`}{Read-only analysis and planning; edits are not permitted.}
#'     \item{`"acceptEdits"`}{File edits are auto-approved; shell commands still prompt.}
#'     \item{`"bypassPermissions"`}{All tool calls run without prompts (fastest, use with care).}
#'   }
#'   Ignored when `options` is supplied directly.
#' @param prewarm Logical (default `TRUE`). Pre-connect the Claude CLI after the
#'   interface mounts so the first message does not pay the cold-start cost (see
#'   [assistantUIServer()]). A visible warming indicator remains until initialization
#'   completes. Set `FALSE` to defer connecting until the first message.
#' @param models Optional character vector of model names/aliases to offer in the Settings
#'   "Model" selector (e.g. `c("sonnet", "opus")`). A "Default" option is always prepended.
#'   Omit to offer the models the Claude CLI reports once it is connected (the built-in
#'   tiers Default/Haiku/Sonnet/Opus are shown until then, or if the CLI reports none);
#'   a list given here always wins over the CLI's. Switching is a live `set_model`
#'   (no reconnect).
#' @param options Optional [ClaudeAgentSDK::ClaudeAgentOptions] to fully override all defaults.
#' @param background Logical (default `TRUE`). Run the chat as an RStudio/Positron
#'   **background job** (via [rstudioapi::jobRunScript()]) shown in the Viewer, so the R console
#'   stays free while you chat. IDE integration (editor context, open-file, Files pane, markers,
#'   save-before-edit) still works from the job via child-process `rstudioapi`. Falls back to the
#'   classic blocking gadget when background jobs aren't available (e.g. plain R / browser). Set
#'   `FALSE` to force the classic gadget.
#' @section Idle Claude Code processes:
#' A conversation's Claude Code process is closed after
#' `getOption("shinyAssistantUI.cli_idle_minutes", 30)` minutes without
#' activity (`0` turns this off); the next message resumes the conversation.
#' It is never closed while a reply runs, an approval waits, or the process
#' still has unattended work: background shells and monitors, background
#' subagents, or jobs scheduled with `CronCreate`, `/loop` or `ScheduleWakeup`
#' (counted until deleted, until a one-shot job's time, or for
#' `getOption("shinyAssistantUI.cli_idle_schedule_max_days", 7)` days).
#' @return Invisibly, the result of [shiny::runGadget()].
#' @export
#' @examples
#' \dontrun{
#'   # From the RStudio Addins menu: "Claude Code Chat", or:
#'   claude_addin()
#'   claude_addin(permission_mode = "acceptEdits")   # auto-approve file edits
#'   claude_addin(viewer = "dialog")                 # floating dialog instead of pane
#' }
claude_addin <- function(project         = NULL,
                         viewer          = c("pane", "dialog", "browser"),
                         permission_mode = c("default", "plan", "acceptEdits", "bypassPermissions"),
                         prewarm         = TRUE,
                         models          = NULL,
                         options         = NULL,
                         background      = TRUE) {
  .launch_claude_addin(
    project = project,
    viewer = match.arg(viewer),
    permission_mode = match.arg(permission_mode),
    prewarm = prewarm,
    models = models,
    options = options,
    background = background
  )
}

#' Open a multi-project Claude Workspace inside RStudio
#'
#' Launches the same Claude Code chat core as [claude_addin()] in workspace mode.
#' Sessions are grouped and routed by project, and up to four different threads
#' may run concurrently. Existing saved projects are included automatically.
#'
#' @inheritParams claude_addin
#' @param projects Optional character vector of additional project directories.
#'   Paths are canonicalized and deduplicated; missing paths remain registered
#'   but are not queried until they become available.
#' @return Invisibly, the result of [shiny::runGadget()] or the background-job
#'   launcher metadata.
#' @export
#' @examples
#' \dontrun{
#'   claude_workspace_addin()
#'   claude_workspace_addin(projects = c("~/project-a", "~/project-b"))
#' }
claude_workspace_addin <- function(
    project = NULL,
    projects = NULL,
    viewer = c("pane", "dialog", "browser"),
    permission_mode = c("default", "plan", "acceptEdits", "bypassPermissions"),
    prewarm = TRUE,
    models = NULL,
    options = NULL,
    background = TRUE) {
  .launch_claude_addin(
    project = project,
    viewer = match.arg(viewer),
    permission_mode = match.arg(permission_mode),
    prewarm = prewarm,
    models = models,
    options = options,
    background = background,
    workspace = TRUE,
    projects = projects
  )
}

.launch_claude_addin <- function(project, viewer, permission_mode, prewarm,
                                 models, options, background, workspace = FALSE,
                                 projects = NULL, backend = "claude") {
  backend <- match.arg(backend, c("claude", "kiro"))
  is_claude <- identical(backend, "claude")
  title <- if (is_claude) {
    if (isTRUE(workspace)) "Claude Workspace" else "Claude Code"
  } else {
    if (isTRUE(workspace)) "Kiro Workspace" else "Kiro Chat"
  }
  project <- project %||% .addin_project()
  in_rstudio <- requireNamespace("rstudioapi", quietly = TRUE) &&
    isTRUE(tryCatch(rstudioapi::isAvailable(child_ok = TRUE), error = function(e) FALSE))
  # Plan 176: merge old-file drift before reading launch settings (no pin: the
  # main session follows layout.json; only app processes pin).
  .aui_storage_startup(pin = FALSE)
  .migrate_addin_settings()
  if (!is_claude) permission_mode <- .kiro_resolve_permission_mode(permission_mode)
  launch_document <- .read_addin_settings_document()
  launch_contract <- .capture_addin_launch_contract(
    launch_document$settings,
    launch_document$revisions %||% setNames(as.list(rep(0, 9)), .addin_settings_fields())
  )

  can_background <- isTRUE(background) && in_rstudio &&
    ("jobRunScript" %in% getNamespaceExports("rstudioapi"))
  if (can_background) {
    # One main-session run_r endpoint is shared by every Chat/Workspace Job.
    # Ensuring it is idempotent prevents a healthy reopen from invalidating the
    # socket still used by an existing background app.
    console_url <- .addin_ensure_r_console_server(envir = globalenv())
    spec <- list(
      project = project,
      options = options,
      permission_mode = permission_mode,
      prewarm = prewarm,
      models = models,
      console_url = console_url,
      workspace = isTRUE(workspace),
      workspace_projects = projects,
      launch_contract = launch_contract,
      job_name = if (!is_claude) title else if (isTRUE(workspace)) "Claude Workspace" else "Claude Code Chat"
    )
    if (!is_claude) {
      # Backend-aware Job record (`.kiro_bg_*`, key `kiro::mode::project`).
      return(invisible(.run_claude_bg_job(spec, backend = .kiro_backend_static())))
    }
    return(invisible(.run_claude_bg_job(spec)))
  }

  app_args <- list(
    project,
    options = options,
    permission_mode = permission_mode,
    prewarm = prewarm,
    models = models,
    workspace = workspace,
    workspace_projects = projects,
    launch_contract = launch_contract
  )
  if (!is_claude) app_args$backend <- backend
  app_args$viewer_pane <- in_rstudio && identical(viewer, "pane")
  app <- do.call(.claude_chat_app, app_args)
  # The foreground app pinned the layout in this (long-lived) session; release
  # it when the gadget ends so later launches follow layout.json.
  on.exit(.aui_storage_unpin(), add = TRUE)
  viewer_function <- if (!in_rstudio) {
    shiny::browserViewer()
  } else {
    switch(
      viewer,
      pane = shiny::paneViewer(minHeight = 600),
      dialog = shiny::dialogViewer(
        title,
        width = 1000,
        height = 800
      ),
      browser = shiny::browserViewer()
    )
  }
  invisible(.run_claude_gadget(app, viewer_function))
}

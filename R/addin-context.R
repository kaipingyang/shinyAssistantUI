# RStudio addin — IDE/editor context & file navigation helpers
# 从 addin.R 拆出（Plan 16 Phase 2，行为不变）：相对路径、在编辑器打开文件、
# 活动编辑器上下文采样、上下文文本拼接。`%||%` 见 handlers.R。

# 绝对路径 → 相对项目根(fixed=TRUE 避免正则/Windows 元字符问题;项目外则保留绝对)。
.rel_path <- function(path, project) {
  if (is.null(path) || !nzchar(path) || is.null(project) || !nzchar(project)) return(path)
  p  <- tryCatch(normalizePath(path, mustWork = FALSE),    error = function(e) path)
  pr <- tryCatch(normalizePath(project, mustWork = FALSE), error = function(e) project)
  pr_slash <- if (endsWith(pr, .Platform$file.sep)) pr else paste0(pr, .Platform$file.sep)
  if (startsWith(p, pr_slash)) substring(p, nchar(pr_slash) + 1L) else p
}

# 活动编辑器上下文:list(path, rel, selection, first_line, last_line) 或 NULL。全程 guard。
# 解析点击的文件引用。先走 cwd/显式路径快路径；裸名 miss 后只读取已经热过的
# workspace memo（peek 不得触发索引构建），唯一 basename 命中才使用。
.addin_resolve_file_path <- function(path, project = NULL, workspace_index_peek = NULL) {
  stall_token <- .aui_stall_enter("file_reference")  # 0.5.8.9048 stall recorder
  on.exit(.aui_stall_leave(stall_token), add = TRUE)
  if (!is.character(path) || length(path) != 1L || is.na(path) || !nzchar(path)) return(NULL)
  path_slashes <- gsub("\\\\", "/", path)
  if (startsWith(path_slashes, "~/")) path_slashes <- path.expand(path_slashes)
  openable <- function(candidate) isTRUE(file_test("-f", candidate)) && file.access(candidate, 4L) == 0L
  is_absolute <- startsWith(path_slashes, "/") || grepl("^[A-Za-z]:", path_slashes)
  project_norm <- NULL
  project_prefix <- NULL
  if (!is.null(project) && nzchar(project)) {
    project_norm <- tryCatch(normalizePath(project, winslash = "/", mustWork = FALSE),
                             error = function(e) project)
    project_prefix <- paste0(sub("/+$", "", project_norm), "/")
  }

  candidate <- path_slashes
  if (!is_absolute && !is.null(project_norm)) candidate <- file.path(project, path_slashes)
  candidate <- tryCatch(normalizePath(candidate, winslash = "/", mustWork = FALSE),
                        error = function(e) candidate)
  candidate_inside <- is.null(project_norm) || startsWith(candidate, project_prefix)
  if ((is_absolute || candidate_inside) && openable(candidate)) return(candidate)

  # Claude有时在cwd已经是ERP时仍输出ERP/file。direct cwd/DemoProj/file不存在时，
  # 仅允许剥掉一个与cwd basename精确相同的首段；真实cwd/DemoProj/file始终由上面的
  # direct candidate优先。所有相对候选都必须normalize后留在cwd内，避免..或symlink越界。
  if (!is_absolute && !is.null(project_norm)) {
    cwd_prefix <- paste0(basename(sub("/+$", "", project_norm)), "/")
    if (nzchar(cwd_prefix) && startsWith(path_slashes, cwd_prefix)) {
      stripped <- substring(path_slashes, nchar(cwd_prefix) + 1L)
      if (nzchar(stripped)) {
        fallback <- file.path(project, stripped)
        fallback <- tryCatch(normalizePath(fallback, winslash = "/", mustWork = FALSE),
                             error = function(e) fallback)
        if (startsWith(fallback, project_prefix) && openable(fallback)) return(fallback)
      }
    }
  }

  is_bare <- !is_absolute && !grepl("/", path_slashes, fixed = TRUE)
  if (!is_bare || is.null(project) || !is.function(workspace_index_peek)) return(NULL)
  index <- tryCatch(workspace_index_peek(), error = function(e) NULL)
  if (!is.list(index)) return(NULL)
  hits <- Filter(function(x) {
    is.list(x) && identical(x$kind, "file") && is.character(x$path) &&
      length(x$path) == 1L && nzchar(x$path) &&
      identical(basename(gsub("\\\\", "/", x$path)), path) &&
      !startsWith(x$path, "/") && !grepl("^[A-Za-z]:|^\\.\\.(?:[/\\\\]|$)", x$path)
  }, index)
  if (length(hits) != 1L) return(NULL)

  resolved <- file.path(project, hits[[1L]]$path)
  resolved <- tryCatch(normalizePath(resolved, winslash = "/", mustWork = FALSE),
                       error = function(e) resolved)
  project_norm <- tryCatch(normalizePath(project, winslash = "/", mustWork = FALSE),
                           error = function(e) project)
  project_prefix <- paste0(sub("/+$", "", project_norm), "/")
  if (!startsWith(resolved, project_prefix) || !openable(resolved)) return(NULL)
  resolved
}

# 0.5.8.9046: an inline folder candidate. Same rules as the page's `parseDirRef()`:
# ends with "/" (`R/`, `~/runs/old/`), or absolute / `~/` with no extension in the
# last segment (`/tmp/build`, `~/.config`). Globs, variables, `..`, `//` are refused.
.addin_dir_ref_shape <- function(path) {
  if (!is.character(path) || length(path) != 1L || is.na(path)) return(FALSE)
  path <- trimws(path)
  n <- nchar(path)
  if (n < 2L || n > 200L) return(FALSE)
  if (grepl("[[:space:]`'\"()<>*?{}$|;&,=:\\\\[]|\\]", path) || grepl("//", path, fixed = TRUE)) return(FALSE)
  if (!grepl("/", path, fixed = TRUE) || path %in% c("./", "../")) return(FALSE)
  if (any(strsplit(path, "/", fixed = TRUE)[[1L]] == "..")) return(FALSE)
  if (endsWith(path, "/")) return(TRUE)
  if (!startsWith(path, "/") && !startsWith(path, "~/")) return(FALSE)
  base <- sub("^.*/", "", path)
  nzchar(base) && !grepl(".", substring(base, 2L), fixed = TRUE)
}

# 0.5.8.9046: confirm a folder reference with stat only (the folder is never listed).
# `~/` expands; a relative folder must stay inside `project` after normalising
# (symlinks followed); absolute folders may be anywhere. Folders that hold
# credentials (`.file_preview_sensitive()`: .ssh, .gnupg, .aws, ...) are refused.
.addin_resolve_dir_path <- function(path, project = NULL) {
  if (!.addin_dir_ref_shape(path)) return(NULL)
  path_slashes <- gsub("\\\\", "/", trimws(path))
  if (startsWith(path_slashes, "~/")) path_slashes <- path.expand(path_slashes)
  is_absolute <- startsWith(path_slashes, "/") || grepl("^[A-Za-z]:", path_slashes)
  candidate <- path_slashes
  if (!is_absolute) {
    if (is.null(project) || !nzchar(project)) return(NULL)
    candidate <- file.path(project, path_slashes)
  }
  candidate <- sub("(.)/+$", "\\1", candidate)
  if (!isTRUE(dir.exists(candidate))) return(NULL)
  real <- tryCatch(normalizePath(candidate, winslash = "/", mustWork = TRUE), error = function(e) NULL)
  if (is.null(real)) return(NULL)
  if (!is_absolute) {
    root <- tryCatch(normalizePath(project, winslash = "/", mustWork = TRUE), error = function(e) NULL)
    if (is.null(root)) return(NULL)
    root <- sub("(.)/+$", "\\1", root)
    if (!identical(real, root) && !startsWith(real, paste0(sub("/+$", "", root), "/"))) return(NULL)
  }
  if (file.access(real, 4L) != 0L || file.access(real, 1L) != 0L) return(NULL)
  if (.file_preview_sensitive(paste0(sub("/+$", "", real), "/"))) return(NULL)
  real
}

# 0.5.8.9046: an inline reference as a file first (unchanged rules), then as a folder.
.addin_resolve_reference <- function(path, project = NULL, workspace_index_peek = NULL) {
  .addin_resolve_file_path(path, project, workspace_index_peek) %||%
    .addin_resolve_dir_path(path, project)
}

# 点击文件引用 / Claude 编辑后揭示 → 在 RStudio 编辑器打开。
# RStudio 可用性已在 addin 启动时计算为 native_picker；这里不再为每次点击重复 RPC。
.addin_open_file <- function(path, line = NULL, project = NULL, workspace_index_peek = NULL,
                             focus = TRUE) {
  if (!requireNamespace("rstudioapi", quietly = TRUE)) {
    shiny::showNotification("File navigation requires rstudioapi.", type = "error")
    return(invisible(FALSE))
  }
  abs_path <- .addin_resolve_file_path(path, project, workspace_index_peek)
  if (is.null(abs_path)) {
    shiny::showNotification(paste0("Unable to locate file: ", path, ". Use an explicit existing path."),
                            type = "warning")
    return(invisible(FALSE))
  }

  ln <- suppressWarnings(as.integer(line))
  if (length(ln) != 1L || is.na(ln) || ln < 1L) ln <- -1L
  # Automatic reveal (focus = FALSE) is skipped while the IDE is slow and waits
  # at most the bounded time; a click keeps rstudioapi's own timeout.
  if (!isTRUE(focus) && .addin_ide_in_job()) {
    if (.addin_ide_slow()) return(invisible(FALSE))
    old_timeout <- options(rstudioapi.remote.timeout = .addin_ide_timeout_secs())
    on.exit(options(old_timeout), add = TRUE)
  }
  if (!isTRUE(focus) && ln < 0L) {
    # Automatic reveal (not a click): bounded wait, see R/addin-ide-ipc.R.
    current <- .addin_ide_call("ide_reveal_context",
                               function() rstudioapi::getSourceEditorContext()$path)
    if (!is.null(current) && nzchar(current)) {
      current_norm <- tryCatch(normalizePath(current, winslash = "/", mustWork = FALSE),
                               error = function(e) current)
      if (identical(current_norm, abs_path)) return(invisible(TRUE))
    }
  }
  # The file can vanish between resolving and opening; never send RStudio a path it
  # cannot open (it shows "Error navigating to ...: No such file or directory").
  if (!isTRUE(file_test("-f", abs_path))) {
    shiny::showNotification(paste0("Unable to locate file: ", path, ". Use an explicit existing path."),
                            type = "warning")
    return(invisible(FALSE))
  }
  ok <- tryCatch({
    result <- .aui_timed("ide_navigate", rstudioapi::navigateToFile(abs_path, line = ln))
    if (identical(result, FALSE)) {
      shiny::showNotification("The editor did not accept file navigation.", type = "error")
      FALSE
    } else TRUE
  }, error = function(e) {
    shiny::showNotification(paste0("Unable to open file: ", conditionMessage(e)), type = "error")
    FALSE
  })
  invisible(ok)
}

# 编辑前保存：判定活动文档是否该保存。有路径 + 有 doc id → 返回 id；untitled（无路径）→ NULL
# （不保存，避免 documentSave 弹"另存为"阻塞 gadget）。纯函数，便于单测。
.addin_savable_doc_id <- function(ctx) {
  if (is.null(ctx)) return(NULL)
  path <- tryCatch(ctx$path, error = function(e) "")
  if (is.null(path) || !nzchar(path)) return(NULL)
  id <- tryCatch(ctx$id, error = function(e) NULL)
  if (is.null(id) || !nzchar(id %||% "")) return(NULL)
  id
}

# 提交前保存活动编辑器文档（有路径的），让 Claude 的 Edit/Write 基于最新已保存内容、
# 且不丢用户未保存改动。untitled 脚本跳过。全程 guard，非 RStudio 为 no-op。
# 0.5.8.9056: the addin's provider is `.addin_ide_context_provider()` (one
# editor-context round trip per send, bounded wait); this stays for direct callers.
.addin_save_dirty_docs <- function() {
  if (!requireNamespace("rstudioapi", quietly = TRUE) ||
      !.addin_ide_available(bounded = TRUE)) return(invisible(NULL))
  ctx <- .addin_ide_call("ide_context", function() rstudioapi::getSourceEditorContext())
  .addin_save_doc_if_dirty(ctx)
  invisible(NULL)
}

# 无选区时的光标上下文：取 contents 中光标行 ±radius 的窗口。纯函数，便于单测。
.addin_cursor_window <- function(contents, row, radius = 10L) {
  if (!length(contents)) return(NULL)
  row <- suppressWarnings(as.integer(row))
  if (length(row) != 1L || is.na(row)) return(NULL)
  n <- length(contents)
  row <- max(1L, min(row, n))
  lo <- max(1L, row - as.integer(radius))
  hi <- min(n, row + as.integer(radius))
  list(start_line = lo, end_line = hi, cursor_line = row,
       text = paste(contents[lo:hi], collapse = "\n"))
}

# 只采样第一段 selection，确保文本与行范围属于同一个选区。
.addin_editor_context <- function(project = NULL) {
  if (!requireNamespace("rstudioapi", quietly = TRUE) ||
      !.addin_ide_available(bounded = TRUE)) return(NULL)
  ctx <- .addin_ide_call("ide_context", function() rstudioapi::getSourceEditorContext())
  .addin_editor_context_from(ctx, project)
}

# Build the context from one `getSourceEditorContext()` reply.
.addin_editor_context_from <- function(ctx, project = NULL) {
  if (is.null(ctx)) return(NULL)
  path <- tryCatch(ctx$path, error = function(e) "")
  if (is.null(path) || !nzchar(path)) path <- NULL
  ranges <- tryCatch(ctx$selection, error = function(e) NULL)
  sel <- ""; a <- NULL; b <- NULL
  if (length(ranges)) {
    first <- ranges[[1L]]
    sel <- tryCatch(first$text %||% "", error = function(e) "")
    rg <- tryCatch(first$range, error = function(e) NULL)
    if (!is.null(rg)) { a <- tryCatch(rg$start[[1]], error = function(e) NULL)
                        b <- tryCatch(rg$end[[1]],   error = function(e) NULL) }
  }
  if (is.null(path) && !nzchar(sel)) return(NULL)
  # 无选区时补光标位置 + 周围窗口，让"这里是啥/解释一下"在未选中时也有定位。
  cursor <- NULL
  if (!nzchar(sel) && !is.null(a)) {
    contents <- tryCatch(ctx$contents, error = function(e) NULL)
    if (length(contents)) cursor <- .addin_cursor_window(contents, a, radius = 10L)
  }
  list(path = path, rel = if (!is.null(path)) .rel_path(path, project) else NULL,
       selection = if (nzchar(sel)) sel else NULL, first_line = a, last_line = b,
       cursor_line = if (!is.null(cursor)) cursor$cursor_line else NULL,
       cursor_text = if (!is.null(cursor)) cursor$text else NULL,
       cursor_start = if (!is.null(cursor)) cursor$start_line else NULL,
       cursor_end = if (!is.null(cursor)) cursor$end_line else NULL)
}

# 纯函数:把编辑器上下文拼成要 append 到 Claude Code 预设提示词的文本。
# selection 截断到 ~4000 字符,避免提示词膨胀。
.addin_context_text <- function(ctx, project) {
  lines <- c(paste0("You are assisting a user inside the RStudio IDE.",
                    " Project root (your working directory): ", project, "."))
  if (!is.null(ctx)) {
    if (!is.null(ctx$rel))
      lines <- c(lines, paste0("The user's active editor file is `", ctx$rel, "`."))
    if (!is.null(ctx$selection)) {
      sel <- ctx$selection
      if (nchar(sel) > 4000L) sel <- paste0(substr(sel, 1L, 4000L), "\n... (truncated)")
      loc <- if (!is.null(ctx$first_line) && !is.null(ctx$last_line))
        paste0(" (lines ", ctx$first_line, "-", ctx$last_line, ")") else ""
      lines <- c(lines,
                 paste0("They have selected this code", loc, ":\n```\n", sel, "\n```"))
    }
  }
  lines <- c(lines,
             paste0("Use your file tools (Read/Edit/Bash/Grep) on the project as needed;",
                    " prefer paths relative to the project root."))
  paste(lines, collapse = "\n")
}

# Plan 167: whenever Claude needs the user's input or decision, it should use the
# interactive cards instead of a plain-text question. PURE.
.addin_ui_first_guidance <- function(form_available = TRUE) {
  lines <- "Asking the user: whenever you need the user's input, a decision, a confirmation, or want them to choose between your proposals, ask through the UI instead of writing a plain-text question and stopping."
  if (isTRUE(form_available)) {
    lines <- c(lines,
      "- Use AskUserQuestion for 1-2 single-choice questions with 2 to at most 4 options each, such as a quick confirmation or picking one of your proposals. Mark your recommendation in the option label or description.",
      "- Use AskUserForm for everything else: 3 or more questions at once, any question that needs multiple selection or more than 4 options, and any text, numbers, dates or required fields. Pre-fill `default` with your best guess and list the full set of options rather than merging them into groups.",
      "- If AskUserForm returns submitted=false, do not proceed with the action that needed it."
    )
  } else {
    lines <- c(lines,
      "- Use AskUserQuestion for every question: at most 4 questions per call with 2-4 choices each. Split larger sets across calls, pick the most useful options when there are more than 4, and rely on its Other answer for free text or numbers. Mark your recommendation in the option label or description."
    )
  }
  lines <- c(lines,
    "- Do not use these tools for tool permissions; those prompts appear automatically.",
    "- Only fall back to a plain-text question when the answer cannot be expressed through these cards."
  )
  paste(lines, collapse = "\n")
}

# Append text to a system prompt without replacing it; idempotent. PURE.
.addin_append_system_prompt <- function(system_prompt, text) {
  if (!is.character(text) || length(text) != 1L || !nzchar(text)) return(system_prompt)
  join <- function(base) {
    base <- if (is.character(base) && length(base) == 1L && !is.na(base)) base else ""
    if (nzchar(base) && grepl(text, base, fixed = TRUE)) return(base)
    if (nzchar(base)) paste0(base, "\n\n", text) else text
  }
  if (is.null(system_prompt)) {
    if (!requireNamespace("ClaudeAgentSDK", quietly = TRUE)) return(text)
    return(ClaudeAgentSDK::SystemPromptPreset(append = text))
  }
  if (inherits(system_prompt, "SystemPromptPreset")) {
    system_prompt$append <- join(system_prompt$append)
    return(system_prompt)
  }
  if (is.character(system_prompt) && length(system_prompt) == 1L) return(join(system_prompt))
  system_prompt
}

# 0.5.8.9046: `resolved` relative to `project` ("" for the project itself), or NULL
# outside it. Both sides are normalised so a symlinked project still matches.
.dir_reference_project_path <- function(resolved, project) {
  if (is.null(project) || !is.character(project) || length(project) != 1L || !nzchar(project)) return(NULL)
  root <- tryCatch(normalizePath(project, winslash = "/", mustWork = TRUE), error = function(e) NULL)
  if (is.null(root)) return(NULL)
  root <- sub("/+$", "", root)
  real <- sub("/+$", "", resolved)
  if (identical(real, root)) return("")
  if (!startsWith(real, paste0(root, "/"))) return(NULL)
  substring(real, nchar(root) + 2L)
}

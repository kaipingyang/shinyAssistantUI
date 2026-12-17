#' Declare how a tool call's arguments are rendered in the chat card
#'
#' Builds the `argsView` tool-call annotation that tells the widget how to render
#' a tool call's **arguments** (the region an approver reads), instead of the raw
#' JSON fallback. This is the server-side (R) extension point for tools whose
#' semantics only the author knows — primarily [ellmer::tool()] tools (whose
#' `annotations` are forwarded automatically by [make_ellmer_handler()]) and any
#' custom `handler` that emits `on_tool_call(annotations = ...)`.
#'
#' Claude Code's fixed built-in tools (`Bash`, `Edit`, `Write`, `run_r`, ...) are
#' rendered by built-in rules on the client and do **not** need this.
#'
#' The return value is a plain list; merge it into a tool call's annotations, e.g.
#' `on_tool_call(id, name, args, annotations = assistant_tool_view("code",
#' field = "code", lang = "r"))`, or `c(other_annotations, assistant_tool_view(...))`.
#'
#' @param kind The view kind: `"code"` (syntax-highlighted code block) or
#'   `"diff"` (old/new unified diff).
#' @param field For `kind = "code"`: the argument name holding the code string.
#'   Defaults to `"code"` on the client when omitted.
#' @param lang For `kind = "code"`: the syntax-highlighting language (e.g. `"r"`,
#'   `"sql"`, `"bash"`, `"python"`). Falls back to a neutral language when omitted.
#' @param old_field,new_field,file_field For `kind = "diff"`: the argument names
#'   holding the old text, new text, and file name. Default to `"old_string"`,
#'   `"new_string"`, and `"file_path"` on the client when omitted.
#'
#' @return A named list `list(argsView = <spec>)` suitable for a tool call's
#'   `annotations`.
#'
#' @examples
#' # Render a tool's `code` argument as an R code block:
#' assistant_tool_view("code", field = "code", lang = "r")
#'
#' # A SQL tool whose query lives in the `sql` argument:
#' assistant_tool_view("code", field = "sql", lang = "sql")
#'
#' # A custom edit-style tool rendered as a diff:
#' assistant_tool_view("diff", old_field = "before", new_field = "after")
#'
#' \dontrun{
#' # With ellmer: declare the view in the tool's annotations (forwarded to the card).
#' ellmer::tool(
#'   run_sql,
#'   description = "Run a SQL query",
#'   arguments   = list(sql = ellmer::type_string("SQL to run")),
#'   annotations = assistant_tool_view("code", field = "sql", lang = "sql")
#' )
#' }
#' @export
assistant_tool_view <- function(kind = c("code", "diff"),
                                field = NULL, lang = NULL,
                                old_field = NULL, new_field = NULL,
                                file_field = NULL) {
  kind <- match.arg(kind)
  chk <- function(x, nm) {
    if (!is.null(x) && !(is.character(x) && length(x) == 1L)) {
      stop("`", nm, "` must be a single string or NULL.", call. = FALSE)
    }
  }
  chk(field, "field"); chk(lang, "lang")
  chk(old_field, "old_field"); chk(new_field, "new_field")
  chk(file_field, "file_field")

  view <- list(kind = kind)
  if (identical(kind, "code")) {
    if (!is.null(field)) view$field <- field
    if (!is.null(lang)) view$lang <- lang
  } else {
    # camelCase 对齐客户端 ArgsViewHint(resolve.ts)。
    if (!is.null(old_field)) view$oldField <- old_field
    if (!is.null(new_field)) view$newField <- new_field
    if (!is.null(file_field)) view$fileField <- file_field
  }
  list(argsView = view)
}


# 计算 Edit 工具 old_string 的唯一 1-based 起始行。多个完整匹配无法由单一
# startLine 准确表达（尤其 replaceAll），因此返回 NULL 而不是猜第一个。
.tool_edit_start_line_in_lines <- function(file_lines, old_string) {
  if (!is.character(old_string) || length(old_string) != 1L ||
      is.na(old_string) || !nzchar(old_string) || !length(file_lines)) return(NULL)
  old_string <- gsub("\r\n", "\n", old_string, fixed = TRUE)
  old_string <- gsub("\r", "\n", old_string, fixed = TRUE)
  old_lines <- strsplit(old_string, "\n", fixed = TRUE)[[1L]]
  count <- length(old_lines)
  if (!count || count > length(file_lines)) return(NULL)
  hits <- integer(0)
  for (index in seq_len(length(file_lines) - count + 1L)) {
    if (identical(file_lines[index:(index + count - 1L)], old_lines)) {
      hits <- c(hits, index)
      if (length(hits) > 1L) return(NULL)
    }
  }
  if (length(hits) == 1L) hits[[1L]] else NULL
}

# 从 Claude CLI 在执行 Edit 前捕获的 originalFile 恢复行号；不读取当前磁盘。
.tool_edit_start_line_from_content <- function(content, old_string) {
  if (!is.character(content) || length(content) != 1L || is.na(content) ||
      nchar(content, type = "bytes") > 5e6) return(NULL)
  content <- gsub("\r\n", "\n", content, fixed = TRUE)
  content <- gsub("\r", "\n", content, fixed = TRUE)
  file_lines <- strsplit(content, "\n", fixed = TRUE)[[1L]]
  .tool_edit_start_line_in_lines(file_lines, old_string)
}

# 从当前磁盘计算 Edit 行号（Manual/尚未执行路径）。Auto-edit 若已执行则由
# tool_use_result$originalFile 恢复，见 .claude_edit_result_recovery()。
.tool_edit_start_line <- function(file_path, old_string, base_dir = NULL) {
  if (!is.character(file_path) || length(file_path) != 1L ||
      is.na(file_path) || !nzchar(file_path)) return(NULL)
  path <- file_path
  if (!file.exists(path) && !is.null(base_dir) && length(base_dir) == 1L &&
      !is.na(base_dir) && nzchar(base_dir)) {
    candidate <- file.path(base_dir, file_path)
    if (file.exists(candidate)) path <- candidate
  }
  if (!file.exists(path)) return(NULL)
  info <- tryCatch(file.info(path), error = function(e) NULL)
  if (is.null(info) || is.na(info$size) || info$size > 5e6) return(NULL)
  file_lines <- tryCatch(readLines(path, warn = FALSE), error = function(e) NULL)
  if (is.null(file_lines)) return(NULL)
  .tool_edit_start_line_in_lines(file_lines, old_string)
}

# 0.5.8.9059: compact, validated copy of an Edit/MultiEdit result's
# `structuredPatch` (jsdiff hunks: oldStart/oldLines/newStart/newLines/lines).
# The hunks carry real file line numbers even when the CLI sends
# `originalFile = null`. Write results also have a patch but show a code view,
# so only results with `oldString` (Edit) or `edits` (MultiEdit) qualify.
# NULL when the patch is missing, malformed or over the line budget
# (option `shinyAssistantUI.edit_patch_max_lines`, default 4000).
.claude_edit_patch <- function(value) {
  if (!is.list(value) || is.null(names(value))) return(NULL)
  hunks <- value[["structuredPatch"]]
  if (!is.list(hunks) || !length(hunks) ||
      (is.null(value[["oldString"]]) && is.null(value[["edits"]]))) return(NULL)
  max_lines <- suppressWarnings(as.numeric(getOption(
    "shinyAssistantUI.edit_patch_max_lines", 4000
  ))[[1L]])
  if (!is.finite(max_lines) || max_lines < 1) max_lines <- 4000
  count <- function(x) {
    if (!is.numeric(x) || length(x) != 1L || is.na(x) || x < 0 || x != floor(x) ||
        x > .Machine$integer.max) return(NA_integer_)
    as.integer(x)
  }
  total <- 0
  out <- vector("list", length(hunks))
  for (index in seq_along(hunks)) {
    hunk <- hunks[[index]]
    if (!is.list(hunk)) return(NULL)
    starts <- c(
      count(hunk[["oldStart"]]), count(hunk[["oldLines"]]),
      count(hunk[["newStart"]]), count(hunk[["newLines"]])
    )
    if (anyNA(starts)) return(NULL)
    lines <- hunk[["lines"]]
    if (is.list(lines)) {
      if (!all(vapply(lines, function(l) is.character(l) && length(l) == 1L && !is.na(l),
                      logical(1)))) return(NULL)
      lines <- unlist(lines, use.names = FALSE)
    }
    if (is.null(lines)) lines <- character()
    if (!is.character(lines) || anyNA(lines)) return(NULL)
    total <- total + length(lines)
    if (total > max_lines) return(NULL)
    out[[index]] <- list(
      oldStart = starts[[1L]], oldLines = starts[[2L]],
      newStart = starts[[3L]], newLines = starts[[4L]],
      # A list keeps a one-line hunk a JSON array under auto_unbox.
      lines = as.list(lines)
    )
  }
  out
}

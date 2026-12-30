# File inputs of assistantUIServer(): "Show in Files pane", open-file clicks, the
# batched file-reference check, the Files tab preview (list / document / dataset /
# page ops, download links, HTML mounts), the Project tab, the turn-files check and
# background task output. Moved out of server.R unchanged (0.5.9.9030, decouple plan
# step 18). server.R calls .bind_file_inputs() where these observers were created,
# so observer creation order is the same. `is_finalized` reads server.R's
# `session_finalized` at call time. The binder never registers
# session$onSessionEnded: teardown_session() calls `cancel_turn_files()` where it
# cancelled turn-file checks (before its finalized guard) and `close()` where it
# closed the download links, documents, datasets and file-reference queue (once,
# after the guard).
.bind_file_inputs <- function(session, input_id, is_finalized, working_dir,
                              on_reveal_file, on_open_file, file_reference_resolver,
                              dir_references, file_preview_reader, dir_listing,
                              documents_on, html_preview, project_tree_reader,
                              turn_files_checker, handler_task_output) {
  # 0.5.8.9041: "Show in Files pane" (images): `<id>_reveal_file` -> on_reveal_file.
  if (is.function(on_reveal_file)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_reveal_file")]], {
      msg <- session$input[[paste0(input_id, "_reveal_file")]]
      ok_string <- function(value) {
        is.character(value) && length(value) == 1L && !is.na(value) && nzchar(value) &&
          nchar(value, type = "bytes") <= 4096L && !grepl("[\r\n]", value)
      }
      if (!is.list(msg) || !ok_string(msg$path) ||
          (!is.null(msg$threadId) && !ok_string(msg$threadId)) ||
          (!is.null(msg$project) && !ok_string(msg$project))) {
        warning("Invalid reveal-file request.", call. = FALSE)
        return()
      }
      result <- tryCatch(
        .call_compatible_callback(on_reveal_file, list(
          path = msg$path, thread_id = msg$threadId, project = msg$project %||% working_dir)),
        error = function(e) FALSE)
      if (identical(result, FALSE) && !is_finalized()) {
        shiny::showNotification(paste0("Unable to show ", basename(msg$path), " in the Files pane."),
                                type = "warning", session = session)
      }
      invisible(NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  # 点击文件引用 → on_open_file 回调（addin 用 rstudioapi::navigateToFile 在编辑器打开）。
  file_reference_queue <- NULL
  if (is.function(on_open_file)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_open_file")]], {
      of <- session$input[[paste0(input_id, "_open_file")]]
      if (is.null(of)) return()
      acknowledged <- is.list(of) && !is.null(of$requestId)
      if (!is.list(of) || !valid_reference_string(of$path) ||
          (acknowledged && (!identical(of$version, 1L) ||
                           !valid_reference_string(of$requestId) ||
                           !valid_reference_string(of$threadId)))) {
        warning("Invalid file-open request.", call. = FALSE)
        return()
      }
      line <- suppressWarnings(as.integer(of$line))
      if (length(line) != 1L || is.na(line)) line <- NULL
      complete <- function(result) {
        if (!is_finalized() && acknowledged) {
          session$sendCustomMessage(paste0(input_id, ":file-open-result"), list(
            version = 1L, requestId = of$requestId, threadId = of$threadId,
            ok = !identical(result, FALSE)
          ))
        }
        invisible(NULL)
      }
      failed <- function(error) {
        if (is_finalized()) return(invisible(NULL))
        detail <- "File navigation failed."
        if (inherits(error, "condition")) detail <- conditionMessage(error)
        else if (is.character(error) && length(error) == 1L && !is.na(error)) detail <- error
        shiny::showNotification(paste0("Unable to open file: ", detail), type = "error", session = session)
        complete(FALSE)
      }
      tryCatch({
        result <- .call_compatible_callback(on_open_file, list(
          path = of$path, line = line, thread_id = of$threadId, project = of$project, focus = TRUE
        ))
        if (promises::is.promise(result)) {
          promises::then(result, onFulfilled = complete, onRejected = failed)
        } else complete(result)
      }, error = failed)
      invisible(NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  if (is.function(on_open_file)) {
    resolve_file_reference <- file_reference_resolver
    if (is.null(resolve_file_reference)) {
      resolve_file_reference <- function(path, project = NULL) {
        .addin_resolve_reference(path, project %||% working_dir %||% getwd())
      }
    }
    valid_reference_string <- function(value) {
      is.character(value) && length(value) == 1L && !is.na(value) &&
        nzchar(value) && nchar(value, type = "bytes") <= 4096L &&
        !grepl("[\r\n]", value)
    }
    file_reference_queue <- .new_file_reference_queue(
      resolve = function(path, request) shiny::withReactiveDomain(session, shiny::isolate({
        resolved <- .call_compatible_callback(resolve_file_reference, list(
          path = path, thread_id = request$threadId, project = request$project
        ))
        if (!is.null(resolved) && !valid_reference_string(resolved)) {
          stop("Invalid file-reference resolver result.", call. = FALSE)
        }
        # 0.5.8.9046: a folder candidate confirmed as a folder carries kind = "dir" and,
        # inside the project, its project-relative path (the page opens the Project tab).
        if (!is.null(resolved) && .addin_dir_ref_shape(path) && isTRUE(dir.exists(resolved))) {
          if (!dir_references) return(NULL)
          if (.file_preview_sensitive(paste0(sub("/+$", "", resolved), "/"))) return(NULL)
          entry <- list(resolvedPath = resolved, kind = "dir")
          rel <- .dir_reference_project_path(resolved, request$project %||% working_dir)
          if (!is.null(rel)) entry$projectPath <- rel
          return(entry)
        }
        resolved
      })),
      deliver = function(request, files) {
        session$sendCustomMessage(paste0(input_id, ":file-references"), list(
          version = 1L, requestId = request$requestId, threadId = request$threadId, files = files
        ))
      },
      on_error = function(error) shiny::withReactiveDomain(session, {
        shiny::showNotification(paste0("Unable to check file reference: ", conditionMessage(error)),
                                type = "error")
      })
    )
    shiny::observeEvent(session$input[[paste0(input_id, "_resolve_files")]], {
      msg <- session$input[[paste0(input_id, "_resolve_files")]]
      if (is.null(msg)) return()
      if (!is.list(msg) || !identical(msg$version, 1L) ||
          !valid_reference_string(msg$requestId) || !valid_reference_string(msg$threadId) ||
          !(is.list(msg$paths) || is.character(msg$paths)) ||
          length(msg$paths) < 1L || length(msg$paths) > 32L ||
          !all(vapply(msg$paths, valid_reference_string, logical(1))) ||
          (!is.null(msg$project) && !valid_reference_string(msg$project))) {
        warning("Invalid file-reference request.", call. = FALSE)
        return()
      }
      file_reference_queue$submit(msg)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  # 0.5.8.9003 (LOCAL-016): the Files tab asks for a file's content. One reply per
  # requestId; a reader error is sent back as `read_failed`, never swallowed.
  file_download <- NULL
  documents <- NULL
  datasets <- NULL
  if (is.function(file_preview_reader)) {
    # 0.5.8.9035: a confirmed preview also gets a session-only download link.
    file_download <- .file_download_binding(session, paste0(input_id, "-file-download"))
    documents <- if (documents_on) .document_binding(session, paste0(input_id, "-file-document")) else NULL
    datasets <- .dataset_binding(session)  # 0.5.9.9021: SAS dataset tables (R/dataset-preview.R)
    html_mounts <- if (html_preview) .html_preview_binding(session, input_id) else NULL
    preview_string <- function(value) {
      is.character(value) && length(value) == 1L && !is.na(value) && nzchar(value) &&
        nchar(value, type = "bytes") <= 4096L && !grepl("[\r\n]", value)
    }
    shiny::observeEvent(session$input[[paste0(input_id, "_file_preview")]], {
      msg <- session$input[[paste0(input_id, "_file_preview")]]
      if (!is.list(msg) || !identical(as.integer(msg$version), 1L) ||
          !preview_string(msg$requestId) || !preview_string(msg$threadId) ||
          !preview_string(msg$path) || (!is.null(msg$project) && !preview_string(msg$project))) {
        warning("Invalid file-preview request.", call. = FALSE)
        return()
      }
      # 0.5.8.9050: `op = "list"` asks for one level of a folder (`.dir_list_read()`).
      if (identical(msg$op, "list")) {
        result <- if (!dir_listing) list(ok = FALSE, error = "unavailable") else tryCatch(
          .dir_list_read(msg$path, msg$project %||% working_dir),
          error = function(e) list(ok = FALSE, error = "list_failed", detail = conditionMessage(e))
        )
        if (is_finalized()) return()
        session$sendCustomMessage(paste0(input_id, ":file-preview"), c(
          list(version = 1L, requestId = msg$requestId, threadId = msg$threadId, path = msg$path),
          result[setdiff(names(result), c("version", "requestId", "threadId", "path"))]
        ))
        return()
      }
      # 0.5.9.9014: `op = "document"` asks for one converted view of a document the
      # preview confirmed (`documentId` from that reply); answered when ready.
      if (identical(msg$op, "document")) {
        reply <- function(result) {
          if (is_finalized()) return(invisible(NULL))
          session$sendCustomMessage(paste0(input_id, ":file-preview"), c(
            list(version = 1L, requestId = msg$requestId, threadId = msg$threadId, path = msg$path),
            result[setdiff(names(result), c("version", "requestId", "threadId", "path"))]
          ))
          invisible(NULL)
        }
        page_no <- suppressWarnings(as.integer(msg$page %||% 1L))
        if (is.null(documents) || !is.character(msg$view) || length(msg$view) != 1L ||
            !msg$view %in% c("pdf", "pages", "html") || length(page_no) != 1L || is.na(page_no) ||
            page_no < 1L || page_no > 99999L) {
          return(reply(list(ok = FALSE, error = "unavailable")))
        }
        tryCatch(documents$convert(msg$documentId, msg$view, page_no, reply),
                 error = function(e) reply(list(ok = FALSE, error = "convert_failed", detail = conditionMessage(e))))
        return()
      }
      # 0.5.9.9021: `op = "dataset"` asks for the first rows of a dataset the preview confirmed.
      if (identical(msg$op, "dataset")) {
        datasets$read(msg$datasetId, function(result) {
          if (is_finalized()) return(invisible(NULL))
          session$sendCustomMessage(paste0(input_id, ":file-preview"), c(
            list(version = 1L, requestId = msg$requestId, threadId = msg$threadId, path = msg$path),
            result[setdiff(names(result), c("version", "requestId", "threadId", "path"))]
          ))
          invisible(NULL)
        })
        return()
      }
      # 0.5.8.9032: `op = "page"` asks for the CSV/TSV rows after byte offset `cursor`.
      page <- identical(msg$op, "page")
      if ((!is.null(msg$op) && !page) ||
          (page && (!is.numeric(msg$cursor) || length(msg$cursor) != 1L || !is.finite(msg$cursor) ||
                    msg$cursor < 1 || msg$cursor != floor(msg$cursor)))) {
        warning("Invalid file-preview request.", call. = FALSE)
        return()
      }
      args <- list(path = msg$path, thread_id = msg$threadId, project = msg$project %||% working_dir)
      if (page) args$cursor <- as.numeric(msg$cursor)
      reader_formals <- names(formals(file_preview_reader))
      result <- if (page && !any(c("cursor", "...") %in% reader_formals)) {
        list(ok = FALSE, error = "paging_unsupported")
      } else tryCatch(
        .call_compatible_callback(file_preview_reader, args),
        error = function(e) list(ok = FALSE, error = "read_failed", detail = conditionMessage(e))
      )
      if (!is.list(result)) result <- list(ok = FALSE, error = "read_failed", detail = "Invalid reader result.")
      if (is_finalized()) return()
      result$downloadUrl <- NULL
      if (!page && !is.null(file_download) && isTRUE(result$ok) && is.character(result$resolvedPath)) {
        result$downloadUrl <- tryCatch(file_download$link(result$resolvedPath), error = function(e) NULL)
      }
      if (!is.null(html_mounts) && identical(result$render, "html") && is.character(result$resolvedPath)) {
        result$html <- tryCatch(html_mounts$mount(result$resolvedPath), error = function(e) NULL)
      }
      result <- .dataset_preview_attach(result, datasets)
      if (identical(result$kind, "document")) {
        id <- if (!is.null(documents) && is.character(result$resolvedPath))
          tryCatch(documents$grant(result$resolvedPath), error = function(e) NULL)
        if (is.null(id)) {
          # Documents off here: plain source (RTF) or nothing.
          result$kind <- if (is.character(result$content)) "text" else "binary"
          result$document <- NULL
        } else result$document$id <- id
      }
      session$sendCustomMessage(paste0(input_id, ":file-preview"), c(
        list(version = 1L, requestId = msg$requestId, threadId = msg$threadId, path = msg$path),
        result[setdiff(names(result), c("version", "requestId", "threadId", "path"))]
      ))
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  # 0.5.8.9011: the Project tab asks for one directory level ("list") or a filename
  # filter ("search"). One reply per requestId; a lister error is sent back as
  # `list_failed`, never swallowed.
  if (is.function(project_tree_reader) && is.function(file_preview_reader)) {
    tree_string <- function(value, max = 4096L, empty = FALSE) {
      is.character(value) && length(value) == 1L && !is.na(value) && (empty || nzchar(value)) &&
        nchar(value, type = "bytes") <= max && !grepl("[\r\n]", value)
    }
    shiny::observeEvent(session$input[[paste0(input_id, "_project_tree")]], {
      msg <- session$input[[paste0(input_id, "_project_tree")]]
      if (!is.list(msg) || !identical(as.integer(msg$version), 1L) ||
          !tree_string(msg$requestId, 256L) || !tree_string(msg$threadId, 256L) ||
          !(identical(msg$op, "list") || identical(msg$op, "search")) ||
          (!is.null(msg$path) && !tree_string(msg$path, empty = TRUE)) ||
          (!is.null(msg$query) && !tree_string(msg$query, 200L, empty = TRUE)) ||
          (!is.null(msg$cursor) && !(is.numeric(msg$cursor) && length(msg$cursor) == 1L &&
                                     is.finite(msg$cursor) && msg$cursor >= 0)) ||
          (!is.null(msg$showHidden) && !(is.logical(msg$showHidden) && length(msg$showHidden) == 1L)) ||
          (!is.null(msg$project) && !tree_string(msg$project))) {
        warning("Invalid project-tree request.", call. = FALSE)
        return()
      }
      read_tree <- function() tryCatch(
        .call_compatible_callback(project_tree_reader, list(
          op = msg$op, path = msg$path %||% "", cursor = msg$cursor,
          show_hidden = isTRUE(msg$showHidden), query = msg$query,
          thread_id = msg$threadId, project = msg$project %||% working_dir
        )),
        error = function(e) list(ok = FALSE, error = "list_failed", detail = conditionMessage(e))
      )
      reply <- function(result) {
        if (!is.list(result)) result <- list(ok = FALSE, error = "list_failed", detail = "Invalid lister result.")
        if (is_finalized()) return(invisible(NULL))
        attr(result, "when_ready") <- NULL
        session$sendCustomMessage(paste0(input_id, ":project-tree"), c(
          list(version = 1L, requestId = msg$requestId, threadId = msg$threadId, op = msg$op),
          result[setdiff(names(result), c("version", "requestId", "threadId", "op"))]
        ))
        invisible(NULL)
      }
      result <- read_tree()
      # 0.5.8.9044: a filename filter that found the index still building
      # (0.5.8.9042 builds it in a worker) answers once, when the build ends.
      when_ready <- if (is.list(result)) attr(result, "when_ready") else NULL
      if (is.function(when_ready)) {
        waiting <- tryCatch(when_ready(function() {
          if (is_finalized()) return(invisible(NULL))
          reply(read_tree())
        }), error = function(e) FALSE)
        if (isTRUE(waiting)) return()
        # FALSE: the build already ended, so the index can be read now.
        result <- read_tree()
      }
      reply(result)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  # 0.5.8.9020: when a turn that used Bash ends (or on "Check now") the page asks
  # which files commands changed. The checker answers later (child processes);
  # one check per thread at a time, all cancelled when the session ends.
  turn_files_cancels <- new.env(parent = emptyenv())
  if (is.function(turn_files_checker)) {
    turn_string <- function(value, max = 4096L) {
      is.character(value) && length(value) == 1L && !is.na(value) && nzchar(value) &&
        nchar(value, type = "bytes") <= max && !grepl("[\r\n]", value)
    }
    shiny::observeEvent(session$input[[paste0(input_id, "_turn_files")]], {
      msg <- session$input[[paste0(input_id, "_turn_files")]]
      exclude <- if (is.list(msg) && !is.null(msg$exclude)) msg$exclude else list()
      candidates <- if (is.list(msg) && !is.null(msg$candidates)) msg$candidates else list()
      if (!is.list(msg) || !identical(as.integer(msg$version), 1L) ||
          !turn_string(msg$requestId, 256L) || !turn_string(msg$threadId, 256L) ||
          !(is.numeric(msg$elapsedMs) && length(msg$elapsedMs) == 1L &&
            is.finite(msg$elapsedMs) && msg$elapsedMs >= 0 && msg$elapsedMs <= 7 * 86400000) ||
          !(is.list(exclude) || is.character(exclude)) || length(exclude) > 200L ||
          !all(vapply(exclude, turn_string, logical(1))) ||
          !(is.list(candidates) || is.character(candidates)) || length(candidates) > 200L ||
          !all(vapply(candidates, turn_string, logical(1))) ||
          (!is.null(msg$project) && !turn_string(msg$project))) {
        warning("Invalid turn-files request.", call. = FALSE)
        return()
      }
      thread_id <- msg$threadId
      request_id <- msg$requestId
      previous <- turn_files_cancels[[thread_id]]
      if (is.function(previous)) tryCatch(previous(), error = function(e) NULL)
      since <- as.numeric(Sys.time()) - msg$elapsedMs / 1000
      send <- function(result) {
        partial <- is.list(result) && isTRUE(result$partial)
        if (!partial && exists(thread_id, envir = turn_files_cancels, inherits = FALSE) &&
            identical(turn_files_cancels[[thread_id]], cancel)) rm(list = thread_id, envir = turn_files_cancels)
        if (partial && !identical(turn_files_cancels[[thread_id]], cancel)) return(invisible(NULL))
        if (is_finalized()) return(invisible(NULL))
        if (!is.list(result)) result <- list(ok = FALSE, status = "error", detail = "Invalid checker result.")
        session$sendCustomMessage(paste0(input_id, ":turn-files"), c(
          list(version = 1L, requestId = request_id, threadId = thread_id),
          result[setdiff(names(result), c("version", "requestId", "threadId"))]
        ))
        invisible(NULL)
      }
      cancel <- NULL
      # 0.5.8.9041: the turn's named paths and the partial callback go only to a
      # checker that declares them.
      checker_formals <- names(formals(turn_files_checker))
      extra <- list()
      if (any(c("candidates", "...") %in% checker_formals)) extra$candidates <- as.character(unlist(candidates))
      if (any(c("on_partial", "...") %in% checker_formals)) extra$on_partial <- function(result) {
        send(c(result, list(partial = TRUE)))
      }
      cancel <- tryCatch(
        do.call(turn_files_checker, c(list(
          since = since, exclude = as.character(unlist(exclude)),
          thread_id = thread_id, project = msg$project %||% working_dir,
          on_done = send), extra)),
        error = function(e) {
          send(list(ok = FALSE, status = "error", detail = conditionMessage(e)))
          NULL
        }
      )
      if (is.function(cancel)) turn_files_cancels[[thread_id]] <- cancel
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  # LOCAL-018: while a background shell row is open the page asks for the end of
  # its output (about every 1.5 s, page-driven). The handler reads only the file
  # the CLI named for that task; the page never sends a path.
  if (is.function(handler_task_output)) {
    task_output_string <- function(value, max = 256L) {
      is.character(value) && length(value) == 1L && !is.na(value) && nzchar(value) &&
        nchar(value, type = "bytes") <= max && !grepl("[\r\n]", value)
    }
    task_output_number <- function(value) {
      is.null(value) || (is.numeric(value) && length(value) == 1L && is.finite(value) && value >= 0)
    }
    shiny::observeEvent(session$input[[paste0(input_id, "_task_output")]], {
      msg <- session$input[[paste0(input_id, "_task_output")]]
      if (!is.list(msg) || !identical(as.integer(msg$version), 1L) ||
          !task_output_string(msg$requestId) || !task_output_string(msg$threadId) ||
          !task_output_string(msg$taskId, 64L) ||
          !task_output_number(msg$knownSize) || !task_output_number(msg$knownMtime)) {
        warning("Invalid task-output request.", call. = FALSE)
        return()
      }
      result <- tryCatch(
        handler_task_output(msg$threadId, msg$taskId, known_size = msg$knownSize,
                            known_mtime = msg$knownMtime),
        error = function(e) list(ok = FALSE, error = "read_failed")
      )
      if (!is.list(result)) result <- list(ok = FALSE, error = "read_failed")
      if (is_finalized()) return()
      session$sendCustomMessage(paste0(input_id, ":task-output"), c(
        list(version = 1L, requestId = msg$requestId, threadId = msg$threadId, taskId = msg$taskId),
        result[setdiff(names(result), c("version", "requestId", "threadId", "taskId"))]
      ))
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  cancel_turn_files <- function() {
    for (name in ls(turn_files_cancels)) {
      cancel <- turn_files_cancels[[name]]
      if (is.function(cancel)) tryCatch(cancel(), error = function(e) NULL)
    }
  }
  close <- function() {
    if (!is.null(file_download)) tryCatch(file_download$close(), error = function(error) NULL)
    # 0.5.9.9018: document preview grants and converter jobs end with the session.
    if (!is.null(documents)) tryCatch(documents$close(), error = function(error) NULL)
    if (!is.null(datasets)) tryCatch(datasets$close(), error = function(error) NULL)
    if (!is.null(file_reference_queue)) {
      tryCatch(file_reference_queue$close(), error = function(error) message(
        "[shinyAssistantUI] File reference cleanup failed: ", conditionMessage(error)
      ))
    }
    invisible(NULL)
  }
  list(cancel_turn_files = cancel_turn_files, close = close)
}

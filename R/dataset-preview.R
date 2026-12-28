# 0.5.9.9021: SAS datasets (.sas7bdat, .xpt) as a table in the Files tab.
#
# The preview reader (`.file_preview_read(datasets = TRUE)`) only checks that haven
# (>= 2.6.1) is installed and answers `kind = "dataset"`; it never reads the file on
# the main loop. The server gives the reply a per-session `dataset$id` (the same
# grants as documents). The page then sends `op = "dataset"` with that id, and the
# first `n_max` rows are read by haven in a callr child (`.aui_worker_run()`, woken
# by the child's exit, no polling). One read runs at a time; a newer request from
# the same page replaces the older one (a running read nobody waits for is killed).
# Without haven, or with an older one, the file shows as binary with a one-line note.

.dataset_formats <- c("sas7bdat", "xpt")
.dataset_haven_min <- "2.6.1"
.dataset_max_rows <- 200L
.dataset_max_cols <- 500L
.dataset_timeout_secs <- function() {
  value <- suppressWarnings(as.numeric(getOption("shinyAssistantUI.dataset_timeout_secs", 60))[[1L]])
  if (!is.finite(value) || value <= 0) value <- 60
  value
}

.dataset_env <- new.env(parent = emptyenv())

# haven's status without loading it: list(ok, reason). Reads haven's DESCRIPTION only.
.dataset_haven_status <- function() {
  .aui_timed("dataset_haven_check", {
    dir <- system.file(package = "haven")
    if (!nzchar(dir)) return(list(ok = FALSE, reason = "haven is not installed."))
    version <- tryCatch(utils::packageVersion("haven", lib.loc = dirname(dir)), error = function(e) NULL)
    if (is.null(version)) return(list(ok = FALSE, reason = "haven is not installed."))
    if (version < .dataset_haven_min) {
      return(list(ok = FALSE, reason = sprintf("haven %s is installed; the table needs %s or later.",
                                               as.character(version), .dataset_haven_min)))
    }
    list(ok = TRUE, version = as.character(version))
  })
}

# What the preview reader answers for a SAS dataset.
.dataset_preview_read <- function(base, ext, status = .dataset_haven_status()) {
  if (!isTRUE(status$ok)) {
    return(c(base, list(kind = "binary", note = paste("Table preview unavailable:", status$reason))))
  }
  c(base, list(kind = "dataset", dataset = list(format = ext)))
}

# ── worker (child process) ─────────────────────────────────────────────────────
.dataset_column_format <- function(x) {
  value <- attr(x, "format.sas", exact = TRUE) %||% attr(x, "format.xport", exact = TRUE)
  if (is.null(value)) {
    meta <- attr(x, "haven_meta", exact = TRUE)
    if (!is.null(meta)) value <- tryCatch(meta@format, error = function(e) NULL)
  }
  if (is.character(value) && length(value) == 1L && !is.na(value) && nzchar(value)) value else NULL
}

.dataset_column_type <- function(x) {
  if (inherits(x, "Date")) return("date")
  if (inherits(x, "POSIXt")) return("datetime")
  if (inherits(x, "hms") || inherits(x, "difftime")) return("time")
  if (is.character(x)) return("character")
  if (is.numeric(x)) return("numeric")
  if (is.logical(x)) return("logical")
  class(x)[[1L]]
}

# Cell text for one column (NA stays NA, sent as null).
.dataset_column_text <- function(x) {
  na <- is.na(x)
  out <- if (inherits(x, "Date")) {
    format(x, "%Y-%m-%d")
  } else if (inherits(x, "POSIXt")) {
    format(x, "%Y-%m-%d %H:%M:%S", tz = "UTC")
  } else if (inherits(x, "hms") || inherits(x, "difftime")) {
    secs <- as.numeric(x, units = "secs")
    sprintf("%02d:%02d:%02d", as.integer(secs %/% 3600), as.integer(secs %% 3600 %/% 60),
            as.integer(round(secs %% 60)))
  } else if (is.character(x)) {
    as.vector(x)
  } else if (is.numeric(x) || is.logical(x)) {
    as.character(as.vector(unclass(x)))
  } else {
    as.character(x)
  }
  out <- as.character(out)
  out[na] <- NA_character_
  out
}

# Runs in the child: the first `n_max` rows and `max_cols` columns of a dataset.
.dataset_worker_read <- function(path, format, n_max = .dataset_max_rows, max_cols = .dataset_max_cols) {
  started <- Sys.time()
  data <- tryCatch(
    if (identical(format, "xpt")) haven::read_xpt(path, n_max = n_max) else haven::read_sas(path, n_max = n_max),
    error = function(e) e
  )
  if (inherits(data, "error")) return(list(ok = FALSE, error = "read_failed", detail = conditionMessage(data)))
  total_cols <- length(data)
  keep <- seq_len(min(total_cols, max_cols))
  columns <- lapply(keep, function(i) {
    x <- data[[i]]
    label <- attr(x, "label", exact = TRUE)
    out <- list(name = names(data)[[i]], type = .dataset_column_type(x))
    if (is.character(label) && length(label) == 1L && !is.na(label) && nzchar(label)) out$label <- label
    fmt <- .dataset_column_format(x)
    if (!is.null(fmt)) out$format <- fmt
    out
  })
  values <- lapply(keep, function(i) .dataset_column_text(data[[i]]))
  list(ok = TRUE, columns = columns, values = values, rows = nrow(data), totalColumns = total_cols,
       maxRows = as.integer(n_max),
       ms = round(as.numeric(difftime(Sys.time(), started, units = "secs")) * 1000))
}

# ── reader queue (process level) ──────────────────────────────────────────────
.new_dataset_reader <- function(run = .aui_worker_run, max_queue = 4L, timeout = .dataset_timeout_secs) {
  state <- new.env(parent = emptyenv())
  state$queue <- list()
  state$running <- NULL
  state$serial <- 0L
  reply <- function(job, value) tryCatch(job$on_done(value), error = function(e) NULL)
  pump <- function() {
    if (!is.null(state$running) || !length(state$queue)) return(invisible(NULL))
    job <- state$queue[[1L]]
    state$queue <- state$queue[-1L]
    state$running <- job
    cancel <- run(".dataset_worker_read", list(path = job$path, format = job$format), on_done = function(result) {
      if (!identical(state$running$id, job$id)) return(invisible(NULL))
      state$running <- NULL
      value <- if (isTRUE(result$ok) && is.list(result$value)) result$value else
        list(ok = FALSE, error = if (isTRUE(result$timeout)) "timeout" else "worker_failed", detail = result$error)
      reply(job, value)
      pump()
    }, timeout = timeout())
    if (identical(state$running$id, job$id)) state$running$cancel <- cancel
    invisible(NULL)
  }
  # Ends `owner`'s queued and running reads (the running child is killed).
  drop <- function(owner, error) {
    mine <- vapply(state$queue, function(job) identical(job$owner, owner), logical(1L))
    dropped <- state$queue[mine]
    state$queue <- state$queue[!mine]
    running <- state$running
    if (!is.null(running) && identical(running$owner, owner)) {
      state$running <- NULL
      if (is.function(running$cancel)) tryCatch(running$cancel(), error = function(e) NULL)
      dropped <- c(dropped, list(running))
    }
    for (job in dropped) reply(job, list(ok = FALSE, error = error))
    pump()
  }
  submit <- function(path, format, owner, on_done) {
    drop(owner, "superseded")
    if (length(state$queue) >= max_queue) {
      oldest <- state$queue[[1L]]
      state$queue <- state$queue[-1L]
      reply(oldest, list(ok = FALSE, error = "busy"))
    }
    state$serial <- state$serial + 1L
    state$queue[[length(state$queue) + 1L]] <- list(
      id = state$serial, path = path, format = format, owner = owner, on_done = on_done
    )
    pump()
    invisible(NULL)
  }
  list(submit = submit, drop_owner = function(owner) drop(owner, "closed"),
       queued = function() length(state$queue), running = function() !is.null(state$running))
}

.dataset_reader <- function() {
  reader <- .dataset_env$reader
  if (is.null(reader)) {
    reader <- .new_dataset_reader(run = function(fn, args, on_done, timeout) {
      if (!isTRUE(.aui_worker_available())) {
        later::later(function() on_done(list(ok = FALSE, error = "callr/processx not installed")), 0)
        return(function() invisible(NULL))
      }
      .aui_worker_run(fn, args, on_done = on_done, timeout = timeout)
    })
    .dataset_env$reader <- reader
  }
  reader
}

# ── per-session binding ────────────────────────────────────────────────────────
.dataset_binding <- function(session, reader = .dataset_reader()) {
  grants <- .new_document_grants()
  owner <- paste0("d-", as.character(session$token %||% "session")[[1L]])
  read <- function(id, on_done) {
    real <- if (is.character(id) && length(id) == 1L && !is.na(id)) grants$path(id) else NULL
    if (is.null(real)) return(on_done(list(ok = FALSE, error = "not_found")))
    format <- tolower(tools::file_ext(real))
    if (!format %in% .dataset_formats) return(on_done(list(ok = FALSE, error = "unsupported")))
    reader$submit(real, format, owner = owner, on_done = function(result) {
      if (!isTRUE(result$ok)) return(on_done(result[intersect(names(result), c("ok", "error", "detail"))]))
      # One-row columns must stay arrays in JSON.
      result$values <- lapply(result$values, I)
      on_done(c(list(ok = TRUE, kind = "dataset-view"), result[setdiff(names(result), "ok")]))
    })
  }
  list(grant = grants$grant, read = read,
       close = function() {
         tryCatch(reader$drop_owner(owner), error = function(e) NULL)
         invisible(TRUE)
       })
}

# Server hook: give a `kind = "dataset"` reply its id, or make it binary when that fails.
.dataset_preview_attach <- function(result, datasets) {
  if (!identical(result$kind, "dataset")) return(result)
  id <- if (!is.null(datasets) && is.character(result$resolvedPath))
    tryCatch(datasets$grant(result$resolvedPath), error = function(e) NULL)
  if (is.null(id)) {
    result$kind <- "binary"
    result$dataset <- NULL
  } else result$dataset$id <- id
  result
}

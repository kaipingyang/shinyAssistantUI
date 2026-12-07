# RStudio addin — the package is reinstalled while its Background Job runs.
#
# Plan 210 (LOCAL-005). `R CMD INSTALL` moves the installed package aside (into
# `00LOCK-<pkg>`) and installs a fresh copy. A Job started before that still runs the
# old code, but its page assets (`<lib>/shinyAssistantUI/www`) disappear: the next
# page load failed in addResourcePath ("Couldn't normalize path") and the Viewer
# stayed blank, without a Quit button (seen twice on 2026-12-06). So the Job:
#   * serves the page assets from its own copy (option `shinyAssistantUI.job_assets`,
#     read by .assistantui_dependency()), made at startup and removed at exit;
#   * remembers the installation's fingerprint and compares it every minute (on the
#     instance-file timer) and when a page connects;
#   * tells every page (`<id>:package-changed`, and the addon config for new pages),
#     which shows a banner with Quit. It never restarts by itself.
# Not covered: R code of this package the Job has not used yet is read lazily from
# the replaced files and may fail ("lazy-load database is corrupt"); the banner
# asks the user to reopen before that matters.
#
#   config$addons$packageWatch = list(version = 1L, status = <message below>)
#   output `<id>:package-changed`  list(version = 1L, state, running, installed)
#     state: "unchanged" | "updated" | "reinstalling"; installed: NULL unless updated

# Version + build time from DESCRIPTION and the size/time of the R code database;
# NULL when the installation is missing or incomplete. Never reads large files.
.aui_package_fingerprint <- function(pkg_dir) {
  if (!is.character(pkg_dir) || length(pkg_dir) != 1L || is.na(pkg_dir) || !dir.exists(pkg_dir))
    return(NULL)
  fields <- tryCatch(read.dcf(file.path(pkg_dir, "DESCRIPTION"), fields = c("Version", "Built")),
                     error = function(e) NULL, warning = function(w) NULL)
  if (is.null(fields) || is.na(fields[1L, "Version"])) return(NULL)
  rdb <- file.info(file.path(pkg_dir, "R", paste0(basename(pkg_dir), ".rdb")), extra_cols = FALSE)
  if (is.na(rdb$size)) return(NULL)
  list(version = unname(fields[1L, "Version"]),
       built = unname(if (is.na(fields[1L, "Built"])) "" else fields[1L, "Built"]),
       rdb_size = as.numeric(rdb$size), rdb_mtime = as.numeric(rdb$mtime))
}

# "unchanged" while the fingerprint matches (a stale 00LOCK folder alone does not
# count); "reinstalling" while the installation is missing or an install holds the
# lock; otherwise "updated" with the newly installed version.
.aui_package_compare <- function(baseline, pkg_dir) {
  now <- .aui_package_fingerprint(pkg_dir)
  if (!is.null(now) && identical(now, baseline)) return(list(state = "unchanged"))
  lock <- file.path(dirname(pkg_dir), paste0("00LOCK-", basename(pkg_dir)))
  if (is.null(now) || dir.exists(lock)) return(list(state = "reinstalling"))
  list(state = "updated", installed = now$version)
}

# Copy the files the page needs (script, stylesheet, KaTeX) into `dest`. Returns
# `dest` when the copy is complete, NULL otherwise (the page then uses the library).
.aui_copy_job_assets <- function(pkg_dir, dest) {
  www <- file.path(pkg_dir, "www")
  ok <- tryCatch({
    dir.create(dest, recursive = TRUE, showWarnings = FALSE)
    all(file.copy(file.path(www, c("shinyAssistantUI.js", "style.css")), dest, overwrite = TRUE)) &&
      (!dir.exists(file.path(www, "katex")) ||
         isTRUE(file.copy(file.path(www, "katex"), dest, recursive = TRUE, overwrite = TRUE)))
  }, error = function(e) FALSE, warning = function(w) FALSE)
  if (isTRUE(ok) && file.exists(file.path(dest, "shinyAssistantUI.js")) &&
      file.exists(file.path(dest, "style.css"))) return(dest)
  unlink(dest, recursive = TRUE, force = TRUE)
  NULL
}

# One watcher per Job process. `on_change(status)` runs once per new state.
.new_package_watch <- function(pkg_dir, baseline = .aui_package_fingerprint(pkg_dir),
                               running = baseline$version %||% "unknown",
                               on_change = NULL, assets_copied = FALSE) {
  # Bind everything the checks call now: later calls must not read this package's
  # (possibly replaced) lazy-load database.
  compare <- .aui_package_compare
  force(.aui_package_fingerprint)
  force(baseline)
  force(running)
  force(on_change)
  force(assets_copied)
  state <- new.env(parent = emptyenv())
  state$status <- list(state = "unchanged")
  state$listeners <- list()
  state$next_id <- 0L
  message_for <- function(status) list(version = 1L, state = status$state, running = running,
                                       installed = status$installed)
  check <- function() {
    if (is.null(baseline)) return(invisible(state$status))
    status <- tryCatch(compare(baseline, pkg_dir), error = function(e) state$status)
    if (identical(status, state$status)) return(invisible(status))
    state$status <- status
    msg <- message_for(status)
    if (is.function(on_change)) tryCatch(on_change(status), error = function(e) NULL)
    for (send in state$listeners) tryCatch(send(msg), error = function(e) NULL)
    invisible(status)
  }
  subscribe <- function(send) {
    state$next_id <- state$next_id + 1L
    id <- as.character(state$next_id)
    state$listeners[[id]] <- send
    function() {
      state$listeners[[id]] <- NULL
      invisible(NULL)
    }
  }
  list(
    check = check,
    subscribe = subscribe,
    message = function() message_for(state$status),
    changed = function() !identical(state$status$state, "unchanged"),
    assets_copied = isTRUE(assets_copied),
    listener_count = function() length(state$listeners)
  )
}

# Job startup: copy the assets, point the page at them, start watching. Returns the
# watcher with a `stop()` that removes the copy (call it on exit).
.aui_package_watch_start <- function(pkg_dir = find.package("shinyAssistantUI"),
                                     dest = file.path(tempdir(), paste0("aui-job-assets-", Sys.getpid())),
                                     log_path = NULL, mode = NULL, nonce = NULL, port = NULL,
                                     notify = message) {
  pkg_dir <- normalizePath(pkg_dir, winslash = "/", mustWork = FALSE)
  # Load now what the checks, the per-page binding and the banner path use later.
  invisible(list(.bind_package_watch, .aui_package_watch_allows_restore,
                 .assistantui_job_assets, .assistantui_dependency, .katex_dependency))
  baseline <- .aui_package_fingerprint(pkg_dir)
  copied <- .aui_copy_job_assets(pkg_dir, dest)
  previous <- getOption("shinyAssistantUI.job_assets")
  if (!is.null(copied)) {
    options(shinyAssistantUI.job_assets = list(dir = copied, version = .assistantui_widget_version()))
  }
  emit <- NULL
  log_event <- .claude_bg_log_event
  watch <- .new_package_watch(pkg_dir, baseline = baseline,
    on_change = function(status) {
      log_event(log_path, "package_changed", mode = mode, nonce = nonce, port = port,
                reason = status$state)
      if (is.function(emit)) emit("package_changed", list(state = status$state))
      if (!identical(status$state, "unchanged")) {
        notify(paste0("[ADDIN] shinyAssistantUI was ",
                      if (identical(status$state, "updated")) paste("updated to", status$installed) else "being reinstalled",
                      " while this addin runs ", baseline$version %||% "unknown",
                      ". Quit the addin and reopen it from the Addins menu."))
      }
    },
    assets_copied = !is.null(copied))
  hooks <- environment()
  watch$set_emit <- function(fn) {
    assign("emit", fn, envir = hooks)
    invisible(NULL)
  }
  watch$stop <- function() {
    if (!is.null(copied)) {
      options(shinyAssistantUI.job_assets = previous)
      unlink(copied, recursive = TRUE, force = TRUE)
    }
    invisible(NULL)
  }
  watch
}

# Per Shiny session: check now, follow changes, and give the page the current state.
.bind_package_watch <- function(watch, session, input_id) {
  input_id <- as.character(input_id)[[1L]]
  watch$check()
  unsubscribe <- watch$subscribe(function(msg) {
    session$sendCustomMessage(paste0(input_id, ":package-changed"), msg)
  })
  session$onSessionEnded(function() unsubscribe())
  list(version = 1L, status = watch$message())
}

# Viewer restore (Plan 201) brings the old page back only when it can render it:
# after a reinstall that needs the Job's own copy of the assets.
.aui_package_watch_allows_restore <- function(watch) {
  is.null(watch) || !isTRUE(watch$changed()) || isTRUE(watch$assets_copied)
}

# OPT-022 (Plan 185): the Kiro addin needs a kiro-cli with the v3 agent engine.
#
# - Probe: `kiro-cli --version` + `kiro-cli acp --help` (two ~20 ms execs),
#   cached by the resolved executable's path + mtime, so replacing the CLI
#   (an upgrade from a terminal) is noticed on the next turn. The probe also
#   seeds `.kiro_acp_args_cache` (no second `acp --help`).
# - Gate: an unsupported CLI (no `--agent-engine`, version < 3.0 or unknown)
#   does not start turns; history read from Kiro's files still opens.
# - Update check: `kiro-cli update --check` in the background, at most once a
#   day, cached in `kiro/cli-update.json`; "Later" is kept per offered version.
# - Upgrade: `kiro-cli update --non-interactive` in the background (processx,
#   polled with later, bounded), then re-probe and restart the Kiro processes.
# - Plan 189: a missing CLI offers "Install kiro-cli" (the official installer,
#   run only after the user confirms); an ACP authentication error offers
#   "Set Kiro API key" (the shipped claude-kiro installer, Part 2).

.kiro_cli_min_major <- 3L
.kiro_cli_update_command <- "kiro-cli update"
.kiro_cli_default_install_command <- "curl -fsSL https://cli.kiro.dev/install | bash"

# The install command shown and run by "Install kiro-cli"; an empty value turns
# the button off (instructions only).
.kiro_cli_install_command <- function() {
  value <- getOption("shinyAssistantUI.kiro_cli_install_command",
                     .kiro_cli_default_install_command)
  if (is.character(value) && length(value) == 1L && !is.na(value)) trimws(value) else ""
}
.kiro_cli_probe_cache <- new.env(parent = emptyenv())

.kiro_cli_probe_reset <- function() {
  rm(list = ls(.kiro_cli_probe_cache, all.names = TRUE), envir = .kiro_cli_probe_cache)
  invisible(NULL)
}

.kiro_cli_update_path <- function(home = NULL) .aui_storage_path("kiro_cli_update", home = home)

# Synchronous run (short commands only). Never errors.
.kiro_cli_run <- function(command, args, timeout = 10) {
  if (!requireNamespace("processx", quietly = TRUE)) {
    return(list(status = NA_integer_, stdout = "", stderr = "processx is not installed"))
  }
  out <- tryCatch(
    processx::run(command, args, error_on_status = FALSE, timeout = timeout, stdin = NULL),
    error = function(e) list(status = NA_integer_, stdout = "", stderr = conditionMessage(e))
  )
  list(status = out$status, stdout = out$stdout %||% "", stderr = out$stderr %||% "",
       timeout = isTRUE(out$timeout))
}

# Background run: polls with later; calls on_done(list(status, stdout, stderr,
# timeout)) exactly once. Returns list(kill = function()).
.kiro_cli_run_async <- function(command, args, on_done, timeout = 60,
                                schedule = function(fn, delay) later::later(fn, delay),
                                interval = 0.2) {
  state <- new.env(parent = emptyenv())
  state$done <- FALSE
  finish <- function(value) {
    if (state$done) return(invisible(NULL))
    state$done <- TRUE
    tryCatch(on_done(value), error = function(e) NULL)
    invisible(NULL)
  }
  out_file <- tempfile("kiro-cli-out-"); err_file <- tempfile("kiro-cli-err-")
  read_file <- function(path) {
    if (!file.exists(path)) return("")
    text <- tryCatch(readLines(path, warn = FALSE, encoding = "UTF-8"), error = function(e) character())
    paste(text, collapse = "\n")
  }
  cleanup_files <- function() unlink(c(out_file, err_file))
  proc <- tryCatch(
    processx::process$new(command, args, stdin = NULL, stdout = out_file, stderr = err_file,
                          cleanup = TRUE, cleanup_tree = TRUE),
    error = function(e) e
  )
  if (inherits(proc, "error")) {
    finish(list(status = NA_integer_, stdout = "", stderr = conditionMessage(proc), timeout = FALSE))
    return(list(kill = function() invisible(NULL)))
  }
  deadline <- Sys.time() + timeout
  poll <- function() {
    if (state$done) return(invisible(NULL))
    if (!proc$is_alive()) {
      status <- tryCatch(proc$get_exit_status(), error = function(e) NA_integer_)
      value <- list(status = status, stdout = read_file(out_file), stderr = read_file(err_file),
                    timeout = FALSE)
      cleanup_files()
      return(finish(value))
    }
    if (Sys.time() > deadline) {
      tryCatch(proc$kill_tree(), error = function(e) tryCatch(proc$kill(), error = function(e) NULL))
      value <- list(status = NA_integer_, stdout = read_file(out_file), stderr = read_file(err_file),
                    timeout = TRUE)
      cleanup_files()
      return(finish(value))
    }
    schedule(poll, interval)
  }
  schedule(poll, interval)
  list(kill = function() {
    if (state$done) return(invisible(NULL))
    state$done <- TRUE
    tryCatch(proc$kill_tree(), error = function(e) tryCatch(proc$kill(), error = function(e) NULL))
    cleanup_files()
    invisible(NULL)
  })
}

.kiro_cli_parse_version <- function(text) {
  text <- paste(as.character(text), collapse = "\n")
  m <- regmatches(text, regexpr("[0-9]+\\.[0-9]+(\\.[0-9]+)?", text))
  if (length(m) == 1L) m else NA_character_
}

.kiro_cli_version_parts <- function(version) {
  parts <- suppressWarnings(as.integer(strsplit(as.character(version), ".", fixed = TRUE)[[1L]]))
  c(parts, 0L, 0L, 0L)[1:3]
}

.kiro_cli_version_at_least <- function(version, major = .kiro_cli_min_major) {
  if (!is.character(version) || length(version) != 1L || is.na(version)) return(FALSE)
  parts <- .kiro_cli_version_parts(version)
  !anyNA(parts) && parts[[1L]] >= major
}

.kiro_cli_version_newer <- function(a, b) {
  if (is.null(a) || is.null(b) || is.na(a) || is.na(b)) return(FALSE)
  x <- .kiro_cli_version_parts(a); y <- .kiro_cli_version_parts(b)
  if (anyNA(x) || anyNA(y)) return(FALSE)
  for (i in 1:3) if (x[[i]] != y[[i]]) return(x[[i]] > y[[i]])
  FALSE
}

# list(available, current, latest); available = FALSE when no update is listed.
.kiro_cli_parse_update_check <- function(text) {
  text <- paste(as.character(text), collapse = "\n")
  pattern <- "Update available:\\s*([0-9][0-9A-Za-z.+-]*)\\s*(\u2192|->)\\s*([0-9][0-9A-Za-z.+-]*)"
  m <- regmatches(text, regexec(pattern, text, perl = TRUE))[[1L]]
  if (length(m) == 4L) return(list(available = TRUE, current = m[[2L]], latest = m[[4L]]))
  list(available = FALSE, current = NULL, latest = NULL)
}

.kiro_cli_resolve <- function(command) {
  if (!isTRUE(.kiro_cli_available(command))) return(NA_character_)
  path <- if (grepl("/", command, fixed = TRUE)) command else unname(Sys.which(command))
  normalizePath(path, mustWork = FALSE)
}

# list(status = "missing" | "supported" | "unsupported", version, engine, path).
.kiro_cli_probe <- function(command = "kiro-cli", run = .kiro_cli_run, force = FALSE) {
  command <- as.character(command)[[1L]]
  path <- .kiro_cli_resolve(command)
  if (is.na(path)) return(list(status = "missing", version = NA_character_, engine = FALSE, path = NA_character_))
  mtime <- as.numeric(file.info(path, extra_cols = FALSE)$mtime)
  cached <- .kiro_cli_probe_cache[[path]]
  if (!isTRUE(force) && is.list(cached) && identical(cached$mtime, mtime)) return(cached$value)
  version_out <- run(path, "--version")
  version <- .kiro_cli_parse_version(version_out$stdout)
  help_out <- run(path, c("acp", "--help"))
  engine <- grepl("--agent-engine", paste(help_out$stdout, help_out$stderr), fixed = TRUE)
  supported <- engine && .kiro_cli_version_at_least(version)
  value <- list(status = if (supported) "supported" else "unsupported",
                version = version, engine = engine, path = path)
  assign(path, list(mtime = mtime, value = value), envir = .kiro_cli_probe_cache)
  args <- if (engine) c("acp", "--agent-engine", "v3") else "acp"
  for (key in unique(c(command, path))) assign(key, args, envir = .kiro_acp_args_cache)
  value
}

.kiro_cli_gate_message <- function(probe) {
  current <- probe$version
  if (!is.character(current) || is.na(current)) current <- "unknown"
  paste0(
    "This addin needs a kiro-cli with the v3 engine (current ", current, "). ",
    "Click \"Upgrade kiro-cli\" above, or run `", .kiro_cli_update_command,
    "` in a terminal, then send the message again."
  )
}

.kiro_cli_read_state <- function(path) {
  value <- tryCatch(.aui_read_json(path), error = function(e) NULL)
  if (is.list(value) && (!length(value) || !is.null(names(value)))) value else list()
}

.kiro_cli_write_state <- function(path, value) {
  value$version <- 1L
  isTRUE(tryCatch({
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
    .aui_write_json_atomic(value, path)
  }, error = function(e) FALSE))
}

.kiro_cli_output_tail <- function(result, limit = 400L,
                                  empty = "kiro-cli update exited without output.") {
  text <- trimws(paste(c(result$stderr, result$stdout), collapse = "\n"))
  text <- gsub("\033\\[[0-9;]*[A-Za-z]", "", text)
  if (!nzchar(text)) text <- empty
  if (nchar(text) > limit) text <- paste0("\u2026", substr(text, nchar(text) - limit + 1L, nchar(text)))
  text
}

# App-level service (one CLI per app). `subscribe(send, on_restart)` registers
# a browser session; `action()` handles that session's notice buttons.
.new_kiro_cli_service <- function(command = "kiro-cli",
                                  probe = NULL,
                                  run_async = .kiro_cli_run_async,
                                  state_path = .kiro_cli_update_path(),
                                  now = Sys.time,
                                  schedule = function(fn, delay) later::later(fn, delay),
                                  on_upgraded = NULL,
                                  check_interval = 86400,
                                  check_delay = 2,
                                  check_timeout = 60,
                                  update_timeout = 600,
                                  install_command = .kiro_cli_install_command(),
                                  install_timeout = 600,
                                  launch_installer = function(on_ready, on_error) {
                                    .claude_kiro_launch_installer(on_ready, on_error)
                                  },
                                  installer_store = .claude_kiro_installer_store,
                                  key_files = .claude_kiro_key_files,
                                  watch_interval = 5) {
  if (is.null(probe)) probe <- function(force = FALSE) .kiro_cli_probe(command, force = force)
  if (!is.character(install_command) || length(install_command) != 1L || is.na(install_command)) {
    install_command <- ""
  }
  store <- installer_store
  state <- new.env(parent = emptyenv())
  state$subscribers <- list()
  state$serial <- 0L
  state$transient <- NULL       # upgrading / upgraded / failed
  state$process <- NULL
  state$checking <- FALSE
  state$disposed <- FALSE
  state$last_status <- NULL
  state$auth <- FALSE           # Plan 189: Kiro answered "not logged in"
  state$launching <- FALSE      # installer starting for "Set Kiro API key"
  state$watching <- FALSE
  state$key_sig <- NULL

  # A CLI that became supported outside the addin (upgraded in a terminal, seen
  # through the path + mtime cache) restarts the Kiro processes once: handlers
  # created while gated (e.g. by opening history) hold the old ACP args.
  safe_probe <- function(force = FALSE, notice_transition = TRUE) {
    p <- tryCatch(probe(force = force), error = function(e) list(status = "missing"))
    previous <- state$last_status
    state$last_status <- p$status
    if (isTRUE(notice_transition) && isTRUE(previous %in% c("unsupported", "missing")) &&
        identical(p$status, "supported") && is.null(state$process)) {
      restart()
    }
    p
  }
  now_num <- function() as.numeric(now())

  update_offer <- function(current) {
    saved <- .kiro_cli_read_state(state_path)
    latest <- saved$latest
    if (!is.character(latest) || length(latest) != 1L) return(NULL)
    if (!.kiro_cli_version_newer(latest, current)) return(NULL)
    if (identical(saved$laterVersion, latest)) return(NULL)
    latest
  }

  installer_running <- function() {
    !is.null(store$handle) && isTRUE(tryCatch(store$handle$alive(), error = function(e) FALSE))
  }

  view <- function() {
    if (!is.null(state$transient)) return(state$transient)
    p <- safe_probe()
    if (identical(p$status, "missing")) {
      v <- list(status = "missing")
      if (nzchar(install_command)) v$command <- install_command
      return(v)
    }
    if (identical(p$status, "supported") && isTRUE(state$auth)) {
      v <- list(status = "auth")
      if (isTRUE(state$launching)) v$starting <- TRUE
      if (installer_running() && is.character(store$url)) v$url <- store$url
      return(v)
    }
    if (identical(p$status, "unsupported")) {
      return(list(status = "unsupported", current = if (is.na(p$version)) NULL else p$version,
                  command = .kiro_cli_update_command))
    }
    if (identical(p$status, "supported")) {
      latest <- update_offer(p$version)
      if (!is.null(latest)) {
        return(list(status = "update", current = p$version, latest = latest,
                    command = .kiro_cli_update_command))
      }
    }
    list(status = "hidden")
  }

  publish <- function() {
    if (state$disposed) return(invisible(NULL))
    value <- view()
    for (sub in state$subscribers) tryCatch(sub$send(value), error = function(e) NULL)
    invisible(value)
  }

  check_due <- function(p) {
    saved <- .kiro_cli_read_state(state_path)
    checked <- suppressWarnings(as.numeric(saved$checkedAt %||% NA))
    if (is.na(checked)) return(TRUE)
    if (!identical(saved$path, p$path) || !identical(saved$current, p$version)) return(TRUE)
    now_num() - checked >= check_interval
  }

  run_check <- function() {
    if (state$disposed || state$checking) return(invisible(NULL))
    p <- safe_probe()
    if (!identical(p$status, "supported") || !check_due(p)) return(invisible(NULL))
    state$checking <- TRUE
    tryCatch(run_async(p$path, c("update", "--check"), timeout = check_timeout,
      on_done = function(result) {
        state$checking <- FALSE
        if (state$disposed) return(invisible(NULL))
        saved <- .kiro_cli_read_state(state_path)
        saved$checkedAt <- now_num()
        saved$path <- p$path
        saved$current <- p$version
        ok <- identical(as.integer(result$status), 0L) && !isTRUE(result$timeout)
        parsed <- if (ok) .kiro_cli_parse_update_check(result$stdout) else NULL
        saved$latest <- if (isTRUE(parsed$available)) parsed$latest else NULL
        .kiro_cli_write_state(state_path, saved)
        publish()
      }), error = function(e) state$checking <- FALSE)
    invisible(NULL)
  }

  restart <- function() {
    if (is.function(on_upgraded)) tryCatch(on_upgraded(), error = function(e) NULL)
    for (sub in state$subscribers) {
      if (is.function(sub$on_restart)) tryCatch(sub$on_restart(), error = function(e) NULL)
    }
    invisible(NULL)
  }

  upgrade <- function() {
    if (!is.null(state$process)) return(publish())
    p <- safe_probe()
    if (identical(p$status, "missing")) return(publish())
    offered <- tryCatch(view()$latest, error = function(e) NULL)
    state$transient <- list(status = "upgrading", current = if (is.na(p$version)) NULL else p$version,
                            latest = offered, command = .kiro_cli_update_command)
    publish()
    handle <- tryCatch(run_async(p$path, c("update", "--non-interactive"), timeout = update_timeout,
      on_done = function(result) {
        state$process <- NULL
        if (state$disposed) return(invisible(NULL))
        ok <- identical(as.integer(result$status), 0L) && !isTRUE(result$timeout)
        if (!ok) {
          message <- if (isTRUE(result$timeout)) {
            sprintf("kiro-cli update did not finish within %s seconds.", format(update_timeout))
          } else .kiro_cli_output_tail(result)
          state$transient <- list(status = "failed", kind = "upgrade", message = message,
                                  command = .kiro_cli_update_command)
          return(publish())
        }
        .kiro_cli_probe_reset()
        .kiro_acp_args_cache_reset()
        after <- safe_probe(force = TRUE, notice_transition = FALSE)
        saved <- .kiro_cli_read_state(state_path)
        saved$checkedAt <- now_num()
        saved$path <- after$path
        saved$current <- after$version
        saved$latest <- NULL
        .kiro_cli_write_state(state_path, saved)
        if (!identical(after$status, "supported")) {
          state$transient <- list(
            status = "failed", kind = "upgrade",
            message = paste0("kiro-cli was updated but still lacks the v3 engine (current ",
                             if (is.na(after$version)) "unknown" else after$version, ")."),
            command = .kiro_cli_update_command)
          return(publish())
        }
        restart()
        state$transient <- list(status = "upgraded", current = after$version)
        publish()
      }), error = function(e) {
        state$transient <- list(status = "failed", kind = "upgrade", message = conditionMessage(e),
                                command = .kiro_cli_update_command)
        NULL
      })
    if (identical(state$transient$status, "upgrading")) state$process <- handle
    if (!identical(state$transient$status, "upgrading")) publish()
    invisible(NULL)
  }

  # Plan 189: "Install kiro-cli" runs the official installer in the background,
  # only after the user confirmed the command shown in the notice.
  install_failed <- function(message) {
    list(status = "failed", kind = "install", message = message, command = install_command)
  }
  install <- function() {
    if (!is.null(state$process) || !nzchar(install_command)) return(publish())
    if (!identical(safe_probe()$status, "missing")) return(publish())
    state$transient <- list(status = "installing", command = install_command)
    publish()
    shell <- unname(Sys.which("bash"))
    if (!nzchar(shell)) shell <- "/bin/bash"
    handle <- tryCatch(run_async(shell, c("-c", install_command), timeout = install_timeout,
      on_done = function(result) {
        state$process <- NULL
        if (state$disposed) return(invisible(NULL))
        ok <- identical(as.integer(result$status), 0L) && !isTRUE(result$timeout)
        if (!ok) {
          message <- if (isTRUE(result$timeout)) {
            sprintf("The installer did not finish within %s seconds.", format(install_timeout))
          } else .kiro_cli_output_tail(result, empty = "The installer exited without output.")
          state$transient <- install_failed(message)
          return(publish())
        }
        .kiro_cli_probe_reset()
        .kiro_acp_args_cache_reset()
        .kiro_cli_use_local_bin(command)
        after <- safe_probe(force = TRUE, notice_transition = FALSE)
        if (!identical(after$status, "supported")) {
          state$transient <- install_failed(if (identical(after$status, "missing")) {
            "The installer finished, but kiro-cli was not found (looked on PATH and in ~/.local/bin)."
          } else {
            paste0("The installed kiro-cli lacks the v3 engine (current ",
                   if (is.na(after$version)) "unknown" else after$version, ").")
          })
          return(publish())
        }
        restart()
        state$transient <- list(status = "installed", current = after$version)
        publish()
      }), error = function(e) {
        state$transient <- install_failed(conditionMessage(e))
        NULL
      })
    if (identical(state$transient$status, "installing")) state$process <- handle else publish()
    invisible(NULL)
  }

  # Plan 189: "Set Kiro API key" opens the shipped installer (Part 2 writes the
  # `export KIRO_API_KEY=` line of ~/.bashrc); a changed key file restarts the
  # Kiro processes, which read the key when they start (R/kiro-api-key.R).
  key_signature <- function() {
    files <- tryCatch(key_files(), error = function(e) character())
    unname(as.numeric(suppressWarnings(file.mtime(files))))
  }
  watch <- function() {
    if (state$disposed) { state$watching <- FALSE; return(invisible(NULL)) }
    if (!identical(key_signature(), state$key_sig)) {
      state$watching <- FALSE
      state$auth <- FALSE
      restart()
      state$transient <- list(status = "key_saved")
      return(publish())
    }
    if (!installer_running()) { state$watching <- FALSE; return(invisible(NULL)) }
    schedule(watch, watch_interval)
  }
  start_watch <- function() {
    if (isTRUE(state$watching)) return(invisible(NULL))
    state$watching <- TRUE
    schedule(watch, watch_interval)
  }
  set_key <- function() {
    if (is.null(state$key_sig) || !isTRUE(state$watching)) state$key_sig <- key_signature()
    if (installer_running()) { start_watch(); return(publish()) }
    if (isTRUE(state$launching)) return(publish())
    state$launching <- TRUE
    state$transient <- NULL
    publish()
    handle <- tryCatch(launch_installer(
      on_ready = function(url) {
        if (state$disposed) return(invisible(NULL))
        state$launching <- FALSE
        store$url <- as.character(url)[[1L]]
        start_watch()
        publish()
      },
      on_error = function(message) {
        if (state$disposed) return(invisible(NULL))
        state$launching <- FALSE
        store$handle <- NULL
        store$url <- NULL
        state$transient <- list(status = "failed", kind = "key", message = as.character(message))
        publish()
      }), error = function(e) {
        state$launching <- FALSE
        state$transient <- list(status = "failed", kind = "key", message = conditionMessage(e))
        NULL
      })
    if (!is.null(handle) && is.null(state$transient)) store$handle <- handle
    publish()
  }

  action <- function(name, ...) {
    if (state$disposed || !is.character(name) || length(name) != 1L) return(invisible(NULL))
    switch(name,
      ready = NULL,
      upgrade = return(upgrade()),
      install = return(install()),
      set_key = return(set_key()),
      later = {
        current <- view()
        if (identical(current$status, "update")) {
          saved <- .kiro_cli_read_state(state_path)
          saved$laterVersion <- current$latest
          .kiro_cli_write_state(state_path, saved)
        }
      },
      dismiss = {
        busy <- isTRUE(state$transient$status %in% c("upgrading", "installing"))
        if (!is.null(state$transient)) {
          if (!busy) state$transient <- NULL
        } else if (isTRUE(state$auth)) {
          state$auth <- FALSE
        }
      },
      recheck = {
        if (is.null(state$process)) state$transient <- NULL
        safe_probe(force = TRUE)
      },
      NULL
    )
    publish()
  }

  subscribe <- function(send, on_restart = NULL) {
    state$serial <- state$serial + 1L
    key <- as.character(state$serial)
    state$subscribers[[key]] <- list(send = send, on_restart = on_restart)
    function() {
      state$subscribers[[key]] <- NULL
      invisible(NULL)
    }
  }

  bind <- function(session, input_id, on_restart = NULL) {
    input_id <- as.character(input_id)[[1L]]
    unsubscribe <- subscribe(function(value) {
      session$sendCustomMessage(paste0(input_id, ":kiro-cli-status"), value)
    }, on_restart = on_restart)
    input_name <- paste0(input_id, "_kiro_cli_action")
    shiny::observeEvent(session$input[[input_name]], {
      msg <- session$input[[input_name]]
      name <- if (is.list(msg)) msg$action else msg
      if (identical(name, "ready")) {
        tryCatch(session$sendCustomMessage(paste0(input_id, ":kiro-cli-status"), view()),
                 error = function(e) NULL)
      } else {
        action(name)
      }
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
    session$onSessionEnded(function() unsubscribe())
    invisible(TRUE)
  }

  list(
    gate = function() {
      p <- safe_probe()
      if (identical(p$status, "unsupported")) .kiro_cli_gate_message(p) else NULL
    },
    view = view,
    config = function() list(version = 1L, state = view()),
    start = function() {
      schedule(run_check, check_delay)
      invisible(NULL)
    },
    action = action,
    report_auth = function() {
      if (state$disposed) return(invisible(NULL))
      state$auth <- TRUE
      publish()
    },
    subscribe = subscribe,
    bind = bind,
    running = function() state$process,
    dispose = function() {
      state$disposed <- TRUE
      if (!is.null(state$process)) tryCatch(state$process$kill(), error = function(e) NULL)
      state$process <- NULL
      state$subscribers <- list()
      invisible(NULL)
    }
  )
}

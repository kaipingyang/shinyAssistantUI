# claude-kiro launcher check for the addin.
#
# The package ships a copy of the team's setup-claude-kiro installer
# (inst/claude-kiro, kept in sync by tools/sync-claude-kiro.sh). The addin
# compares the user's ~/.local/bin/claude-kiro with it. Only a launcher that is
# one of the earlier released versions counts as outdated; a launcher this
# package does not know (edited by hand, or newer than the package) is left
# alone, so the addin never offers a downgrade. On request it starts the
# installer Shiny app from the shipped copy; the user upgrades there.

.claude_kiro_copy_dir <- function() {
  system.file("claude-kiro", "setup-claude-kiro", package = "shinyAssistantUI")
}

.claude_kiro_user_launcher <- function(home = Sys.getenv("HOME", unset = "~")) {
  file.path(home, ".local", "bin", "claude-kiro")
}

.claude_kiro_sha256 <- function(path) {
  if (requireNamespace("digest", quietly = TRUE)) {
    return(digest::digest(file = path, algo = "sha256"))
  }
  out <- tryCatch(system2("sha256sum", shQuote(path), stdout = TRUE, stderr = FALSE),
                  error = function(e) character())
  if (!length(out)) return(NA_character_)
  sub(" .*$", "", out[[1L]])
}

# Returns list(status = "current" | "outdated" | "missing" | "unknown" | "unavailable").
.claude_kiro_status <- function(user_launcher = .claude_kiro_user_launcher(),
                                copy_dir = .claude_kiro_copy_dir()) {
  shipped <- file.path(copy_dir, "bin", "claude-kiro")
  meta_path <- file.path(dirname(copy_dir), "SOURCE.json")
  if (!nzchar(copy_dir) || !file.exists(shipped) || !file.exists(meta_path)) {
    return(list(status = "unavailable"))
  }
  if (!file.exists(user_launcher)) return(list(status = "missing"))
  meta <- tryCatch(jsonlite::fromJSON(meta_path, simplifyVector = TRUE),
                   error = function(e) NULL)
  if (is.null(meta)) return(list(status = "unavailable"))
  user_hash <- .claude_kiro_sha256(user_launcher)
  if (is.na(user_hash)) return(list(status = "unknown"))
  if (identical(user_hash, .claude_kiro_sha256(shipped))) return(list(status = "current"))
  if (user_hash %in% as.character(meta$previous_launchers)) return(list(status = "outdated"))
  list(status = "unknown")
}

.claude_kiro_rserver_url <- function(port) {
  bin <- "/usr/lib/rstudio-server/bin/rserver-url"
  if (!file.exists(bin)) return(NULL)
  out <- tryCatch(
    suppressWarnings(system2(bin, c("-l", as.character(port)), stdout = TRUE, stderr = FALSE)),
    error = function(e) character()
  )
  out <- trimws(out)
  out <- out[grepl("^https?://", out)]
  if (length(out)) out[[1L]] else NULL
}

# Address the browser can open: Workbench proxy URL, else RStudio's translated
# URL, else plain localhost (desktop or a forwarded port).
.claude_kiro_public_url <- function(port,
                                    rserver_url = .claude_kiro_rserver_url,
                                    translate = function(u) {
                                      rstudioapi::translateLocalUrl(u, absolute = TRUE)
                                    }) {
  local <- paste0("http://127.0.0.1:", as.integer(port), "/")
  url <- tryCatch(rserver_url(port), error = function(e) NULL)
  if (is.character(url) && length(url) == 1L && nzchar(url)) return(url)
  url <- tryCatch(translate(local), error = function(e) NULL)
  if (is.character(url) && length(url) == 1L && grepl("^https?://", url)) return(url)
  local
}

# Starts the shipped installer app in its own R process and calls on_ready(url)
# once it answers, or on_error(message). Never blocks the addin's event loop.
.claude_kiro_launch_installer <- function(on_ready, on_error,
                                          copy_dir = .claude_kiro_copy_dir(),
                                          port = .claude_random_port(),
                                          timeout = 120,
                                          libpath = .libPaths(),
                                          public_url = .claude_kiro_public_url,
                                          r_bg = callr::r_bg) {
  if (!nzchar(copy_dir) || !file.exists(file.path(copy_dir, "app.R"))) {
    on_error("The claude-kiro installer is not included in this shinyAssistantUI build.")
    return(NULL)
  }
  needed <- c("callr", "shiny", "bslib", "processx", "later")
  missing <- needed[!vapply(needed, requireNamespace, logical(1), quietly = TRUE)]
  if (length(missing)) {
    on_error(paste0("The installer needs these R packages: ", paste(missing, collapse = ", ")))
    return(NULL)
  }
  # The app finds lib/ and bin/ from CLAUDE_KIRO_SETUP_DIR first (no folder
  # scan); the rest of the environment is callr's default.
  proc <- r_bg(
    function(dir, port) {
      shiny::runApp(dir, port = port, host = "127.0.0.1", launch.browser = FALSE)
    },
    args = list(dir = copy_dir, port = as.integer(port)),
    libpath = libpath, supervise = TRUE, stdout = NULL, stderr = NULL,
    env = c(callr::rcmd_safe_env(), CLAUDE_KIRO_SETUP_DIR = copy_dir)
  )
  deadline <- Sys.time() + timeout
  poll <- function() {
    if (!proc$is_alive()) {
      on_error("The installer app stopped while starting.")
      return(invisible(NULL))
    }
    if (isTRUE(.copilot_api_port_open(host = "127.0.0.1", port = port))) {
      on_ready(public_url(port))
      return(invisible(NULL))
    }
    if (Sys.time() > deadline) {
      try(proc$kill(), silent = TRUE)
      on_error(sprintf("The installer app did not start within %d seconds.", as.integer(timeout)))
      return(invisible(NULL))
    }
    later::later(poll, 0.25)
  }
  later::later(poll, 0.25)
  list(alive = function() proc$is_alive(), kill = function() try(proc$kill(), silent = TRUE))
}

# One installer per R process (the addin's Background Job). The handle lives here,
# not in a session: callr kills a process whose handle is garbage collected, so a
# dropped handle used to close the installer while the user was pasting the key.
.claude_kiro_installer_store <- new.env(parent = emptyenv())

.claude_kiro_key_files <- function() path.expand(c("~/.bashrc", "~/.Renviron"))

# Addin-only binding. UI states: hidden | missing | outdated | opening | installer | failed.
# "missing" (no ~/.local/bin/claude-kiro) offers the same installer to install it.
.new_claude_kiro_addin_plugin <- function(
    status = function() .claude_kiro_status(),
    launch_installer = function(on_ready, on_error) {
      .claude_kiro_launch_installer(on_ready, on_error)
    },
    schedule = function(fn, delay) later::later(fn, delay),
    recheck_interval = 5,
    backend = function() "kiro",
    set_backend = NULL,
    on_launcher_current = NULL,
    registry = NULL,
    key_files = .claude_kiro_key_files,
    installer_store = .claude_kiro_installer_store) {
  # Open sessions of one addin app share `registry`, so a backend switch in one
  # session is shown in all of them.
  if (is.null(registry)) registry <- new.env(parent = emptyenv())
  key <- paste0("kiro-", .diagnostics_hex_token() %||% as.character(stats::runif(1)))
  state <- new.env(parent = emptyenv())
  state$dismissed <- FALSE
  store <- installer_store
  state$watching <- FALSE
  state$setup_sig <- NULL
  state$request_id <- NULL
  state$session <- NULL
  state$input_id <- NULL
  state$disposed <- FALSE

  safe_status <- function() {
    value <- tryCatch(status()$status, error = function(e) "unknown")
    if (is.character(value) && length(value) == 1L) value else "unknown"
  }
  current_backend <- function() tryCatch(as.character(backend())[[1L]], error = function(e) "kiro")
  view <- function(launcher = safe_status()) {
    if (!identical(current_backend(), "kiro") && is.null(store$handle)) return(list(status = "hidden"))
    if (state$dismissed && is.null(store$handle)) return(list(status = "hidden"))
    if (identical(launcher, "current")) return(list(status = "hidden"))
    if (identical(launcher, "missing")) return(list(status = "missing"))
    if (!identical(launcher, "outdated") && is.null(store$handle)) {
      return(list(status = "hidden"))
    }
    list(status = "outdated")
  }
  state$latest <- view()
  state$latest$backend <- current_backend()

  publish <- function(value) {
    if (state$disposed) return(invisible(NULL))
    if (!is.null(state$request_id)) value$requestId <- state$request_id
    value$backend <- current_backend()
    state$latest <- value
    if (!is.null(state$session)) {
      state$session$sendCustomMessage(paste0(state$input_id, ":claude-kiro-status"), value)
    }
    invisible(value)
  }

  installer_running <- function() {
    !is.null(store$handle) && isTRUE(tryCatch(store$handle$alive(), error = function(e) FALSE))
  }

  # What the installer changes: the launcher, and the files holding the Kiro API key.
  setup_signature <- function(launcher) {
    files <- tryCatch(key_files(), error = function(e) character())
    list(launcher = launcher,
         keys = unname(as.numeric(suppressWarnings(file.mtime(files)))))
  }
  setup_changed <- function() {
    if (is.function(on_launcher_current)) tryCatch(on_launcher_current(), error = function(e) NULL)
  }
  # While the installer is open, look again every few seconds: hide the notice
  # once the launcher is current, and retry the Kiro proxy whenever the launcher
  # or the key changes (the key is pasted after the install). The installer
  # stays open until the user closes it.
  watch <- function() {
    if (state$disposed || is.null(store$handle)) {
      state$watching <- FALSE
      return(invisible(NULL))
    }
    launcher <- safe_status()
    sig <- setup_signature(launcher)
    changed <- !identical(sig, state$setup_sig)
    state$setup_sig <- sig
    if (changed && identical(launcher, "current")) {
      publish(list(status = "hidden"))
      setup_changed()
    }
    if (!installer_running()) {
      store$handle <- NULL
      store$url <- NULL
      state$watching <- FALSE
      if (!changed) publish(view(launcher))
      return(invisible(NULL))
    }
    schedule(watch, recheck_interval)
  }
  start_watch <- function() {
    if (state$watching) return(invisible(NULL))
    state$watching <- TRUE
    schedule(watch, recheck_interval)
  }

  upgrade <- function(request_id) {
    state$request_id <- request_id
    state$setup_sig <- setup_signature(safe_status())
    if (installer_running()) {
      start_watch()
      # Reuse it: ready, or still starting (its on_ready will publish the URL).
      publish(if (!is.null(store$url)) {
        list(status = "installer", url = store$url)
      } else list(status = "opening"))
      return(invisible(NULL))
    }
    publish(list(status = "opening"))
    started <- FALSE
    handle <- tryCatch(launch_installer(
      on_ready = function(url) {
        if (state$disposed) return(invisible(NULL))
        store$url <- url
        publish(list(status = "installer", url = url))
        if (!started) { started <<- TRUE; start_watch() }
      },
      on_error = function(message) {
        if (state$disposed) return(invisible(NULL))
        store$handle <- NULL
        store$url <- NULL
        publish(list(status = "failed", message = as.character(message)))
      }
    ), error = function(e) {
      publish(list(status = "failed", message = conditionMessage(e)))
      NULL
    })
    if (!is.null(handle) && identical(state$latest$status, "failed")) handle <- NULL
    if (!is.null(handle)) store$handle <- handle
    invisible(NULL)
  }

  bind <- function(session, input_id) {
    state$session <- session
    state$input_id <- as.character(input_id)[[1L]]
    input_name <- paste0(state$input_id, "_claude_kiro_action")
    shiny::observeEvent(session$input[[input_name]], {
      msg <- session$input[[input_name]]
      action <- if (is.list(msg)) msg$action else msg
      request_id <- if (is.list(msg) && is.character(msg$requestId)) msg$requestId else NULL
      if (!is.character(action) || length(action) != 1L) return()
      switch(action,
        ready = publish(if (state$latest$status %in% c("opening", "installer", "failed"))
          state$latest else view()),
        recheck = {
          launcher <- safe_status()
          publish(if (!identical(launcher, "current") && installer_running() &&
                        !is.null(store$url)) {
            list(status = "installer", url = store$url)
          } else view(launcher))
        },
        dismiss = {
          state$dismissed <- TRUE
          publish(list(status = "hidden"))
        },
        upgrade = upgrade(request_id),
        set_backend = {
          value <- if (is.list(msg)) msg$value else NULL
          if (is.function(set_backend) && is.character(value) && length(value) == 1L &&
              value %in% .addin_backend_choices()) {
            tryCatch(set_backend(value), error = function(e) NULL)
          }
          for (other in mget(ls(registry, all.names = TRUE), envir = registry)) {
            tryCatch(other$refresh(), error = function(e) NULL)
          }
        },
        NULL
      )
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
    session$onSessionEnded(function() {
      state$session <- NULL
      invisible(NULL)
    })
    invisible(TRUE)
  }

  plugin <- list(
    config = function() list(version = 1L, state = state$latest),
    bind = bind,
    refresh = function() {
      if (state$disposed) return(invisible(NULL))
      publish(if (installer_running() && !is.null(store$url)) {
        list(status = "installer", url = store$url)
      } else view())
    },
    dispose = function() {
      if (exists(key, envir = registry, inherits = FALSE)) rm(list = key, envir = registry)
      state$disposed <- TRUE
      # The installer outlives this page (a reload must not close it); it ends
      # with the Background Job, or when the user closes it.
      invisible(NULL)
    }
  )
  assign(key, plugin, envir = registry)
  plugin
}

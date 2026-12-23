# Model backend for Claude connections.
#
# The `claude` CLI keeps only the last --settings it is given, so a backend's
# ANTHROPIC_* values must travel in the same --settings value as everything
# else the handler sets (Strict mode's permissions, the caller's settings).
# A backend is list(settings_env = <named list>, env = <named list>):
# settings_env goes into --settings (it overrides ~/.claude/settings.json and
# the inherited process environment); env is added to the CLI process
# environment (later values win).

.claude_settings_object <- function(settings) {
  if (is.null(settings)) return(list())
  if (is.list(settings)) return(settings)
  text <- trimws(as.character(settings)[[1L]])
  if (!startsWith(text, "{")) {
    if (!file.exists(text)) stop("Claude settings must be JSON text or a JSON file: ", text, call. = FALSE)
    text <- paste(readLines(text, warn = FALSE, encoding = "UTF-8"), collapse = "\n")
  }
  value <- jsonlite::fromJSON(text, simplifyVector = FALSE)
  if (!is.list(value)) stop("Claude settings must be a JSON object.", call. = FALSE)
  value
}

.claude_connection_settings <- function(base, ask_all = FALSE, backend = NULL) {
  strict <- '{"permissions":{"ask":["*"]}}'
  settings_env <- backend$settings_env
  if (!length(settings_env)) return(if (isTRUE(ask_all)) strict else base)
  value <- if (isTRUE(ask_all)) list(permissions = list(ask = list("*"))) else .claude_settings_object(base)
  env <- value$env
  if (!is.list(env)) env <- list()
  for (name in names(settings_env)) env[[name]] <- as.character(settings_env[[name]])
  value$env <- env
  as.character(jsonlite::toJSON(value, auto_unbox = TRUE))
}

.claude_connection_env <- function(base, backend = NULL) {
  env <- c(as.list(base), as.list(backend$env))
  if (!length(env)) return(NULL)
  env[!duplicated(names(env), fromLast = TRUE)]
}

# The claude-kiro overlay (~/.local/opt/kiro-rs/claude-settings.json) holds the
# proxy address, its client token and the models. The Kiro key itself stays in
# the proxy; KIRO_API_KEY is cleared so Claude Code's tools cannot read it.
# ANTHROPIC_* values inherited by the R session (e.g. ANTHROPIC_API_KEY from
# ~/.Renviron) are cleared too, as the claude-kiro launcher unsets them: with
# ANTHROPIC_API_KEY set Claude Code sends x-api-key next to the overlay's
# bearer token and kiro.rs answers 401. The SDK cannot remove an inherited
# variable, only append a later value, and the claude CLI takes the last
# value of a repeated name; an empty value sends the same headers as an unset
# one (checked against a local server with claude 2.1.x).
.claude_kiro_backend <- function(overlay, inherited = names(Sys.getenv())) {
  if (!is.character(overlay) || length(overlay) != 1L || !file.exists(overlay)) {
    stop("The claude-kiro overlay was not found: ", overlay %||% "", call. = FALSE)
  }
  env <- tryCatch(jsonlite::fromJSON(overlay, simplifyVector = FALSE)$env, error = function(e) NULL)
  if (!is.list(env) || !is.character(env$ANTHROPIC_BASE_URL)) {
    stop("The claude-kiro overlay has no ANTHROPIC_BASE_URL: ", overlay, call. = FALSE)
  }
  settings_env <- lapply(env, as.character)
  clear <- setdiff(grep("^ANTHROPIC_", inherited, value = TRUE), names(settings_env))
  clear_env <- stats::setNames(as.list(rep("", length(clear))), clear)
  list(settings_env = settings_env, env = c(clear_env, list(KIRO_API_KEY = "")))
}

.kiro_monotonic_now <- function() as.numeric(proc.time()[["elapsed"]])

.kiro_spawn_ensure_proxy <- function(launcher) {
  processx::process$new("bash", c(launcher, "--ensure-proxy"),
                        stdout = "|", stderr = "|", cleanup = FALSE)
}

# Same interface as the copilot service (start/retry/set_auto_start/dispose and
# list(status, autoStart, message) publications), plus overlay(). Runs
# `claude-kiro --ensure-proxy` in a child process and polls it with `schedule`,
# so the event loop is never blocked while the proxy starts. The proxy keeps
# running after the addin stops (claude-kiro --stop-proxy stops it).
.new_kiro_proxy_service <- function(publish,
                                    launcher = .claude_kiro_user_launcher(),
                                    spawn = .kiro_spawn_ensure_proxy,
                                    schedule = function(fn, delay) later::later(fn, delay),
                                    now = .kiro_monotonic_now,
                                    timeout = 60,
                                    poll_interval = 0.1) {
  state <- new.env(parent = emptyenv())
  state$generation <- 0L
  state$disposed <- FALSE
  state$overlay <- NULL
  state$proc <- NULL

  emit <- function(status, message = NULL, generation = state$generation) {
    if (state$disposed || !identical(generation, state$generation)) return(invisible(NULL))
    payload <- list(status = status, autoStart = TRUE, label = "Kiro proxy")
    if (!is.null(message) && nzchar(message)) payload$message <- message
    publish(payload)
    invisible(payload)
  }
  supports_service <- function() {
    text <- tryCatch(readLines(launcher, warn = FALSE), error = function(e) character())
    any(grepl("--ensure-proxy)", text, fixed = TRUE))
  }
  stop_proc <- function() {
    if (!is.null(state$proc)) try(state$proc$kill(), silent = TRUE)
    state$proc <- NULL
  }

  poll <- function(generation, deadline) {
    if (state$disposed || !identical(generation, state$generation)) return(invisible(NULL))
    proc <- state$proc
    if (isTRUE(tryCatch(proc$is_alive(), error = function(e) FALSE))) {
      if (now() >= deadline) {
        stop_proc()
        emit("failed", sprintf("claude-kiro did not start the Kiro proxy within %d seconds.",
                               as.integer(timeout)), generation)
        return(invisible(NULL))
      }
      schedule(function() poll(generation, deadline), poll_interval)
      return(invisible(NULL))
    }
    out <- tryCatch(proc$read_all_output_lines(), error = function(e) character())
    err <- tryCatch(proc$read_all_error_lines(), error = function(e) character())
    state$proc <- NULL
    hit <- regmatches(out, regexec("^PROXY\\|([0-9]+)\\|(.+)$", out))
    hit <- Filter(function(x) length(x) == 3L, hit)
    if (length(hit)) {
      state$overlay <- hit[[1L]][[3L]]
      emit("ready", sprintf("Kiro proxy is ready on port %s", hit[[1L]][[2L]]), generation)
    } else {
      err <- trimws(err[nzchar(trimws(err))])
      emit("failed", if (length(err)) utils::tail(err, 1L) else
        "claude-kiro --ensure-proxy did not report the proxy.", generation)
    }
    invisible(NULL)
  }

  start <- function(force = FALSE) {
    if (state$disposed) return(invisible(NULL))
    state$generation <- state$generation + 1L
    generation <- state$generation
    stop_proc()
    state$overlay <- NULL
    emit("checking", "Checking the Kiro proxy", generation)
    if (!file.exists(launcher)) {
      emit("failed", "claude-kiro is not installed. Install it to use Kiro models.", generation)
      return(invisible(NULL))
    }
    if (!supports_service()) {
      emit("failed", "This is an older claude-kiro without --ensure-proxy. Upgrade claude-kiro.", generation)
      return(invisible(NULL))
    }
    proc <- tryCatch(spawn(launcher), error = function(e) e)
    if (inherits(proc, "error")) {
      emit("failed", conditionMessage(proc), generation)
      return(invisible(NULL))
    }
    state$proc <- proc
    emit("starting", "Starting the Kiro proxy", generation)
    deadline <- now() + timeout
    schedule(function() poll(generation, deadline), 0)
    invisible(NULL)
  }

  list(
    start = start,
    retry = function() start(force = TRUE),
    set_auto_start = function(value) invisible(TRUE),
    overlay = function() state$overlay,
    dispose = function() {
      state$disposed <- TRUE
      state$generation <- state$generation + 1L
      stop_proc()
      invisible(NULL)
    }
  )
}

# ── Backend choice (addin) ───────────────────────────────────────────────────
# Kept in its own small file (~/.claude_addin/backend.json) rather than the
# revisioned settings document. "kiro" (default) or "copilot" (copilot-api,
# being retired). Unreadable files fall back to the default.
.addin_backend_choices <- function() c("kiro", "copilot")

.addin_backend_path <- function(home = NULL) {
  if (is.null(home)) {
    # Verification scripts point this elsewhere so they never change the user's choice.
    override <- Sys.getenv("SHINYASSISTANTUI_BACKEND_FILE", unset = "")
    if (nzchar(override)) return(override)
    return(.aui_storage_path("backend"))
  }
  .aui_storage_path("backend", home = home)
}

.read_addin_backend <- function(home = NULL) {
  path <- .addin_backend_path(home)
  value <- if (file.exists(path)) {
    tryCatch(jsonlite::fromJSON(path, simplifyVector = TRUE)$backend, error = function(e) NULL)
  }
  if (is.character(value) && length(value) == 1L && value %in% .addin_backend_choices()) value else "kiro"
}

.write_addin_backend <- function(value, home = NULL) {
  if (!is.character(value) || length(value) != 1L || !value %in% .addin_backend_choices()) return(FALSE)
  path <- .addin_backend_path(home)
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  tmp <- paste0(path, ".tmp-", Sys.getpid())
  ok <- tryCatch({
    writeLines(as.character(jsonlite::toJSON(list(backend = value), auto_unbox = TRUE)), tmp)
    file.rename(tmp, path)
  }, error = function(e) FALSE)
  if (!isTRUE(ok)) unlink(tmp)
  isTRUE(ok)
}

# Service for the addin's status banner and send gating: delegates to the
# copilot-api service or the Kiro proxy service, depending on `backend()` at
# each start/retry, so switching backend swaps the running service.
.new_backend_service <- function(auto_start, publish, backend,
                                 copilot_factory = function(auto_start, publish) {
                                   .new_copilot_service(auto_start = auto_start, publish = publish)
                                 },
                                 kiro_factory = function(publish) .new_kiro_proxy_service(publish)) {
  state <- new.env(parent = emptyenv())
  state$auto <- isTRUE(auto_start)
  state$kind <- NULL
  state$inner <- NULL
  state$disposed <- FALSE
  ensure <- function() {
    kind <- tryCatch(backend(), error = function(e) "kiro")
    if (!identical(kind, state$kind)) {
      if (!is.null(state$inner)) state$inner$dispose()
      state$inner <- if (identical(kind, "copilot")) copilot_factory(state$auto, publish) else kiro_factory(publish)
      state$kind <- kind
      return(TRUE)
    }
    FALSE
  }
  list(
    start = function(force = FALSE) {
      if (state$disposed) return(invisible(NULL))
      ensure(); state$inner$start(); invisible(NULL)
    },
    retry = function() {
      if (state$disposed) return(invisible(NULL))
      if (ensure()) state$inner$start() else state$inner$retry()
      invisible(NULL)
    },
    set_auto_start = function(value) {
      state$auto <- isTRUE(value)
      if (!state$disposed && identical(state$kind, "copilot")) state$inner$set_auto_start(state$auto)
      invisible(state$auto)
    },
    overlay = function() {
      if (identical(state$kind, "kiro") && is.function(state$inner$overlay)) state$inner$overlay() else NULL
    },
    dispose = function() {
      state$disposed <- TRUE
      if (!is.null(state$inner)) state$inner$dispose()
      invisible(NULL)
    }
  )
}

# Spec addin-backend-decoupling task 3.1: "Kiro Chat" / "Kiro Workspace" run the
# same addin shell (.claude_chat_app) with the Kiro backend adapter.

kiro_addin_peer <- function() {
  path <- test_path("fixtures", "fake_kiro_peer.R")
  skip_if_not(file.exists(path))
  normalizePath(path)
}

kiro_addin_pump <- function(condition, seconds = 15) {
  deadline <- Sys.time() + seconds
  while (!isTRUE(condition()) && Sys.time() < deadline) later::run_now(0.01)
  isTRUE(condition())
}

kiro_addin_header <- function(dir, id, cwd, updated, title = paste("Title", id)) {
  header <- list(session_id = id, cwd = cwd, created_at = updated, updated_at = updated,
                 title = title, session_created_reason = "subagent",
                 session_state = list(version = "v1"))
  writeLines(jsonlite::toJSON(header, auto_unbox = TRUE, null = "null", pretty = TRUE),
             file.path(dir, paste0(id, ".json")))
}

kiro_addin_calls <- function() {
  calls <- new.env(parent = emptyenv())
  calls$log <- list()
  calls
}
kiro_addin_log <- function(calls, name, args = list()) {
  calls$log[[length(calls$log) + 1L]] <- list(name = name, args = args)
}
kiro_addin_args <- function(calls, name) {
  lapply(Filter(function(x) identical(x$name, name), calls$log), `[[`, "args")
}

no_claude <- function(name) function(...) stop("Claude-only construction in Kiro shell: ", name)

# Mocks the IDE / endpoint pieces (as test-addin-adapter-routing.R does) and
# makes every Claude-only constructor fail loudly. The Kiro adapter is the real
# one (wrapped by a teardown spy) driving the fake ACP peer.
local_kiro_shell_mocks <- function(calls, env = parent.frame()) {
  real_kiro_adapter <- kiro_adapter
  local_mocked_bindings(
    kiro_adapter = function(options = list(), sessions_root = NULL) {
      calls$adapter_options <- options
      a <- real_kiro_adapter(options = options, sessions_root = sessions_root)
      real_teardown <- a$teardown
      a$teardown <- function() {
        kiro_addin_log(calls, "teardown")
        real_teardown()
      }
      calls$adapter <- a
      a
    },
    make_claude_handler = no_claude("make_claude_handler"),
    claude_adapter = no_claude("claude_adapter"),
    .claude_backend_static = no_claude(".claude_backend_static"),
    load_claude_skills = no_claude("load_claude_skills"),
    list_claude_sessions = no_claude("list_claude_sessions"),
    make_claude_session_loader = no_claude("make_claude_session_loader"),
    .addin_form_allowed_tools = no_claude(".addin_form_allowed_tools"),
    .addin_append_system_prompt = no_claude(".addin_append_system_prompt"),
    .new_copilot_addin_plugin = no_claude(".new_copilot_addin_plugin"),
    .new_claude_kiro_addin_plugin = no_claude(".new_claude_kiro_addin_plugin"),
    .addin_run_r_server = function(console_url) list(
      type = "stdio", command = "Rscript", args = list("run_r.R"),
      env = list(CLAUDE_ADDIN_CONSOLE_URL = console_url)
    ),
    .new_run_r_review_service = function(...) list(close = function() TRUE),
    .start_run_r_review_server = function(...) list(close = function() TRUE),
    .addin_run_r_review_env = function(server, url) {
      server$env$CLAUDE_ADDIN_REVIEW_URL <- url
      server
    },
    .addin_ask_form_server = function(form_url, ...) list(
      type = "stdio", command = "Rscript", args = list("form.R"),
      env = list(CLAUDE_ADDIN_FORM_URL = form_url)
    ),
    .bind_run_r_review = function(...) list(config = list(), broadcast_enabled = function(...) NULL),
    .bind_ask_form = function(...) NULL,
    assistantUIServer = function(...) {
      calls$server_args <- list(...)
      list(
        send_sessions = function(payload) kiro_addin_log(calls, "send_sessions", payload),
        send_commands = function(cmds) kiro_addin_log(calls, "send_commands", list(cmds = cmds)),
        send_working_dir = function(...) NULL, send_git_branch = function(...) NULL,
        send_projects = function(...) NULL
      )
    },
    .env = env
  )
}

kiro_peer_options <- function(command = file.path(R.home("bin"), "Rscript")) {
  list(command = command, args = c("--vanilla", kiro_addin_peer()),
       env = c(R_LIBS = paste(.libPaths(), collapse = ":")))
}

kiro_shell_turn <- function(handler, message, thread_id) {
  state <- new.env(parent = emptyenv())
  state$chunks <- character()
  state$done <- FALSE
  state$error <- NULL
  state$approvals <- character()
  handler(
    message = message, thread_id = thread_id, attachments = list(),
    on_chunk = function(text) state$chunks <- c(state$chunks, text),
    on_done = function(...) state$done <- TRUE,
    on_error = function(message) state$error <- message,
    on_tool_call = function(...) NULL, on_tool_result = function(...) NULL,
    is_cancelled = function() FALSE,
    wait_for_approval = function(id, ...) {
      state$approvals <- c(state$approvals, id)
      promises::promise_resolve(TRUE)
    },
    register_cancel = function(fn) NULL, project = NULL,
    on_a2ui = NULL, run_id = "run-1"
  )
  kiro_addin_pump(function() state$done || !is.null(state$error))
  state
}

kiro_shell_fixture <- function(envir = parent.frame()) {
  skip_if_not_installed("processx")
  skip_if_not_installed("later")
  skip_if_not_installed("promises")
  home <- withr::local_tempdir(.local_envir = envir)
  withr::local_envvar(HOME = home, SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"),
                      .local_envir = envir)
  .aui_storage_reset()
  withr::defer(.aui_storage_reset(), envir = envir)
  project <- normalizePath(withr::local_tempdir(.local_envir = envir), mustWork = TRUE)
  sessions <- withr::local_tempdir(.local_envir = envir)
  kiro_addin_header(sessions, "kiro-old", project, "2026-11-01T10:00:00Z")
  kiro_addin_header(sessions, "kiro-new", project, "2026-11-02T10:00:00Z", title = "Newest")
  kiro_addin_header(sessions, "kiro-elsewhere", file.path(home, "x"), "2026-11-03T10:00:00Z")
  withr::local_options(shinyAssistantUI.kiro_sessions_dir = sessions, .local_envir = envir)
  list(home = home, project = project, sessions = sessions)
}

test_that("the Kiro shell builds the Kiro adapter and hides Claude-only controls", {
  fx <- kiro_shell_fixture()
  calls <- kiro_addin_calls()
  local_kiro_shell_mocks(calls)

  app <- .claude_chat_app(fx$project, options = kiro_peer_options(), prewarm = FALSE,
                          console_url = "ipc://unused", backend = "kiro")
  expect_s3_class(calls$adapter, "aui_backend_kiro")
  expect_identical(calls$adapter_options$permission_mode, "ask")
  expect_true(is.function(calls$adapter_options$mcp_servers))
  # run_r + ui shell servers are kept in shell format (adapter converts to ACP).
  servers <- calls$adapter_options$mcp_servers("thread-x")
  expect_setequal(names(servers), c("r_session", "ui"))
  expect_identical(servers$ui$env$CLAUDE_ADDIN_THREAD_ID, "thread-x")

  shiny::testServer(app$serverFuncSource(), {
    session$flushReact()
    sa <- calls$server_args
    expect_false(sa$show_usage)
    expect_null(sa$default_permission_mode)
    expect_null(sa$on_set_default_permission_mode)
    expect_null(sa$mode_visibility)
    expect_null(sa$auto_run)
    expect_null(sa$on_toggle_auto_run)
    expect_null(sa$on_rename)
    expect_null(sa$on_delete_session)
    expect_true(is.function(sa$on_archive_session))
    expect_true(is.function(sa$on_toggle_run_r))
    expect_match(sa$warming_label, "Kiro")
    ids <- vapply(sa$action_items, `[[`, "", "id")
    expect_false(any(c("context", "compact", "model", "mcp") %in% ids))
    expect_identical(sa$commands, list())
    ui_addons <- attr(sa$handler, "ui_addons")
    expect_null(ui_addons$copilotService)
    expect_null(ui_addons$claudeKiro)
    # Plan 214: desktop notifications work for Kiro too.
    expect_identical(ui_addons$desktopNotify, list(version = 1L))
    caps <- attr(sa$handler, "ui_capabilities")
    expect_identical(caps$permission_mode$value, "ask")
    expect_identical(vapply(caps$permission_mode$options, `[[`, "", "value"),
                     c("ask", "trust_all"))
    expect_true(isTRUE(attr(sa$handler, "supports_concurrent_threads")))

    # Sidebar lists the project's Kiro sessions (temp sessions dir), newest first.
    session$setInputs(chat_input_sessions_ready = 1)
    payload <- kiro_addin_args(calls, "send_sessions")[[1L]]
    expect_identical(vapply(payload$sessions, `[[`, "", "id"), c("kiro-new", "kiro-old"))
  })
  attr(app, "shinyAssistantUI_cleanup")()
  expect_length(kiro_addin_args(calls, "teardown"), 1L)
})

test_that("Kiro shell streams a turn, refreshes commands, loads history and switches modes", {
  fx <- kiro_shell_fixture()
  calls <- kiro_addin_calls()
  local_kiro_shell_mocks(calls)
  app <- .claude_chat_app(fx$project, options = kiro_peer_options(), prewarm = FALSE,
                          console_url = "ipc://unused", backend = "kiro")
  on.exit(attr(app, "shinyAssistantUI_cleanup")(), add = TRUE)

  shiny::testServer(app$serverFuncSource(), {
    session$flushReact()
    sa <- calls$server_args
    turn <- kiro_shell_turn(sa$handler, "stream", "thread-1")
    expect_null(turn$error)
    expect_true(turn$done)
    expect_gt(length(turn$chunks), 0L)
    # Commands appear once the first ACP session announced them.
    expect_true(kiro_addin_pump(function() length(kiro_addin_args(calls, "send_commands")) > 0L))
    cmds <- kiro_addin_args(calls, "send_commands")[[1L]]$cmds
    expect_identical(vapply(cmds, `[[`, "", "name"), c("compact", "context"))
    # Same list again is not re-sent.
    kiro_shell_turn(sa$handler, "plain", "thread-1")
    later::run_now(0.1)
    expect_length(kiro_addin_args(calls, "send_commands"), 1L)

    # MCP: run_r (enabled by default setting) and ui reached ACP session/new.
    mcp <- kiro_shell_turn(sa$handler, "mcp-servers", "thread-2")
    expect_identical(paste(mcp$chunks, collapse = ""), "r_session,ui")

    # Approval through the shell's wait_for_approval (mode "ask").
    approved <- kiro_shell_turn(sa$handler, "approve", "thread-3")
    expect_length(approved$approvals, 1L)

    # Permission mode action -> adapter; trust_all skips the approval card.
    results <- list()
    attr(sa$handler, "action_handler")(
      "permissions:trust_all", "thread-3",
      function(message, status = "ok", value = NULL) {
        results[[length(results) + 1L]] <<- list(status = status, value = value)
      })
    expect_identical(results[[1L]], list(status = "ok", value = "trust_all"))
    expect_identical(attr(sa$handler, "permission_mode")(), "trust_all")
    trusted <- kiro_shell_turn(sa$handler, "approve", "thread-4")
    expect_length(trusted$approvals, 0L)
    expect_true(trusted$done)
    attr(sa$handler, "action_handler")("compact", "thread-3",
      function(message, status = "ok", value = NULL) {
        results[[length(results) + 1L]] <<- list(status = status, value = value)
      })
    expect_identical(results[[2L]]$status, "error")

    # Kiro quota / ACP errors surface through on_error with the server's detail.
    quota <- kiro_shell_turn(sa$handler, "quota", "thread-5")
    expect_match(quota$error, "limit for overages", fixed = TRUE)

    # History: ACP session/load replay through the shell loader.
    sent <- NULL
    sa$on_session_load("kiro-new", "kiro-new", function(messages, cursor = NULL, has_more = FALSE) {
      sent <<- messages
    }, limit = 50L)
    expect_true(kiro_addin_pump(function() !is.null(sent)))
    expect_identical(sent[[1L]]$content[[1L]]$text, "Hello Kiro")
    expect_identical(vapply(sent, `[[`, "", "role"), c("user", "assistant", "user", "assistant"))
  })
  # A browser session opened later shows the current adapter-wide mode.
  shiny::testServer(app$serverFuncSource(), {
    session$flushReact()
    caps <- attr(calls$server_args$handler, "ui_capabilities")
    expect_identical(caps$permission_mode$value, "trust_all")
  })
})

test_that("missing kiro-cli gives a friendly notice instead of failing", {
  fx <- kiro_shell_fixture()
  calls <- kiro_addin_calls()
  local_kiro_shell_mocks(calls)
  missing <- file.path(fx$home, "no-such-dir", "kiro-cli")
  expect_message(
    app <- .claude_chat_app(fx$project, options = list(command = missing), prewarm = FALSE,
                            backend = "kiro"),
    "was not found"
  )
  on.exit(attr(app, "shinyAssistantUI_cleanup")(), add = TRUE)
  shiny::testServer(app$serverFuncSource(), {
    session$flushReact()
    sa <- calls$server_args
    turn <- kiro_shell_turn(sa$handler, "hello", "thread-1")
    expect_match(turn$error, "Kiro CLI (`kiro-cli`) was not found", fixed = TRUE)
    statuses <- character()
    sent <- NULL
    sa$on_session_load("kiro-new", "kiro-new", function(messages, ...) sent <<- messages,
                       on_status = function(status, ...) statuses <<- c(statuses, status))
    expect_match(sent[[1L]]$content[[1L]]$text, "was not found", fixed = TRUE)
    expect_identical(statuses, "error")
    # Sidebar listing reads files only and still works.
    session$setInputs(chat_input_sessions_ready = 1)
    expect_length(kiro_addin_args(calls, "send_sessions")[[1L]]$sessions, 2L)
  })
})

test_that("OPT-022: a kiro-cli without the v3 engine blocks turns until upgraded", {
  fx <- kiro_shell_fixture()
  calls <- kiro_addin_calls()
  local_kiro_shell_mocks(calls)
  .kiro_cli_probe_reset(); .kiro_acp_args_cache_reset()
  withr::defer({ .kiro_cli_probe_reset(); .kiro_acp_args_cache_reset() })
  cli <- fake_kiro_cli(version = "2.9.0", engine = "auto", update = "ok:3.8.0")
  expect_message(
    app <- .claude_chat_app(fx$project, options = list(command = cli), prewarm = FALSE,
                            console_url = "ipc://unused", backend = "kiro"),
    "needs a kiro-cli with the v3 engine (current 2.9.0)", fixed = TRUE
  )
  on.exit(attr(app, "shinyAssistantUI_cleanup")(), add = TRUE)
  shiny::testServer(app$serverFuncSource(), {
    session$flushReact()
    sa <- calls$server_args
    addon <- attr(sa$handler, "ui_addons")$kiroCli
    expect_identical(addon$version, 1L)
    expect_identical(addon$state$status, "unsupported")
    expect_identical(addon$state$current, "2.9.0")
    turn <- kiro_shell_turn(sa$handler, "hello", "thread-1")
    expect_match(turn$error, "v3 engine (current 2.9.0)", fixed = TRUE)
    expect_false(any(grepl("^acp$", fake_kiro_calls(cli))))
    session$setInputs(chat_input_kiro_cli_action = list(action = "upgrade", ts = 1))
    deadline <- Sys.time() + 15
    while (!length(kiro_addin_args(calls, "teardown")) && Sys.time() < deadline) {
      later::run_now(0.05)
    }
    expect_length(kiro_addin_args(calls, "teardown"), 1L)
    expect_true(any(fake_kiro_calls(cli) == "update --non-interactive"))
    expect_identical(.kiro_default_acp_args(cli), c("acp", "--agent-engine", "v3"))
  })
})

test_that("OPT-022: a v3 kiro-cli shows no notice; custom ACP args skip the gate", {
  fx <- kiro_shell_fixture()
  calls <- kiro_addin_calls()
  local_kiro_shell_mocks(calls)
  .kiro_cli_probe_reset(); .kiro_acp_args_cache_reset()
  withr::defer({ .kiro_cli_probe_reset(); .kiro_acp_args_cache_reset() })
  cli <- fake_kiro_cli(version = "3.7.1")
  app <- .claude_chat_app(fx$project, options = list(command = cli), prewarm = FALSE,
                          console_url = "ipc://unused", backend = "kiro")
  on.exit(attr(app, "shinyAssistantUI_cleanup")(), add = TRUE)
  shiny::testServer(app$serverFuncSource(), {
    session$flushReact()
    expect_identical(attr(calls$server_args$handler, "ui_addons")$kiroCli$state$status, "hidden")
  })
  app2 <- .claude_chat_app(fx$project, options = kiro_peer_options(), prewarm = FALSE,
                           console_url = "ipc://unused", backend = "kiro")
  on.exit(attr(app2, "shinyAssistantUI_cleanup")(), add = TRUE)
  shiny::testServer(app2$serverFuncSource(), {
    session$flushReact()
    expect_null(attr(calls$server_args$handler, "ui_addons")$kiroCli)
  })
})

test_that("settings effects route to the Kiro adapter without failures", {
  .addin_adapter_failures_reset()
  on.exit(.addin_adapter_failures_reset(), add = TRUE)
  a <- kiro_adapter()
  expect_true(.apply_addin_setting_side_effect("runREnabled", FALSE, adapter = a))
  expect_true(.apply_addin_setting_side_effect("autoStartCopilotApi", TRUE, adapter = a))
  expect_length(.addin_adapter_failures(), 0L)
  # Cleanup falls back to teardown for Kiro (no `cleanup` member).
  torn <- 0L
  a$teardown <- function() { torn <<- torn + 1L; invisible(TRUE) }
  cleanup <- .claude_once_handler_cleanup(a)
  cleanup(); cleanup()
  expect_identical(torn, 1L)
})

test_that("Workspace Kiro shell routes turns and history per project", {
  fx <- kiro_shell_fixture()
  other <- normalizePath(withr::local_tempdir(), mustWork = TRUE)
  kiro_addin_header(fx$sessions, "kiro-other", other, "2026-11-04T10:00:00Z")
  calls <- kiro_addin_calls()
  local_kiro_shell_mocks(calls)
  app <- .claude_chat_app(fx$project, options = kiro_peer_options(), prewarm = FALSE,
                          workspace = TRUE, workspace_projects = other, backend = "kiro")
  on.exit(attr(app, "shinyAssistantUI_cleanup")(), add = TRUE)
  shiny::testServer(app$serverFuncSource(), {
    session$flushReact()
    sa <- calls$server_args
    session$setInputs(chat_input_sessions_ready = 1)
    payload <- kiro_addin_args(calls, "send_sessions")[[1L]]
    by_project <- vapply(payload$sessions, `[[`, "", "project")
    ids <- vapply(payload$sessions, `[[`, "", "id")
    expect_setequal(ids, c("kiro-new", "kiro-old", "kiro-other"))
    expect_identical(unname(by_project[ids == "kiro-other"]), other)
    # A turn on `other` gets its own ACP process whose cwd is that project.
    sid <- kiro_shell_turn(sa$handler, "session-id", "thread-o")
    expect_null(sid$error)
    expect_true(is.function(calls$adapter$handler_for(other)))
    sent <- NULL
    sa$on_session_load("kiro-other", "kiro-other", function(messages, ...) sent <<- messages,
                       project = other)
    expect_true(kiro_addin_pump(function() !is.null(sent)))
    text <- paste(vapply(sent[[2L]]$content, function(p) p$text %||% "", ""), collapse = "")
    expect_match(text, basename(other), fixed = TRUE)
  })
})

test_that("kiro_addin() and kiro_workspace_addin() launch the shell with backend kiro", {
  captured <- list()
  testthat::local_mocked_bindings(
    .launch_claude_addin = function(...) {
      captured[[length(captured) + 1L]] <<- list(...)
      "launched"
    }
  )
  expect_identical(kiro_addin(project = "/p"), "launched")
  kiro_workspace_addin(project = "/p", projects = "/q", permission_mode = "trust_all")
  expect_identical(captured[[1L]]$backend, "kiro")
  # Plan 176: not given -> NULL, resolved to the persisted mode at launch.
  expect_null(captured[[1L]]$permission_mode)
  expect_null(captured[[1L]]$workspace)
  expect_identical(captured[[2L]]$backend, "kiro")
  expect_true(captured[[2L]]$workspace)
  expect_identical(captured[[2L]]$projects, "/q")
  expect_identical(captured[[2L]]$permission_mode, "trust_all")
  expect_error(kiro_addin(permission_mode = "bypassPermissions"))
})

test_that("background Kiro launch records backend kiro; Claude launch is unchanged", {
  captured <- list()
  testthat::local_mocked_bindings(
    .addin_ensure_r_console_server = function(...) "ipc:///tmp/kiro-test.sock",
    .run_claude_bg_job = function(spec, ...) {
      captured[[length(captured) + 1L]] <<- list(spec = spec, extra = list(...))
      list(mode = "chat")
    }
  )
  testthat::local_mocked_bindings(isAvailable = function(...) TRUE, .package = "rstudioapi")
  withr::local_envvar(HOME = withr::local_tempdir())
  kiro_addin(project = "/project-k", background = TRUE)
  kiro_workspace_addin(project = "/project-k", background = TRUE)
  claude_addin(project = "/project-k", background = TRUE)
  expect_identical(captured[[1L]]$spec$job_name, "Kiro Chat")
  expect_identical(captured[[1L]]$extra$backend$id, "kiro")
  expect_identical(captured[[1L]]$extra$backend$job_record_prefix, ".kiro_bg_")
  expect_identical(captured[[1L]]$spec$permission_mode, "ask")
  expect_identical(captured[[2L]]$spec$job_name, "Kiro Workspace")
  expect_identical(captured[[3L]]$spec$job_name, "Claude Code Chat")
  expect_length(captured[[3L]]$extra, 0L)
  expect_null(captured[[3L]]$spec$backend)
})

test_that("background Kiro Job writes a kiro record and the Job process builds the Kiro shell", {
  registry <- new.env(parent = emptyenv())
  scripts <- list()
  res <- .run_claude_bg_job(
    list(project = "/project-k", options = list(), permission_mode = "ask",
         workspace = FALSE, job_name = "Kiro Chat"),
    host = "127.0.0.1", port = 6123L, libpaths = "/lib/x",
    registry = registry,
    nonce_factory = function() "n-k",
    startup_dir_factory = function(...) {
      d <- tempfile("kiro-start-"); dir.create(d, mode = "0700"); d
    },
    package_identity = list(path = "/lib/x/shinyAssistantUI", version = "1.0"),
    log_path = tempfile(fileext = ".log"),
    job_run = function(path, name, workingDir) {
      scripts[[length(scripts) + 1L]] <<- list(path = path, name = name)
      "job-1"
    },
    show_viewer = function(u) NULL,
    wait_ready = function(host, port) TRUE,
    instance_probe = function(...) TRUE,
    job_state = function(job_id) "running",
    backend = .kiro_backend_static()
  )
  key <- .claude_bg_registry_key(list(project = "/project-k"), "kiro")
  record <- get(key, envir = registry)
  expect_identical(record$backend, "kiro")
  expect_identical(scripts[[1L]]$name, "Kiro Chat")
  spec <- readRDS(res$spec_path)
  expect_identical(spec$.kiro_bg_backend, "kiro")
  expect_null(spec$.claude_bg_nonce)

  cap <- new.env(parent = emptyenv())
  testthat::local_mocked_bindings(
    .claude_chat_app = function(project, ...) {
      args <- list(...)
      cap$backend <- if ("backend" %in% names(args)) args$backend else "<absent>"
      cap$nonce <- args$lifecycle_nonce
      "APP"
    }
  )
  testthat::local_mocked_bindings(
    runApp = function(app, port, host, launch.browser) "RAN", .package = "shiny"
  )
  .claude_run_in_job(res$spec_path, port = 6123L, log_path = tempfile(fileext = ".log"))
  expect_identical(cap$backend, "kiro")
  expect_identical(cap$nonce, spec$.kiro_bg_nonce)
  # A Claude spec keeps the historical call (no backend argument).
  claude_path <- tempfile(fileext = ".rds")
  saveRDS(list(project = "/p", .claude_bg_nonce = "n", .claude_bg_mode = "chat",
               .claude_bg_backend = "claude"), claude_path)
  .claude_run_in_job(claude_path, port = 6124L, log_path = tempfile(fileext = ".log"))
  expect_identical(cap$backend, "<absent>")
})

test_that("Kiro Chat and Kiro Workspace are registered addins bound to exported entries", {
  dcf <- read.dcf(system.file("rstudio", "addins.dcf", package = "shinyAssistantUI"), all = TRUE)
  rows <- dcf[dcf[, "Name"] %in% c("Kiro Chat", "Kiro Workspace"), , drop = FALSE]
  expect_identical(unname(rows[, "Binding"]), c("kiro_addin", "kiro_workspace_addin"))
  expect_true(all(c("kiro_addin", "kiro_workspace_addin") %in%
                    getNamespaceExports("shinyAssistantUI")))
  # Claude entries are untouched.
  expect_true(all(c("claude_addin", "claude_workspace_addin") %in% dcf[, "Binding"]))
})

test_that("Plan 176: the composer permission switch persists and the next shell starts with it", {
  fx <- kiro_shell_fixture()
  calls <- kiro_addin_calls()
  local_kiro_shell_mocks(calls)
  app <- .claude_chat_app(fx$project, options = kiro_peer_options(), prewarm = FALSE,
                          console_url = "ipc://unused", backend = "kiro")
  shiny::testServer(app$serverFuncSource(), {
    session$flushReact()
    attr(calls$server_args$handler, "action_handler")(
      "permissions:trust_all", "thread-1", function(...) NULL)
  })
  attr(app, "shinyAssistantUI_cleanup")()
  expect_identical(.read_kiro_permission_mode(), "trust_all")
  expect_true(file.exists(file.path(fx$home, ".shinyassistantui", "kiro", "settings.json")))

  calls2 <- kiro_addin_calls()
  local_kiro_shell_mocks(calls2)
  app2 <- .claude_chat_app(fx$project, options = kiro_peer_options(), prewarm = FALSE,
                           console_url = "ipc://unused", backend = "kiro")
  on.exit(attr(app2, "shinyAssistantUI_cleanup")(), add = TRUE)
  expect_identical(calls2$adapter_options$permission_mode, "trust_all")
  # An explicit launch value wins for that launch only.
  app3 <- .claude_chat_app(fx$project, options = kiro_peer_options(), prewarm = FALSE,
                           console_url = "ipc://unused", backend = "kiro",
                           permission_mode = "ask")
  on.exit(attr(app3, "shinyAssistantUI_cleanup")(), add = TRUE)
  expect_identical(calls2$adapter_options$permission_mode, "ask")
  expect_identical(.read_kiro_permission_mode(), "trust_all")
})

test_that("Plan 176: building and starting the app never migrates storage synchronously", {
  skip_if_not_installed("later")
  fx <- kiro_shell_fixture()
  withr::local_envvar(SHINYASSISTANTUI_STORAGE_MIGRATION_DELAY = "0",
                      SHINYASSISTANTUI_KIRO_SESSIONS_DIR = fx$sessions)
  old <- file.path(fx$home, ".claude_addin"); dir.create(old)
  saveRDS(list(t1 = "s1"), file.path(old, "session_map.rds"))
  saveRDS(list("/p" = c("kiro-old", "claude-x")), file.path(old, "archived.rds"))
  root <- file.path(fx$home, ".shinyassistantui")
  calls <- kiro_addin_calls()
  local_kiro_shell_mocks(calls)
  app <- .claude_chat_app(fx$project, options = kiro_peer_options(), prewarm = FALSE,
                          console_url = "ipc://unused", backend = "kiro")
  on.exit(attr(app, "shinyAssistantUI_cleanup")(), add = TRUE)
  expect_false(file.exists(file.path(root, "layout.json")))
  app$onStart()                       # what runApp calls once the app is up
  expect_false(file.exists(file.path(root, "layout.json")))
  expect_false(file.exists(file.path(root, "claude", "session_map.rds")))
  expect_true(kiro_addin_pump(function() file.exists(file.path(root, "layout.json")), 30))
  expect_identical(readRDS(file.path(root, "kiro", "archived.rds")), list("/p" = "kiro-old"))
  # This process stays on the layout it started with (old); the next launch switches.
  expect_identical(.aui_storage_path("archived", "kiro"), file.path(old, "archived.rds"))
  .aui_storage_unpin()
  expect_identical(.aui_storage_path("archived", "kiro"), file.path(root, "kiro", "archived.rds"))
})


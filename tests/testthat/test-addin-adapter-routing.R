# Spec addin-backend-decoupling task 1.4: the addin shell asks the backend
# adapter for session listing, history loading, rename/delete, slash commands
# and MCP server conversion instead of calling Claude helpers directly.

routing_calls <- function() {
  calls <- new.env(parent = emptyenv())
  calls$log <- list()
  calls
}
routing_log <- function(calls, name, args) {
  calls$log[[length(calls$log) + 1L]] <- list(name = name, args = args)
}
routing_names <- function(calls) vapply(calls$log, `[[`, character(1), "name")
routing_args <- function(calls, name) {
  hits <- Filter(function(x) identical(x$name, name), calls$log)
  lapply(hits, `[[`, "args")
}

# Wrap the real claude_adapter() and replace the routed members with spies.
spy_adapter_factory <- function(calls, real) {
  force(real)
  function(handler, session_map_path = NULL, archived_path = NULL) {
    a <- real(handler, session_map_path = session_map_path,
              archived_path = archived_path)
    a$list_sessions <- function(project, limit = NULL, cursor = NULL,
                                archived_ids = character(0)) {
      routing_log(calls, "list_sessions",
                  list(project = project, limit = limit, archived_ids = archived_ids))
      list(list(id = paste0("sid-", basename(project)), title = "T"))
    }
    a$commands <- function(project) {
      routing_log(calls, "commands", list(project = project))
      list(list(name = paste0("skill-", basename(project))))
    }
    a$new_session_loader <- function() {
      routing_log(calls, "new_session_loader", list())
      function(session_id, thread_id, send_thread, cursor = NULL, limit = 50L,
               project = NULL, on_status = NULL) {
        routing_log(calls, "load", list(session_id = session_id, thread_id = thread_id,
                                        project = project,
                                        on_status = is.function(on_status)))
        "loaded"
      }
    }
    a$rename_session <- function(thread_id, title, project = NULL) {
      routing_log(calls, "rename_session",
                  list(thread_id = thread_id, title = title, project = project))
      TRUE
    }
    a$delete_session <- function(session_id, project = NULL,
                                 on_reappear = function() invisible(NULL),
                                 diagnostics_service = NULL) {
      routing_log(calls, "delete_session",
                  list(session_id = session_id, project = project,
                       on_reappear = is.function(on_reappear)))
      TRUE
    }
    validate_backend_adapter(a)
  }
}

direct_call <- function(name) function(...) stop("direct Claude call: ", name)

local_routing_app_mocks <- function(calls, env = parent.frame()) {
  real <- claude_adapter
  local_mocked_bindings(
    claude_adapter = spy_adapter_factory(calls, real),
    .claude_backend_static = function() list(
      id = "claude", job_record_prefix = ".claude_bg_",
      mcp_config = function(servers) {
        routing_log(calls, "mcp_config", list(names = names(servers)))
        lapply(servers, function(s) c(s, list(converted = TRUE)))
      }
    ),
    make_claude_handler = function(options, ...) {
      calls$options <- options
      function(...) NULL
    },
    load_claude_skills = direct_call("load_claude_skills"),
    list_claude_sessions = direct_call("list_claude_sessions"),
    make_claude_session_loader = direct_call("make_claude_session_loader"),
    .claude_rename_session = direct_call(".claude_rename_session"),
    .claude_delete_session = direct_call(".claude_delete_session"),
    .addin_run_r_server = function(console_url) list(name = "r"),
    .new_run_r_review_service = function(...) list(close = function() TRUE),
    .start_run_r_review_server = function(...) list(close = function() TRUE),
    .addin_run_r_review_env = function(server, url) server,
    .addin_ask_form_server = function(form_url, ...) list(name = "form"),
    .bind_run_r_review = function(...) list(config = list(), broadcast_enabled = function(...) NULL),
    .bind_ask_form = function(...) NULL,
    assistantUIServer = function(...) {
      calls$server_args <- list(...)
      list(
        send_sessions = function(payload) routing_log(calls, "send_sessions", payload),
        send_commands = function(cmds) routing_log(calls, "send_commands", list(cmds = cmds)),
        send_working_dir = function(...) NULL, send_git_branch = function(...) NULL,
        send_projects = function(...) NULL
      )
    },
    .env = env
  )
}

test_that("Chat app routes skills, sessions, history, rename, delete and MCP via the adapter", {
  skip_if_not_installed("ClaudeAgentSDK")
  home <- withr::local_tempdir()
  withr::local_envvar(HOME = home)
  project <- normalizePath(withr::local_tempdir(), mustWork = TRUE)
  other <- normalizePath(withr::local_tempdir(), mustWork = TRUE)
  calls <- routing_calls()
  local_routing_app_mocks(calls)

  app <- .claude_chat_app(project, options = list(), prewarm = FALSE,
                          console_url = "ipc://unused")
  # MCP: both shell servers converted by the backend before the handler exists.
  expect_identical(routing_args(calls, "mcp_config"),
                   list(list(names = "r_session"), list(names = "ui")))
  expect_true(calls$options$mcp_servers$r_session$converted)
  expect_true(calls$options$mcp_servers$ui$converted)
  # Startup slash commands come from the adapter (synchronous, at build time).
  expect_identical(routing_args(calls, "commands"), list(list(project = project)))

  shiny::testServer(app$serverFuncSource(), {
    session$flushReact()
    sa <- calls$server_args
    expect_identical(sa$commands, list(list(name = paste0("skill-", basename(project)))))
    # Loader created eagerly, once per browser session, through the adapter.
    expect_identical(sum(routing_names(calls) == "new_session_loader"), 1L)
    expect_identical(
      sa$on_session_load("sid-1", "t1", function(...) NULL, on_status = function(...) NULL),
      "loaded")
    expect_identical(routing_args(calls, "load")[[1L]],
                     list(session_id = "sid-1", thread_id = "t1", project = NULL,
                          on_status = TRUE))

    session$setInputs(chat_input_sessions_ready = 1)
    expect_identical(routing_args(calls, "list_sessions")[[1L]],
                     list(project = project, limit = NULL, archived_ids = character(0)))
    expect_identical(routing_args(calls, "send_sessions")[[1L]]$sessions[[1L]]$id,
                     paste0("sid-", basename(project)))

    expect_true(sa$on_rename("t1", "New title"))
    expect_identical(routing_args(calls, "rename_session")[[1L]],
                     list(thread_id = "t1", title = "New title", project = project))
    expect_true(sa$on_delete_session("sid-9"))
    expect_identical(routing_args(calls, "delete_session")[[1L]],
                     list(session_id = "sid-9", project = project, on_reappear = TRUE))

    # /reload-skills refreshes the menu from the adapter after the turn.
    sa$handler(message = "/reload-skills", thread_id = "t1")
    expect_identical(routing_args(calls, "commands")[[2L]], list(project = project))
    expect_identical(routing_args(calls, "send_commands")[[1L]]$cmds,
                     list(list(name = paste0("skill-", basename(project)))))

    # Working-dir change reloads commands and sessions for the new project.
    expect_identical(sa$on_set_working_dir(other), other)
    expect_identical(routing_args(calls, "commands")[[3L]], list(project = other))
    expect_identical(routing_args(calls, "send_commands")[[2L]]$cmds,
                     list(list(name = paste0("skill-", basename(other)))))
    expect_identical(routing_args(calls, "list_sessions")[[2L]]$project, other)
  })
  attr(app, "shinyAssistantUI_cleanup")()
})

test_that("a failing adapter commands member keeps the old fallbacks and is recorded", {
  skip_if_not_installed("ClaudeAgentSDK")
  .addin_adapter_failures_reset()
  on.exit(.addin_adapter_failures_reset(), add = TRUE)
  home <- withr::local_tempdir()
  withr::local_envvar(HOME = home)
  project <- normalizePath(withr::local_tempdir(), mustWork = TRUE)
  other <- normalizePath(withr::local_tempdir(), mustWork = TRUE)
  calls <- routing_calls()
  local_routing_app_mocks(calls)
  spy <- claude_adapter  # already the spy factory from local_routing_app_mocks()
  local_mocked_bindings(claude_adapter = function(...) {
    a <- spy(...)
    a$commands <- function(project) stop("skills broke")
    a
  })

  app <- .claude_chat_app(project, options = list(), prewarm = FALSE)
  shiny::testServer(app$serverFuncSource(), {
    session$flushReact()
    expect_identical(calls$server_args$commands, list())     # startup: list()
    calls$server_args$handler(message = "/reload-skills", thread_id = "t1")
    # /reload-skills historically sent list() on failure.
    expect_identical(routing_args(calls, "send_commands")[[1L]]$cmds, list())
    calls$server_args$on_set_working_dir(other)
    # Working-dir switch historically skipped send_commands on failure.
    expect_length(routing_args(calls, "send_commands"), 1L)
  })
  attr(app, "shinyAssistantUI_cleanup")()
  members <- vapply(.addin_adapter_failures(), `[[`, character(1), "member")
  expect_identical(members, rep("commands", 3L))
})

test_that("Workspace app lists sessions per project and loads history via the adapter", {
  skip_if_not_installed("ClaudeAgentSDK")
  home <- withr::local_tempdir()
  withr::local_envvar(HOME = home)
  project <- normalizePath(withr::local_tempdir(), mustWork = TRUE)
  other <- normalizePath(withr::local_tempdir(), mustWork = TRUE)
  calls <- routing_calls()
  local_routing_app_mocks(calls)

  app <- .claude_chat_app(project, options = list(), prewarm = FALSE,
                          workspace = TRUE, workspace_projects = c(project, other))
  shiny::testServer(app$serverFuncSource(), {
    session$flushReact()
    sa <- calls$server_args
    expect_identical(sum(routing_names(calls) == "new_session_loader"), 1L)
    expect_identical(sa$on_session_load("sid-1", "t1", function(...) NULL,
                                        project = other), "loaded")
    expect_identical(routing_args(calls, "load")[[1L]]$project, other)
    session$setInputs(chat_input_sessions_ready = 1)
    listed <- vapply(routing_args(calls, "list_sessions"), `[[`, character(1), "project")
    expect_setequal(listed, c(project, other))
    sessions <- routing_args(calls, "send_sessions")[[1L]]$sessions
    expect_setequal(vapply(sessions, `[[`, character(1), "project"), c(project, other))
  })
  attr(app, "shinyAssistantUI_cleanup")()
})

test_that("claude_adapter: new_session_loader builds a fresh loader per call", {
  made <- 0L
  local_mocked_bindings(make_claude_session_loader = function(session_map_path) {
    made <<- made + 1L
    force(session_map_path)
    function(...) session_map_path
  })
  a <- claude_adapter(function(...) NULL, session_map_path = "MAP")
  expect_identical(made, 0L)           # creation stays lazy until the shell asks
  l1 <- a$new_session_loader()
  l2 <- a$new_session_loader()
  expect_identical(made, 2L)
  expect_identical(l1(), "MAP")
  expect_false(adapter_supports(claude_adapter(function(...) NULL), "new_session_loader"))
})

test_that("claude_adapter: delete_session forwards diagnostics; mcp_config is the static one", {
  seen <- NULL
  local_mocked_bindings(.claude_delete_session = function(session_id, project, handler,
                                                          archived_path, session_map_path,
                                                          on_reappear, diagnostics_service = NULL) {
    seen <<- diagnostics_service
    TRUE
  })
  a <- claude_adapter(function(...) NULL, session_map_path = "MAP", archived_path = "ARCH")
  expect_true(a$delete_session("sid", "/p", diagnostics_service = "DIAG"))
  expect_identical(seen, "DIAG")
  servers <- list(r_session = list(type = "sdk"), ui = list(type = "stdio"))
  expect_identical(a$mcp_config(servers), servers)
  expect_identical(.claude_backend_static()$mcp_config(servers), servers)
  expect_identical(a$job_record_prefix, .claude_backend_static()$job_record_prefix)
})

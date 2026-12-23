test_that("connection settings merge the backend env into one --settings value", {
  backend <- list(settings_env = list(ANTHROPIC_BASE_URL = "http://127.0.0.1:1",
                                      ANTHROPIC_MODEL = "m"))
  # No backend: unchanged, including the Strict replacement.
  expect_null(.claude_connection_settings(NULL))
  expect_identical(.claude_connection_settings('{"a":1}'), '{"a":1}')
  expect_identical(.claude_connection_settings('{"a":1}', ask_all = TRUE),
                   '{"permissions":{"ask":["*"]}}')
  # Strict plus backend: both in the same JSON object.
  merged <- jsonlite::fromJSON(.claude_connection_settings(NULL, TRUE, backend), simplifyVector = FALSE)
  expect_identical(merged$permissions$ask, list("*"))
  expect_identical(merged$env$ANTHROPIC_BASE_URL, "http://127.0.0.1:1")
  # Existing settings keep their keys; backend env wins over their env.
  base <- '{"model":"x","env":{"ANTHROPIC_BASE_URL":"old","KEEP":"1"}}'
  merged <- jsonlite::fromJSON(.claude_connection_settings(base, FALSE, backend), simplifyVector = FALSE)
  expect_identical(merged$model, "x")
  expect_identical(merged$env$KEEP, "1")
  expect_identical(merged$env$ANTHROPIC_BASE_URL, "http://127.0.0.1:1")
  # A settings file path is read.
  f <- tempfile(fileext = ".json"); writeLines(base, f)
  merged <- jsonlite::fromJSON(.claude_connection_settings(f, FALSE, backend), simplifyVector = FALSE)
  expect_identical(merged$env$KEEP, "1")
})

test_that("connection env appends backend values and the last value wins", {
  expect_null(.claude_connection_env(NULL, NULL))
  env <- .claude_connection_env(list(A = "1", KIRO_API_KEY = "k"), list(env = list(KIRO_API_KEY = "")))
  expect_identical(env, list(A = "1", KIRO_API_KEY = ""))
})

test_that("the Kiro backend comes from the claude-kiro overlay and hides the Kiro key", {
  f <- tempfile(fileext = ".json")
  jsonlite::write_json(list(env = list(ANTHROPIC_BASE_URL = "http://127.0.0.1:18990",
                                       ANTHROPIC_AUTH_TOKEN = "sk-x", ANTHROPIC_MODEL = "claude-opus-5.5")),
                       f, auto_unbox = TRUE)
  b <- .claude_kiro_backend(f)
  expect_identical(b$settings_env$ANTHROPIC_BASE_URL, "http://127.0.0.1:18990")
  expect_identical(b$settings_env$ANTHROPIC_MODEL, "claude-opus-5.5")
  expect_identical(b$env$KIRO_API_KEY, "")
  expect_error(.claude_kiro_backend(tempfile()), "overlay")
})

test_that("the Kiro backend clears inherited ANTHROPIC_* values the overlay does not set", {
  f <- tempfile(fileext = ".json")
  jsonlite::write_json(list(env = list(ANTHROPIC_BASE_URL = "http://127.0.0.1:18990",
                                       ANTHROPIC_AUTH_TOKEN = "sk-x")),
                       f, auto_unbox = TRUE)
  b <- .claude_kiro_backend(f, inherited = c("PATH", "ANTHROPIC_API_KEY", "ANTHROPIC_BASE_URL",
                                             "ANTHROPIC_CUSTOM_HEADERS", "MY_ANTHROPIC_X"))
  expect_identical(b$env, list(ANTHROPIC_API_KEY = "", ANTHROPIC_CUSTOM_HEADERS = "", KIRO_API_KEY = ""))
  expect_identical(b$settings_env$ANTHROPIC_BASE_URL, "http://127.0.0.1:18990")

  # The cleared values come after the caller's and the inherited ones, so they win.
  env <- .claude_connection_env(list(ANTHROPIC_API_KEY = "dummy", A = "1"), b)
  expect_identical(env$ANTHROPIC_API_KEY, "")
  expect_identical(env$A, "1")
  expect_identical(names(env)[duplicated(names(env))], character())

  # Read from the R session by default.
  withr::local_envvar(ANTHROPIC_API_KEY = "dummy-key")
  expect_identical(.claude_kiro_backend(f)$env$ANTHROPIC_API_KEY, "")
  withr::local_envvar(ANTHROPIC_API_KEY = NA)
  expect_false("ANTHROPIC_API_KEY" %in% names(.claude_kiro_backend(f)$env))
})

test_that("the default backend adds no environment", {
  expect_null(.claude_connection_env(NULL, NULL))
  expect_identical(.claude_connection_env(list(ANTHROPIC_API_KEY = "dummy"), NULL),
                   list(ANTHROPIC_API_KEY = "dummy"))
})

fake_proc <- function(lines, err = character(), exit = 0L, polls = 2L) {
  n <- 0L
  list(
    is_alive = function() { n <<- n + 1L; n <= polls },
    get_exit_status = function() exit,
    read_all_output_lines = function() lines,
    read_all_error_lines = function() err,
    kill = function() invisible(TRUE)
  )
}

run_queue <- function(q) {
  for (i in seq_len(50)) {
    if (!length(q$items)) break
    fn <- q$items[[1L]]; q$items[[1L]] <- NULL; fn()
  }
}

new_queue <- function() {
  q <- new.env(); q$items <- list()
  q$schedule <- function(fn, delay) q$items[[length(q$items) + 1L]] <- fn
  q
}

supporting_launcher <- function() {
  f <- tempfile("claude-kiro-"); writeLines(c("#!/bin/bash", "  --ensure-proxy) service=ensure ;;"), f); f
}

test_that("Kiro proxy service runs --ensure-proxy without blocking and reports ready", {
  q <- new_queue(); sent <- list(); started <- 0L
  svc <- .new_kiro_proxy_service(
    publish = function(x) sent[[length(sent) + 1L]] <<- x,
    launcher = supporting_launcher(),
    spawn = function(launcher) { started <<- started + 1L
      fake_proc("PROXY|18990|/home/u/.local/opt/kiro-rs/claude-settings.json") },
    schedule = q$schedule
  )
  svc$start()
  expect_identical(started, 1L)
  expect_identical(sent[[length(sent)]]$status, "starting")  # returned before the process ended
  expect_null(svc$overlay())
  run_queue(q)
  last <- sent[[length(sent)]]
  expect_identical(last$status, "ready")
  expect_identical(last$label, "Kiro proxy")
  expect_identical(svc$overlay(), "/home/u/.local/opt/kiro-rs/claude-settings.json")
})

test_that("Kiro proxy service fails clearly: missing, too old, error exit, timeout", {
  q <- new_queue(); sent <- list()
  pub <- function(x) sent[[length(sent) + 1L]] <<- x
  svc <- .new_kiro_proxy_service(pub, launcher = tempfile(), spawn = function(l) stop("no"),
                                 schedule = q$schedule)
  svc$start(); expect_identical(sent[[length(sent)]]$status, "failed")
  expect_match(sent[[length(sent)]]$message, "not installed")

  old <- tempfile(); writeLines("#!/bin/bash\nclaude --settings x", old)
  spawned <- FALSE
  svc <- .new_kiro_proxy_service(pub, launcher = old, spawn = function(l) { spawned <<- TRUE },
                                 schedule = q$schedule)
  svc$start(); expect_false(spawned)
  expect_match(sent[[length(sent)]]$message, "older claude-kiro")

  svc <- .new_kiro_proxy_service(pub, launcher = supporting_launcher(),
    spawn = function(l) fake_proc(character(), err = "claude-kiro: no Kiro API key found", exit = 1L),
    schedule = q$schedule)
  svc$start(); run_queue(q)
  expect_identical(sent[[length(sent)]]$status, "failed")
  expect_match(sent[[length(sent)]]$message, "no Kiro API key found")
  expect_null(svc$overlay())

  clock <- 0
  svc <- .new_kiro_proxy_service(pub, launcher = supporting_launcher(),
    spawn = function(l) fake_proc(character(), polls = 1000L),
    schedule = function(fn, delay) { clock <<- clock + 10; q$schedule(fn, delay) },
    now = function() clock, timeout = 30)
  svc$start(); run_queue(q)
  expect_match(sent[[length(sent)]]$message, "within 30 seconds")
})

test_that("Kiro proxy retry after dispose does nothing", {
  q <- new_queue(); sent <- list()
  svc <- .new_kiro_proxy_service(function(x) sent[[length(sent) + 1L]] <<- x,
    launcher = supporting_launcher(), spawn = function(l) fake_proc("PROXY|1|/o"),
    schedule = q$schedule)
  svc$dispose(); svc$retry(); run_queue(q)
  expect_length(sent, 0L)
})

capture_connection_options <- function(backend_provider, permission = NULL) {
  captured <- new.env(); captured$opts <- list()
  local_mocked_bindings(
    .new_claude_options = function(...) { x <- list(...); captured$opts[[length(captured$opts) + 1L]] <- x; x },
    # Force the (lazy) options argument so the connection options are built.
    .new_claude_client = function(options) { force(options); stop("synthetic: no CLI in this test") },
    .package = "shinyAssistantUI"
  )
  handler <- make_claude_handler(
    options = list(permission_mode = "default", permission_prompt_tool_name = "stdio",
                   include_partial_messages = TRUE, env = list(KEEP = "1")),
    session_map_path = tempfile(fileext = ".rds"),
    backend_provider = backend_provider
  )
  on.exit(attr(handler, "cleanup")(), add = TRUE)
  if (!is.null(permission)) {
    attr(handler, "action_handler")(paste0("permissions:", permission), "t1",
                                    send_action_result = function(...) NULL)
  }
  settled <- FALSE
  noop <- function(...) invisible(NULL)
  args <- list(message = "hi", thread_id = "t1", attachments = list(),
               on_done = function(...) settled <<- TRUE,
               on_error = function(...) settled <<- TRUE,
               is_cancelled = function() FALSE)
  f <- formals(handler)
  required <- names(f)[vapply(f, function(x) identical(x, quote(expr = )), logical(1))]
  for (name in setdiff(required, names(args))) args[[name]] <- noop
  p <- do.call(handler, args)
  if (promises::is.promise(p)) promises::catch(p, function(e) settled <<- TRUE)
  deadline <- Sys.time() + 5
  while (!settled && Sys.time() < deadline) later::run_now(0.02)
  captured$opts
}

test_that("make_claude_handler puts the backend into the connection's single --settings", {
  backend <- list(settings_env = list(ANTHROPIC_BASE_URL = "http://127.0.0.1:18990"),
                  env = list(KIRO_API_KEY = ""))
  opts <- capture_connection_options(function(thread_id) backend)
  expect_gte(length(opts), 1L)
  o <- opts[[1L]]
  expect_identical(jsonlite::fromJSON(o$settings)$env$ANTHROPIC_BASE_URL, "http://127.0.0.1:18990")
  expect_identical(o$env, list(KEEP = "1", KIRO_API_KEY = ""))

  opts <- capture_connection_options(function(thread_id) backend, permission = "askAll")
  s <- jsonlite::fromJSON(opts[[length(opts)]]$settings, simplifyVector = FALSE)
  expect_identical(s$permissions$ask, list("*"))
  expect_identical(s$env$ANTHROPIC_BASE_URL, "http://127.0.0.1:18990")

  opts <- capture_connection_options(NULL)
  expect_null(opts[[1L]]$settings)
  expect_identical(opts[[1L]]$env, list(KEEP = "1"))
  expect_identical(.claude_connection_env(NULL, NULL) %||% list(), list())
})

test_that("the backend choice lives in its own file and defaults to Kiro", {
  home <- tempfile("home-"); dir.create(home)
  expect_identical(.read_addin_backend(home = home), "kiro")
  expect_true(.write_addin_backend("copilot", home = home))
  expect_identical(.read_addin_backend(home = home), "copilot")
  writeLines("{bad json", .addin_backend_path(home))
  expect_identical(.read_addin_backend(home = home), "kiro")
  expect_false(.write_addin_backend("other", home = home))
  f <- tempfile(fileext = ".json")
  withr::with_envvar(c(SHINYASSISTANTUI_BACKEND_FILE = f), {
    expect_identical(.addin_backend_path(), f)
    expect_true(.write_addin_backend("copilot"))
    expect_identical(.read_addin_backend(), "copilot")
  })
  expect_identical(jsonlite::fromJSON(f)$backend, "copilot")
  # The shared v2 settings document is not touched.
  expect_false(file.exists(file.path(home, ".claude_addin", "addin_settings.json")))
})

fake_inner <- function(log, name) {
  force(name)
  list(start = function(force = FALSE) log$calls <- c(log$calls, paste(name, "start")),
       retry = function() log$calls <- c(log$calls, paste(name, "retry")),
       set_auto_start = function(v) log$calls <- c(log$calls, paste(name, "auto", v)),
       overlay = function() "/ov.json",
       dispose = function() log$calls <- c(log$calls, paste(name, "dispose")))
}

test_that("the backend service delegates to the current backend and swaps on retry", {
  log <- new.env(); log$calls <- character(); backend <- "kiro"
  svc <- .new_backend_service(
    auto_start = FALSE, publish = function(x) NULL, backend = function() backend,
    copilot_factory = function(auto_start, publish) { log$calls <- c(log$calls, paste("copilot new", auto_start)); fake_inner(log, "copilot") },
    kiro_factory = function(publish) { log$calls <- c(log$calls, "kiro new"); fake_inner(log, "kiro") })
  svc$start()
  expect_identical(log$calls, c("kiro new", "kiro start"))
  expect_identical(svc$overlay(), "/ov.json")
  svc$set_auto_start(TRUE)            # remembered for copilot; Kiro ignores it
  backend <- "copilot"; svc$retry()
  expect_identical(tail(log$calls, 3), c("kiro dispose", "copilot new TRUE", "copilot start"))
  expect_null(svc$overlay())
  svc$retry()                         # same backend: plain retry
  expect_identical(tail(log$calls, 1), "copilot retry")
  svc$set_auto_start(FALSE)
  expect_identical(tail(log$calls, 1), "copilot auto FALSE")
  svc$dispose(); expect_identical(tail(log$calls, 1), "copilot dispose")
})

test_that("claude-kiro notice carries the backend, hides on copilot, and switches backend", {
  backend <- "kiro"; switched <- character()
  k <- new.env(); k$sent <- list()
  plugin <- .new_claude_kiro_addin_plugin(
    installer_store = new.env(parent = emptyenv()), key_files = function() character(),
    status = function() list(status = "missing"),
    backend = function() backend,
    set_backend = function(value) { switched <<- c(switched, value); backend <<- value; TRUE },
    schedule = function(fn, delay) invisible(NULL))
  expect_identical(plugin$config()$state, list(status = "missing", backend = "kiro"))
  shiny::testServer(function(input, output, session) plugin$bind(session, "chat_input"), {
    session$sendCustomMessage <- function(type, message) k$sent[[length(k$sent) + 1L]] <- message
    session$flushReact()
    session$setInputs(chat_input_claude_kiro_action = list(action = "set_backend", value = "copilot", ts = 1))
    session$flushReact()
    expect_identical(switched, "copilot")
    expect_identical(tail(k$sent, 1L)[[1L]], list(status = "hidden", backend = "copilot"))
    session$setInputs(chat_input_claude_kiro_action = list(action = "set_backend", value = "bogus", ts = 2))
    session$flushReact()
    expect_identical(switched, "copilot")
    session$setInputs(chat_input_claude_kiro_action = list(action = "set_backend", value = "kiro", ts = 3))
    session$flushReact()
    expect_identical(tail(k$sent, 1L)[[1L]], list(status = "missing", backend = "kiro"))
  })
})

test_that("a finished install tells the addin so the Kiro proxy can start", {
  st <- "missing"; ready <- 0L; queue <- list()
  plugin <- .new_claude_kiro_addin_plugin(
    installer_store = new.env(parent = emptyenv()), key_files = function() character(),
    status = function() list(status = st),
    launch_installer = function(on_ready, on_error) { on_ready("http://x/"); list(alive = function() TRUE, kill = function() NULL) },
    on_launcher_current = function() ready <<- ready + 1L,
    schedule = function(fn, delay) queue[[length(queue) + 1L]] <<- fn)
  shiny::testServer(function(input, output, session) plugin$bind(session, "chat_input"), {
    session$sendCustomMessage <- function(type, message) NULL
    session$flushReact()
    session$setInputs(chat_input_claude_kiro_action = list(action = "upgrade", requestId = "a", ts = 1))
    session$flushReact()
    st <<- "current"
    for (fn in queue) fn()
    expect_identical(ready, 1L)
  })
})

test_that("a backend switch in one session reaches every open session", {
  backend <- "kiro"
  registry <- new.env(parent = emptyenv())
  make <- function() .new_claude_kiro_addin_plugin(
    installer_store = new.env(parent = emptyenv()), key_files = function() character(),
    status = function() list(status = "current"),
    backend = function() backend,
    set_backend = function(value) { backend <<- value; TRUE },
    registry = registry,
    schedule = function(fn, delay) invisible(NULL))
  a <- make(); b <- make()
  sent_b <- list()
  fake <- function(record) list(
    sendCustomMessage = function(type, message) if (record) sent_b[[length(sent_b) + 1L]] <<- message,
    onSessionEnded = function(fn) invisible(NULL))
  shiny::testServer(function(input, output, session) a$bind(session, "chat_input"), {
    b$bind(c(fake(TRUE), list(input = list())), "chat_input")
    session$sendCustomMessage <- function(type, message) NULL
    session$flushReact()
    session$setInputs(chat_input_claude_kiro_action = list(action = "set_backend", value = "copilot", ts = 1))
    session$flushReact()
    expect_identical(tail(sent_b, 1L)[[1L]]$backend, "copilot")
  })
  b$dispose()
  expect_false(any(vapply(as.list(registry), function(p) identical(p, b), logical(1))))
})

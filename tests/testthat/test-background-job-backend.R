# Spec addin-backend-decoupling task 1.5: Background Job records carry the
# backend id; field prefix comes from the backend adapter (`job_record_prefix`,
# Claude = ".claude_bg_"); legacy `.claude_bg_*` records stay readable (R5.2).

bgb_spec <- function(project = "/proj") {
  list(project = project, options = NULL, permission_mode = "default",
       prewarm = FALSE, models = NULL, console_url = "ipc:///tmp/c.sock",
       workspace = FALSE, workspace_projects = NULL, job_name = "Claude Code Chat")
}

bgb_run <- function(spec, registry, backend = NULL, launches = NULL, ...) {
  args <- list(
    spec, host = "127.0.0.1", port = 4555L, libpaths = "/lib/x",
    registry = registry,
    nonce_factory = function() "n-1",
    startup_dir_factory = function(...) {
      d <- tempfile("bgb-start-"); dir.create(d, mode = "0700"); d
    },
    package_identity = list(path = "/lib/x/shinyAssistantUI", version = "1.0"),
    log_path = tempfile(fileext = ".log"),
    job_run = function(path, name, workingDir) {
      if (is.environment(launches)) launches$n <- (launches$n %||% 0L) + 1L
      "JOB-1"
    },
    show_viewer = function(u) NULL,
    wait_ready = function(host, port) TRUE,
    instance_probe = function(...) TRUE,
    job_state = function(id) "running"
  )
  if (!is.null(backend)) args$backend <- backend
  do.call(shinyAssistantUI:::.run_claude_bg_job, c(args, list(...)))
}

test_that("default (Claude) launch keeps legacy field names and adds the backend id", {
  registry <- new.env(parent = emptyenv())
  res <- bgb_run(bgb_spec(), registry)
  rt <- readRDS(res$spec_path)
  expect_identical(rt$.claude_bg_nonce, "n-1")
  expect_identical(rt$.claude_bg_mode, "chat")
  expect_identical(rt$.claude_bg_backend, "claude")
  # Claude keeps the historical registry key (no backend segment).
  record <- get("chat::/proj", envir = registry, inherits = FALSE)
  expect_identical(record$backend, "claude")
})

test_that("the field prefix and backend id come from the adapter", {
  registry <- new.env(parent = emptyenv())
  backend <- list(id = "kiro", job_record_prefix = ".kiro_bg_")
  res <- bgb_run(bgb_spec(), registry, backend = backend)
  rt <- readRDS(res$spec_path)
  expect_identical(rt$.kiro_bg_nonce, "n-1")
  expect_identical(rt$.kiro_bg_backend, "kiro")
  expect_null(rt$.claude_bg_nonce)
  expect_true(exists("kiro::chat::/proj", envir = registry, inherits = FALSE))
  expect_false(exists("chat::/proj", envir = registry, inherits = FALSE))
  # A full adapter object works as the backend descriptor too.
  adapter <- claude_adapter(function(...) NULL)
  res2 <- bgb_run(bgb_spec("/p2"), registry, backend = adapter)
  expect_identical(readRDS(res2$spec_path)$.claude_bg_backend, "claude")
})

test_that("a legacy registry record without a backend id is reused as Claude", {
  registry <- new.env(parent = emptyenv())
  launches <- new.env()
  first <- bgb_run(bgb_spec(), registry, launches = launches)
  key <- "chat::/proj"
  legacy <- get(key, envir = registry, inherits = FALSE)
  legacy$backend <- NULL                       # as written by older versions
  assign(key, legacy, envir = registry)
  again <- bgb_run(bgb_spec(), registry, launches = launches)
  expect_true(again$reused)
  expect_identical(launches$n, 1L)
  # ...but never adopted by another backend.
  other <- bgb_run(bgb_spec(), registry, launches = launches,
                   backend = list(id = "kiro", job_record_prefix = ".kiro_bg_"))
  expect_false(other$reused)
  expect_identical(launches$n, 2L)
})

test_that("a backend never adopts another backend's record under the same key", {
  registry <- new.env(parent = emptyenv())
  launches <- new.env()
  bgb_run(bgb_spec(), registry, launches = launches)
  key <- "chat::/proj"
  foreign <- get(key, envir = registry, inherits = FALSE)
  foreign$backend <- "kiro"
  assign(key, foreign, envir = registry)
  res <- bgb_run(bgb_spec(), registry, launches = launches)
  expect_false(res$reused)
  expect_identical(get(key, envir = registry)$backend, "claude")
})

test_that("job process reads legacy .claude_bg_* specs and new prefixed specs", {
  cap <- new.env(parent = emptyenv())
  testthat::local_mocked_bindings(
    .claude_chat_app = function(project, lifecycle_nonce = NULL, lifecycle_mode = NULL, ...) {
      cap$nonce <- lifecycle_nonce; cap$mode <- lifecycle_mode
      "APP"
    }
  )
  testthat::local_mocked_bindings(
    runApp = function(app, port, host, launch.browser) "RAN", .package = "shiny"
  )
  run_spec <- function(spec) {
    path <- tempfile(fileext = ".rds"); saveRDS(spec, path)
    shinyAssistantUI:::.claude_run_in_job(path, port = 6002L,
                                          log_path = tempfile(fileext = ".log"))
    list(nonce = cap$nonce, mode = cap$mode)
  }
  legacy <- c(bgb_spec(), list(.claude_bg_nonce = "old-n", .claude_bg_mode = "chat"))
  expect_identical(run_spec(legacy), list(nonce = "old-n", mode = "chat"))
  current <- c(bgb_spec(), list(.claude_bg_nonce = "new-n", .claude_bg_mode = "chat",
                                .claude_bg_backend = "claude"))
  expect_identical(run_spec(current), list(nonce = "new-n", mode = "chat"))
})

test_that("fingerprints ignore the per-launch markers for any backend prefix", {
  fp <- shinyAssistantUI:::.claude_bg_request_fingerprint
  base <- bgb_spec()
  marked <- c(base, list(.claude_bg_nonce = "x", .claude_bg_backend = "claude"))
  expect_identical(fp(marked), fp(base))
  kiro <- c(base, list(.kiro_bg_nonce = "x", .kiro_bg_backend = "kiro"))
  expect_identical(fp(kiro, prefix = ".kiro_bg_"), fp(base, prefix = ".kiro_bg_"))
})

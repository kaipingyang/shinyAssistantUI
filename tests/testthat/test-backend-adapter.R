# Spec addin-backend-decoupling task 1.1 / 1.2: S3 backend adapter contract.

fake_handler_fn <- function(...) invisible(NULL)

minimal_adapter <- function(..., capabilities = list()) {
  new_backend_adapter(
    id = "fake", label = "Fake backend",
    capabilities = capabilities, new_handler = function(project, options) fake_handler_fn,
    ...
  )
}

test_that("constructor builds a classed adapter with defaulted capabilities", {
  a <- minimal_adapter()
  expect_s3_class(a, "aui_backend_adapter")
  expect_s3_class(a, "aui_backend_fake")
  expect_identical(a$id, "fake")
  expect_identical(a$label, "Fake backend")
  caps <- a$capabilities
  expect_setequal(names(caps), names(.backend_capability_schema()))
  expect_identical(caps$permission_modes, character(0))
  expect_null(caps$models)
  expect_identical(caps$slash_actions, character(0))
  for (flag in c("concurrent_threads", "mcp_injection", "compaction",
                 "history_paging", "image_input")) {
    expect_identical(caps[[flag]], FALSE, info = flag)
  }
  expect_null(a$warmup)
  expect_null(a$job_record_prefix)
})

test_that("supplied capabilities override defaults", {
  a <- minimal_adapter(capabilities = list(
    permission_modes = c("default", "plan"), models = c("m1"),
    concurrent_threads = TRUE
  ))
  expect_identical(a$capabilities$permission_modes, c("default", "plan"))
  expect_identical(a$capabilities$models, "m1")
  expect_true(a$capabilities$concurrent_threads)
  expect_false(a$capabilities$compaction)
})

test_that("invalid id / label / new_handler raise classed errors naming the member", {
  bad <- function(...) new_backend_adapter(
    id = "ok", label = "L", capabilities = list(),
    new_handler = function(...) NULL, ...)
  expect_error(new_backend_adapter(id = "Bad-Id", label = "L",
    capabilities = list(), new_handler = function(...) NULL),
    class = "aui_backend_adapter_error", regexp = "id")
  expect_error(new_backend_adapter(id = c("a", "b"), label = "L",
    capabilities = list(), new_handler = function(...) NULL),
    class = "aui_backend_adapter_error", regexp = "id")
  expect_error(new_backend_adapter(id = "", label = "L",
    capabilities = list(), new_handler = function(...) NULL),
    class = "aui_backend_adapter_error", regexp = "id")
  expect_error(new_backend_adapter(id = "ok", label = 1,
    capabilities = list(), new_handler = function(...) NULL),
    class = "aui_backend_adapter_error", regexp = "label")
  expect_error(new_backend_adapter(id = "ok", label = "L",
    capabilities = list(), new_handler = "nope"),
    class = "aui_backend_adapter_error", regexp = "new_handler")
  expect_error(bad(warmup = "x"),
    class = "aui_backend_adapter_error", regexp = "warmup")
  expect_error(bad(set_autorun = TRUE),
    class = "aui_backend_adapter_error", regexp = "set_autorun")
  expect_error(bad(job_record_prefix = 1),
    class = "aui_backend_adapter_error", regexp = "job_record_prefix")
})

test_that("capabilities are type-checked and unknown keys rejected", {
  mk <- function(caps) new_backend_adapter(id = "ok", label = "L",
    capabilities = caps, new_handler = function(...) NULL)
  expect_error(mk(list(concurent_threads = TRUE)),
    class = "aui_backend_adapter_error", regexp = "concurent_threads")
  expect_error(mk(list(concurrent_threads = "yes")),
    class = "aui_backend_adapter_error", regexp = "concurrent_threads")
  expect_error(mk(list(compaction = c(TRUE, FALSE))),
    class = "aui_backend_adapter_error", regexp = "compaction")
  expect_error(mk(list(image_input = NA)),
    class = "aui_backend_adapter_error", regexp = "image_input")
  expect_error(mk(list(permission_modes = 1)),
    class = "aui_backend_adapter_error", regexp = "permission_modes")
  expect_error(mk(list(models = 1)),
    class = "aui_backend_adapter_error", regexp = "models")
  expect_error(mk(list(TRUE)),
    class = "aui_backend_adapter_error", regexp = "capabilities")
  expect_error(mk("x"),
    class = "aui_backend_adapter_error", regexp = "capabilities")
})

test_that("validator rejects non-adapters and tampered adapters", {
  expect_error(validate_backend_adapter(list(id = "x")),
    class = "aui_backend_adapter_error")
  a <- minimal_adapter()
  a$reset <- 42
  expect_error(validate_backend_adapter(a),
    class = "aui_backend_adapter_error", regexp = "reset")
  expect_identical(validate_backend_adapter(minimal_adapter())$id, "fake")
})

test_that("extra members via ... are kept but must be functions or NULL", {
  a <- minimal_adapter(extra_hook = function() 1)
  expect_true(adapter_supports(a, "extra_hook"))
  expect_error(minimal_adapter(extra_hook = 1),
    class = "aui_backend_adapter_error", regexp = "extra_hook")
})

test_that("format/print show id, label, members, capabilities without leaking values", {
  secret_path <- "/very/secret/path/.claude_session_map.rds"
  a <- minimal_adapter(
    warmup = function() secret_path,
    reset = function() NULL,
    job_record_prefix = ".claude_bg_",
    capabilities = list(permission_modes = c("default", "plan"),
                        concurrent_threads = TRUE)
  )
  out <- format(a)
  txt <- paste(out, collapse = "\n")
  expect_match(txt, "fake")
  expect_match(txt, "Fake backend")
  expect_match(txt, "warmup")
  expect_match(txt, "reset")
  expect_match(txt, "concurrent_threads")
  expect_match(txt, "default, plan", fixed = TRUE)
  expect_false(grepl("secret", txt))
  expect_output(print(a), "fake")
  expect_output(expect_invisible(print(a)))
})

test_that("adapter_supports / adapter_call: present, absent, erroring", {
  calls <- list()
  a <- minimal_adapter(
    warmup = function(thread_id, project = NULL) {
      calls[[length(calls) + 1L]] <<- list(thread_id, project)
      "warm"
    },
    reset = function() stop("boom secret-free")
  )
  expect_true(adapter_supports(a, "warmup"))
  expect_false(adapter_supports(a, "release"))
  expect_false(adapter_supports(a, "no_such_member"))
  expect_true(adapter_supports(a, "new_handler"))

  expect_identical(adapter_call(a, "warmup", "t1", project = "p"), "warm")
  expect_identical(calls[[1]], list("t1", "p"))

  expect_null(adapter_call(a, "release", "t1"))
  expect_identical(adapter_call(a, "release", "t1", default = FALSE), FALSE)

  expect_warning(
    res <- adapter_call(a, "reset", default = "fallback"),
    class = "aui_backend_adapter_call_error"
  )
  expect_identical(res, "fallback")
  w <- tryCatch(adapter_call(a, "reset"), warning = function(w) w)
  expect_match(conditionMessage(w), "fake")
  expect_match(conditionMessage(w), "reset")
  expect_identical(w$adapter_id, "fake")
  expect_identical(w$member, "reset")
  expect_s3_class(w$parent, "error")
})

test_that("adapter_call rejects non-adapters", {
  expect_error(adapter_call(list(), "warmup"), class = "aui_backend_adapter_error")
})

# ── claude_adapter(): pure delegation to handler attributes / helpers ──────────

spy_handler <- function() {
  log <- new.env()
  log$calls <- list()
  rec <- function(name) { force(name); function(...) {
    log$calls[[length(log$calls) + 1L]] <- list(name = name, args = list(...))
    paste0(name, "-result")
  }}
  h <- function(...) invisible(NULL)
  for (nm in c("warmup", "reset_clients", "release_session", "cleanup",
               "teardown", "set_default_permission_mode", "set_autorun",
               "set_run_r_enabled")) {
    attr(h, nm) <- rec(nm)
  }
  attr(h, "supports_concurrent_threads") <- TRUE
  attr(h, "ui_capabilities") <- list(
    permission_mode = list(value = "default", options = list(
      list(value = "default", label = "Ask"),
      list(value = "bypassPermissions", label = "Bypass"))),
    model = list(value = "m-a", options = list(
      list(value = "m-a", label = "A"), list(value = "m-b", label = "B")))
  )
  list(handler = h, log = log)
}

test_that("claude_adapter validates and derives capabilities from the handler", {
  s <- spy_handler()
  a <- claude_adapter(s$handler)
  expect_s3_class(a, "aui_backend_claude")
  expect_identical(a$id, "claude")
  expect_identical(validate_backend_adapter(a)$id, "claude")
  expect_true(a$capabilities$concurrent_threads)
  expect_identical(a$capabilities$permission_modes, c("default", "bypassPermissions"))
  expect_identical(a$capabilities$models, c("m-a", "m-b"))
  expect_true(a$capabilities$mcp_injection)
  expect_identical(a$job_record_prefix, ".claude_bg_")
  expect_identical(a$new_handler(project = "p", options = list()), s$handler)
})

test_that("claude_adapter lifecycle/settings members call the right attribute", {
  s <- spy_handler()
  a <- claude_adapter(s$handler)
  expect_identical(a$warmup("t1", project = "/p"), "warmup-result")
  a$reset()
  a$release("sid-1")
  a$cleanup()
  a$teardown()
  a$set_permission_mode("plan")
  a$set_autorun(TRUE)
  a$set_run_r_enabled(FALSE)
  got <- lapply(s$log$calls, function(x) x[c("name", "args")])
  expect_identical(vapply(got, `[[`, "", "name"), c(
    "warmup", "reset_clients", "release_session", "cleanup", "teardown",
    "set_default_permission_mode", "set_autorun", "set_run_r_enabled"))
  expect_identical(got[[1]]$args, list("t1", project = "/p"))
  expect_identical(got[[2]]$args, list())
  expect_identical(got[[3]]$args, list("sid-1"))
  expect_identical(got[[6]]$args, list("plan"))
  expect_identical(got[[7]]$args, list(TRUE))
  expect_identical(got[[8]]$args, list(FALSE))
})

test_that("claude_adapter leaves members NULL when handler lacks the attribute", {
  h <- function(...) NULL
  a <- claude_adapter(h)
  expect_false(adapter_supports(a, "warmup"))
  expect_false(adapter_supports(a, "teardown"))
  expect_false(a$capabilities$concurrent_threads)
  expect_null(adapter_call(a, "warmup", "t1"))
})

test_that("claude_adapter session/commands/mcp members delegate to existing helpers", {
  s <- spy_handler()
  seen <- new.env()
  local_mocked_bindings(
    list_claude_sessions = function(directory, limit = 100L, archived_ids = character(0)) {
      seen$list <- list(directory = directory, limit = limit, archived_ids = archived_ids)
      list("s")
    },
    load_claude_skills = function(project_dir, include_plugins = TRUE) {
      seen$skills <- project_dir
      list("skill")
    },
    make_claude_session_loader = function(session_map_path) {
      seen$loader_path <- session_map_path
      function(session_id, thread_id, send_thread, cursor = NULL, limit = 50L,
               project = NULL) {
        seen$load <- list(session_id, thread_id, cursor, limit, project)
        "loaded"
      }
    },
    .claude_rename_session = function(thread_id, title, session_map_path, directory = NULL) {
      seen$rename <- list(thread_id, title, session_map_path, directory)
      TRUE
    },
    .claude_delete_session = function(session_id, project, handler, archived_path,
                                      session_map_path, on_reappear = function() NULL,
                                      diagnostics_service = NULL) {
      seen$delete <- list(session_id, project, identical(handler, s$handler),
                          archived_path, session_map_path)
      TRUE
    }
  )
  a <- claude_adapter(s$handler, session_map_path = "MAP", archived_path = "ARCH")
  expect_identical(a$list_sessions("/proj", limit = NULL, archived_ids = "x"), list("s"))
  expect_identical(seen$list, list(directory = "/proj", limit = NULL, archived_ids = "x"))
  expect_identical(a$commands("/proj"), list("skill"))
  expect_identical(seen$skills, "/proj")
  expect_identical(a$load_session("sid", "tid", identity, cursor = "c", limit = 10L,
                                  project = "/proj"), "loaded")
  expect_identical(seen$loader_path, "MAP")
  expect_identical(seen$load, list("sid", "tid", "c", 10L, "/proj"))
  expect_true(a$rename_session("tid", "Title", project = "/proj"))
  expect_identical(seen$rename, list("tid", "Title", "MAP", "/proj"))
  expect_true(a$delete_session("sid", project = "/proj"))
  expect_identical(seen$delete, list("sid", "/proj", TRUE, "ARCH", "MAP"))
  servers <- list(r = list(type = "sdk"))
  expect_identical(a$mcp_config(servers), servers)
})

test_that("claude_adapter omits path-bound session members without paths", {
  a <- claude_adapter(spy_handler()$handler)
  expect_true(adapter_supports(a, "list_sessions"))
  expect_true(adapter_supports(a, "commands"))
  expect_false(adapter_supports(a, "load_session"))
  expect_false(adapter_supports(a, "rename_session"))
  expect_false(adapter_supports(a, "delete_session"))
})

test_that("claude_adapter rejects a non-function handler", {
  expect_error(claude_adapter("nope"), class = "aui_backend_adapter_error",
               regexp = "handler")
})

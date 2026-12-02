# Field report 2026-12-02: the key was only in ~/.bashrc (written after the
# Workbench session started), so the session environment had no KIRO_API_KEY;
# claude-kiro (reads ~/.bashrc as text) worked, kiro-cli acp said "Not logged in".
# Same rules as claude-kiro's find_kiro_key: last line wins, literal values only.

write_bashrc <- function(lines) {
  home <- withr::local_tempdir(.local_envir = parent.frame())
  writeLines(lines, file.path(home, ".bashrc"))
  home
}

test_that("the key is read from ~/.bashrc when the environment has none", {
  withr::local_envvar(KIRO_API_KEY = NA)
  home <- write_bashrc(c("# Kiro API key", "export KIRO_API_KEY=\"ksk_double\""))
  expect_identical(.kiro_api_key_env(home), c(KIRO_API_KEY = "ksk_double"))
  home <- write_bashrc("export KIRO_API_KEY='ksk_single'")
  expect_identical(.kiro_api_key_env(home), c(KIRO_API_KEY = "ksk_single"))
  home <- write_bashrc("  KIRO_API_KEY=ksk_bare   # comment")
  expect_identical(.kiro_api_key_env(home), c(KIRO_API_KEY = "ksk_bare"))
  home <- write_bashrc(c("export KIRO_API_KEY=ksk_old", "export KIRO_API_KEY=ksk_new"))
  expect_identical(.kiro_api_key_env(home), c(KIRO_API_KEY = "ksk_new"))
})

test_that("values bash would expand, empty values and missing files give nothing", {
  withr::local_envvar(KIRO_API_KEY = NA)
  for (line in c("export KIRO_API_KEY=\"$(cat ~/.key)\"", "export KIRO_API_KEY=$OTHER",
                 "export KIRO_API_KEY=`cat k`", "export KIRO_API_KEY=\"\"", "export KIRO_API_KEY=",
                 "export KIRO_API_KEY=\"unterminated", "# export KIRO_API_KEY=ksk_commented")) {
    expect_null(.kiro_api_key_env(write_bashrc(line)), label = line)
  }
  expect_null(.kiro_api_key_env(withr::local_tempdir()))
})

test_that("a key already in the environment is left to the child (nothing added)", {
  withr::local_envvar(KIRO_API_KEY = "ksk_from_env")
  expect_null(.kiro_api_key_env(write_bashrc("export KIRO_API_KEY=ksk_file")))
})

test_that("make_kiro_handler evaluates a function env when it starts the client", {
  seen <- NULL
  calls <- 0L
  factory <- function(command, args, env, ...) {
    seen <<- env
    stop("stop here")
  }
  handler <- make_kiro_handler(command = "unused", client_factory = factory,
                               env = function() { calls <<- calls + 1L; c(A = "1", KIRO_API_KEY = "ksk_fn") })
  withr::defer(attr(handler, "teardown")())
  expect_identical(calls, 0L)    # not read at construction
  p <- handler(message = "hi", thread_id = "t", attachments = list(),
               on_chunk = function(...) NULL, on_done = function(...) NULL, on_error = function(...) NULL)
  for (i in 1:50) later::run_now(0.01)
  expect_identical(calls, 1L)
  expect_identical(seen, c(A = "1", KIRO_API_KEY = "ksk_fn"))
})

test_that("the Kiro adapter adds the ~/.bashrc key unless options$env sets one", {
  withr::local_envvar(KIRO_API_KEY = NA)
  home <- write_bashrc("export KIRO_API_KEY=ksk_adapter")
  expect_identical(.kiro_child_env(c(X = "1"), home = home), c(X = "1", KIRO_API_KEY = "ksk_adapter"))
  expect_identical(.kiro_child_env(NULL, home = home), c(KIRO_API_KEY = "ksk_adapter"))
  expect_identical(.kiro_child_env(c(KIRO_API_KEY = "ksk_explicit"), home = home),
                   c(KIRO_API_KEY = "ksk_explicit"))
  expect_null(.kiro_child_env(NULL, home = withr::local_tempdir()))
})

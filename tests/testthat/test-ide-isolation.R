# setup-isolate-ide.R must keep every test away from the developer's real RStudio.

test_that("tests cannot reach a real RStudio through rstudioapi", {
  skip_if_not_installed("rstudioapi")
  for (name in aui_test_ide_vars) {
    expect_true(is.na(Sys.getenv(name, unset = NA)), info = name)
  }
  expect_false(rstudioapi::isAvailable(child_ok = TRUE))
  expect_false(rstudioapi::isAvailable())
})

test_that("child R processes inherit the cleared IDE variables", {
  skip_if_not_installed("callr")
  skip_on_cran()
  leaked <- callr::r(function(vars) vars[!is.na(Sys.getenv(vars, unset = NA))],
                     args = list(vars = aui_test_ide_vars))
  expect_length(leaked, 0L)
})

test_that("verification scripts clear the same IDE variables as the tests", {
  helper <- testthat::test_path("..", "verify", "ide_isolation.R")
  skip_if_not(file.exists(helper), "tests/verify is not shipped with the package")
  scope <- new.env()
  withr::with_envvar(c(RSTUDIOAPI_IPC_REQUESTS_FILE = "x"), sys.source(helper, envir = scope))
  expect_setequal(scope$.aui_ide_ipc_vars, aui_test_ide_vars)
  expect_true(is.na(Sys.getenv("RSTUDIOAPI_IPC_REQUESTS_FILE", unset = NA)))
})

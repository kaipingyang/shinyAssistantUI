# 9056 (LOCAL-014): shiny's serviceApp() passes later::next_op_secs() (seconds) to
# httpuv::service(timeoutMs) (milliseconds). With any later timer pending (the
# memory guard every 5 s, the instance refresh every 60 s) the Job's loop then
# waits 1-5 ms per turn: ~25,000 turns and ~7 s CPU per idle minute. The Job fixes
# the unit in its own process only, and only for the exact known shapes.

buggy_formals_shape <- function() {
  # shiny 1.14 / 1.15.0.9000
  f <- function(timeout = max(1, min(maxTimeout, timerCallbacks$timeToNextEvent(),
                                     later::next_op_secs()))) {
    timerCallbacks$executeElapsed()
    maxTimeout <- ifelse(interactive(), 100, 1000)
    service(timeout)
  }
  f
}

buggy_body_shape <- function() {
  # shiny 1.8.x
  function() {
    timerCallbacks$executeElapsed()
    maxTimeout <- ifelse(interactive(), 100, 1000)
    timeout <- max(1, min(maxTimeout, timerCallbacks$timeToNextEvent(),
                          later::next_op_secs()))
    service(timeout)
  }
}

has_ms_conversion <- function(f) {
  any(grepl("later::next_op_secs() * 1000", c(deparse(formals(f)), deparse(body(f))), fixed = TRUE))
}

test_that("the timeout default of shiny 1.14+ is converted to milliseconds", {
  fixed <- .aui_shiny_service_fix(buggy_formals_shape())
  expect_true(is.function(fixed))
  expect_true(has_ms_conversion(fixed))
  expect_identical(body(fixed), body(buggy_formals_shape()))
})

test_that("the timeout line of shiny 1.8 is converted to milliseconds", {
  fixed <- .aui_shiny_service_fix(buggy_body_shape())
  expect_true(is.function(fixed))
  expect_true(has_ms_conversion(fixed))
})

test_that("an unknown or already fixed shape is left alone", {
  expect_null(.aui_shiny_service_fix(function() service(100)))
  once <- .aui_shiny_service_fix(buggy_formals_shape())
  expect_null(.aui_shiny_service_fix(once))
  expect_null(.aui_shiny_service_fix("not a function"))
})

test_that("the fix keeps the function's environment", {
  f <- buggy_formals_shape()
  env <- new.env()
  environment(f) <- env
  expect_identical(environment(.aui_shiny_service_fix(f)), env)
})

test_that("applying the fix assigns only a converted function and can be turned off", {
  assigned <- list()
  assign_fn <- function(name, value, ns) assigned[[length(assigned) + 1L]] <<- list(name, value, ns)
  expect_true(.aui_apply_shiny_service_fix(get_fn = buggy_formals_shape, assign_fn = assign_fn))
  expect_length(assigned, 1L)
  expect_identical(assigned[[1L]][[1L]], "serviceApp")
  expect_identical(assigned[[1L]][[3L]], "shiny")
  expect_true(has_ms_conversion(assigned[[1L]][[2L]]))

  assigned <- list()
  expect_false(.aui_apply_shiny_service_fix(get_fn = function() function() service(100), assign_fn = assign_fn))
  expect_length(assigned, 0L)

  withr::local_options(shinyAssistantUI.fix_shiny_service_timeout = FALSE)
  expect_false(.aui_apply_shiny_service_fix(get_fn = buggy_formals_shape, assign_fn = assign_fn))
  expect_length(assigned, 0L)
})

test_that("the installed shiny is either fixed or left alone, never broken", {
  skip_if_not_installed("shiny")
  real <- get("serviceApp", envir = asNamespace("shiny"))
  fixed <- .aui_shiny_service_fix(real)
  if (!is.null(fixed)) {
    expect_true(has_ms_conversion(fixed))
    expect_identical(names(formals(fixed)), names(formals(real)))
  } else {
    succeed()
  }
})

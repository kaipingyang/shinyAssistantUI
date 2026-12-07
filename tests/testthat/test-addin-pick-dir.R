# 2026-11-29 feedback: switching folder needed a second click. rstudioapi's
# background-job IPC gives up after 10 s, so a slower pick failed and its late
# answer was returned by the next click.
skip_if_not_installed("rstudioapi")
skip_if_not_installed("callr")

local_ipc <- function(env = parent.frame()) {
  d <- withr::local_tempdir(.local_envir = env)
  files <- list(req = file.path(d, "req.rds"), resp = file.path(d, "resp.rds"))
  withr::local_envvar(RSTUDIOAPI_IPC_REQUESTS_FILE = files$req, RSTUDIOAPI_IPC_RESPONSE_FILE = files$resp,
                      RSTUDIOAPI_IPC_SHARED_SECRET = "s", .local_envir = env)
  files
}
# A fake RStudio that answers each request after `delays[n]` seconds.
fake_rstudio <- function(files, answers, delays) {
  callr::r_bg(function(req, resp, answers, delays) {
    n <- 0L; t0 <- Sys.time()
    while (difftime(Sys.time(), t0, units = "secs") < 30 && n < length(answers)) {
      if (file.exists(req)) { n <- n + 1L; unlink(req); Sys.sleep(delays[[n]]); saveRDS(answers[[n]], resp) }
      Sys.sleep(0.05)
    }
  }, args = list(req = files$req, resp = files$resp, answers = answers, delays = delays))
}

test_that("a slow pick still returns the chosen folder", {
  files <- local_ipc()
  withr::local_options(rstudioapi.remote.timeout = 1)   # stand-in for the 10 s default
  fake <- fake_rstudio(files, list("/picked/slow"), list(2.5))
  on.exit(fake$kill(), add = TRUE)
  picked <- shinyAssistantUI:::.addin_select_directory(
    select = function() get("callRemote", asNamespace("rstudioapi"))(quote(selectDirectory()), environment()),
    timeout = 10)
  expect_identical(picked, "/picked/slow")
  expect_identical(getOption("rstudioapi.remote.timeout"), 1)
})

test_that("a late answer from an earlier pick is not taken as this pick", {
  files <- local_ipc()
  saveRDS("/stale/answer", files$resp)                  # left behind by a timed-out pick
  fake <- fake_rstudio(files, list("/picked/now"), list(0.2))
  on.exit(fake$kill(), add = TRUE)
  picked <- shinyAssistantUI:::.addin_select_directory(
    select = function() get("callRemote", asNamespace("rstudioapi"))(quote(selectDirectory()), environment()),
    timeout = 10)
  expect_identical(picked, "/picked/now")
})

test_that("a cancelled or failed pick returns NULL", {
  expect_null(shinyAssistantUI:::.addin_select_directory(select = function() NULL))
  expect_null(shinyAssistantUI:::.addin_select_directory(select = function() stop("no RStudio")))
  expect_null(shinyAssistantUI:::.addin_select_directory(select = function() ""))
})

test_that("the support-bundle file dialog uses the same long wait", {
  ctrl <- shinyAssistantUI:::.new_support_bundle_controller
  expect_true(any(grepl(".addin_rstudio_dialog", deparse(formals(ctrl)$picker), fixed = TRUE)))
})

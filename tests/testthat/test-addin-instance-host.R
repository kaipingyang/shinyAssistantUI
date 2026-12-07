# Plan 211 (0.5.7.9053): instance files are shared through HOME, but a Job's
# process can only be seen from the host (container) it runs on. A probe from
# another Workbench session or a Pod must not record a live Job as `vanished` or
# remove its instance file (seen 2026-12-07).

host_storage_home <- function(env = parent.frame()) {
  home <- withr::local_tempdir(.local_envir = env)
  withr::local_envvar(SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"), .local_envir = env)
  dir <- shinyAssistantUI:::.aui_storage_path("logs")
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  dir
}

utc <- function(time) format(time, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")

write_instance <- function(dir, name, ...) {
  log <- file.path(dir, paste0(name, ".log"))
  shinyAssistantUI:::.claude_bg_log_event(log, "starting", mode = "chat", port = 5100L)
  path <- shinyAssistantUI:::.aui_instance_path(log)
  shinyAssistantUI:::.aui_instance_write_json(path, list(mode = "chat", host = "127.0.0.1", ...))
  list(log = log, path = path)
}

events <- function(log) vapply(shinyAssistantUI:::.aui_lifecycle_rows(log), function(r) r$event, "")

test_that("the host id names this host and is stable", {
  id <- shinyAssistantUI:::.aui_host_id()
  expect_true(is.character(id) && length(id) == 1L && nzchar(id))
  expect_identical(shinyAssistantUI:::.aui_host_id(), id)
})

test_that("locality: same host, another host, or an older file without a host", {
  here <- shinyAssistantUI:::.aui_host_id()
  expect_identical(shinyAssistantUI:::.aui_instance_locality(list(host_id = here)), "local")
  expect_identical(shinyAssistantUI:::.aui_instance_locality(list(host_id = "pod-b/pid:[1]")), "remote")
  expect_identical(shinyAssistantUI:::.aui_instance_locality(list()), "unknown")
  expect_identical(shinyAssistantUI:::.aui_instance_locality(list(host_id = "")), "unknown")
})

test_that("a dead Job on this host is recorded as vanished and its file removed", {
  dir <- host_storage_home()
  job <- write_instance(dir, "claude-chat-h1-g1-p5101", pid = 2147483000L, start_token = "x",
                        host_id = shinyAssistantUI:::.aui_host_id(), updated_at = utc(Sys.time()))
  shinyAssistantUI:::.aui_sweep_stale_instances(dir)
  expect_false(file.exists(job$path))
  expect_identical(events(job$log), c("starting", "vanished"))
})

test_that("a Job on another host that is still refreshing is left alone", {
  dir <- host_storage_home()
  job <- write_instance(dir, "claude-chat-h2-g1-p5102", pid = 2147483000L, start_token = "x",
                        host_id = "other-pod/pid:[4026531836]", updated_at = utc(Sys.time()))
  shinyAssistantUI:::.aui_sweep_stale_instances(dir)
  expect_true(file.exists(job$path))
  expect_identical(events(job$log), "starting")
})

test_that("a Job on another host that stopped refreshing is not removed, only marked", {
  dir <- host_storage_home()
  job <- write_instance(dir, "claude-chat-h3-g1-p5103", pid = 2147483000L, start_token = "x",
                        host_id = "other-pod/pid:[4026531836]", port = 5103L,
                        updated_at = utc(Sys.time() - 3600))
  shinyAssistantUI:::.aui_sweep_stale_instances(dir)
  expect_true(file.exists(job$path))
  expect_identical(events(job$log), "starting")
  probed <- list()
  local_mocked_bindings(.aui_probe_instance_port = function(host, port, timeout = 2) {
    probed[[length(probed) + 1L]] <<- port
    list(ok = TRUE, ms = 1)
  })
  out <- NULL
  printed <- capture.output(out <- addin_status(probe = TRUE))
  expect_length(out$instances, 1L)
  instance <- out$instances[[1L]]
  expect_identical(instance$where, "remote")
  expect_true(is.na(instance$alive))
  expect_true(isTRUE(instance$stale))
  expect_length(probed, 0L)                       # another host's 127.0.0.1 is not ours
  expect_true(any(grepl("another host", printed)))
  expect_true(file.exists(job$path))
})

test_that("an older file without a host is only removed once it stopped refreshing", {
  dir <- host_storage_home()
  fresh <- write_instance(dir, "claude-chat-h4-g1-p5104", pid = 2147483000L, start_token = "x",
                          updated_at = utc(Sys.time()))
  stale <- write_instance(dir, "claude-chat-h5-g1-p5105", pid = 2147483000L, start_token = "x",
                          updated_at = utc(Sys.time() - 3600))
  shinyAssistantUI:::.aui_sweep_stale_instances(dir)
  expect_true(file.exists(fresh$path))
  expect_identical(events(fresh$log), "starting")
  expect_false(file.exists(stale$path))
  expect_identical(events(stale$log), c("starting", "vanished"))
})

test_that("reuse skips a Job on another host without removing its file", {
  dir <- host_storage_home()
  job <- write_instance(dir, "claude-chat-h6-g1-p5106", pid = 2147483000L, start_token = "x",
                        host_id = "other-pod/pid:[4026531836]", nonce = "n-remote",
                        request_key = "chat::/r", request_hash = "h-r", port = 5106L,
                        updated_at = utc(Sys.time()))
  probed <- 0L
  found <- shinyAssistantUI:::.aui_find_live_instance("chat::/r", "h-r",
                                                     function(instance) { probed <<- probed + 1L; TRUE }, dir)
  expect_null(found)
  expect_identical(probed, 0L)
  expect_true(file.exists(job$path))
  expect_identical(events(job$log), "starting")
})

test_that("the stale threshold is at least five minutes and five refresh periods", {
  withr::local_options(shinyAssistantUI.instance_refresh_secs = 2)
  expect_identical(shinyAssistantUI:::.aui_instance_stale_secs(), 300)
  withr::local_options(shinyAssistantUI.instance_refresh_secs = 120)
  expect_identical(shinyAssistantUI:::.aui_instance_stale_secs(), 600)
})

test_that("every instance record carries this host's id", {
  record <- shinyAssistantUI:::.aui_instance_record(list(pid = 1L), clients = list())
  expect_identical(record$host_id, shinyAssistantUI:::.aui_host_id())
  expect_true(is.character(record$updated_at))
})

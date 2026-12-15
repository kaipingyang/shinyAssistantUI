# Plan 204 (0.5.7.9045): Job exit records, instance file, addin_status(),
# Viewer call log, idle CLI reclaim and process-tree cleanup on disconnect.

local_storage_home <- function(env = parent.frame()) {
  home <- withr::local_tempdir(.local_envir = env)
  withr::local_envvar(SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"), .local_envir = env)
  dir <- shinyAssistantUI:::.aui_storage_path("logs")
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  dir
}

log_rows <- function(path) shinyAssistantUI:::.aui_lifecycle_rows(path)

# ── exit records ──────────────────────────────────────────────────────────────
test_that("exit details map each outcome to a reason", {
  d <- shinyAssistantUI:::.aui_exit_details
  expect_identical(d("completed")$reason, "normal")
  expect_identical(d("quit")$reason, "quit")
  expect_identical(d("failed")$exit_code, 1L)
  expect_identical(d("interrupted")$signal, "SIGINT")
  expect_identical(d("vanished")$reason, "vanished")
  expect_identical(d("stopped")$reason, "unknown")
})

test_that("Quit turns a completed exit into quit", {
  state <- shinyAssistantUI:::.aui_instance_state
  old <- state$quit
  withr::defer(state$quit <- old)
  state$quit <- FALSE
  expect_identical(shinyAssistantUI:::.aui_exit_outcome("completed"), "completed")
  shinyAssistantUI:::.aui_mark_quit()
  expect_identical(shinyAssistantUI:::.aui_exit_outcome("completed"), "quit")
  expect_identical(shinyAssistantUI:::.aui_exit_outcome("failed"), "failed")
})

test_that("error summaries keep the first line and drop credential-looking text", {
  s <- shinyAssistantUI:::.aui_condition_summary(simpleError(paste(
    "could not connect: token=abc api_key=zzz", strrep("A", 40), "\nsecond line"
  )))
  expect_false(grepl("second", s))
  expect_false(grepl("zzz|AAAAAAAAAAAAAAAAAAAAAAAA", s))
  expect_true(grepl("could not connect", s))
  expect_lte(nchar(s), 120L)
  expect_null(shinyAssistantUI:::.aui_condition_summary(simpleError("")))
})

test_that("exit events carry reason, exit code, signal, duration and summary", {
  dir <- local_storage_home()
  log <- file.path(dir, "claude-chat-1-g1-p5001.log")
  shinyAssistantUI:::.claude_bg_log_event(log, "failed", mode = "chat", port = 5001L,
    summary = "boom happened", reason = "error", exit_code = 1L, duration_ms = 1234)
  row <- log_rows(log)[[1L]]
  expect_identical(row$event, "failed")
  expect_identical(row$reason, "error")
  expect_identical(row$exit_code, "1")
  expect_identical(row$duration_ms, "1234")
  expect_identical(row$condition, "boom_happened")
})

# ── instance file ─────────────────────────────────────────────────────────────
test_that("the instance file is written atomically, refreshed and removed at exit", {
  dir <- local_storage_home()
  path <- shinyAssistantUI:::.aui_instance_path(file.path(dir, "claude-chat-2-g1-p5002.log"))
  queue <- list()
  stop_writer <- shinyAssistantUI:::.aui_instance_start_writer(
    path, list(version = 1L, pid = Sys.getpid(), port = 5002L),
    schedule = function(callback, delay) queue[[length(queue) + 1L]] <<- callback
  )
  queue[[1L]]()
  expect_true(file.exists(path))
  expect_false(file.exists(paste0(path, ".tmp")))
  record <- jsonlite::fromJSON(path, simplifyVector = FALSE)
  expect_identical(record$port, 5002L)
  expect_true(is.character(record$updated_at))
  stop_writer()
  expect_false(file.exists(path))
  queue[[2L]]()                                  # a late tick writes nothing
  expect_false(file.exists(path))
})

test_that("a Job that vanished is recorded once and its instance file removed", {
  dir <- local_storage_home()
  log <- file.path(dir, "claude-chat-3-g1-p5003.log")
  shinyAssistantUI:::.claude_bg_log_event(log, "starting", mode = "chat", port = 5003L)
  instance <- shinyAssistantUI:::.aui_instance_path(log)
  shinyAssistantUI:::.aui_instance_write_json(instance, list(pid = 2147483000L, start_token = "x",
                                                            mode = "chat", port = 5003L,
                                                            started_at = "2026-12-06T00:00:00Z"))
  # A live instance (this R process) is kept.
  live <- shinyAssistantUI:::.aui_instance_path(file.path(dir, "claude-chat-4-g1-p5004.log"))
  shinyAssistantUI:::.aui_instance_write_json(live, list(pid = Sys.getpid(), mode = "chat", port = 5004L))
  swept <- shinyAssistantUI:::.aui_sweep_stale_instances(dir)
  expect_identical(basename(swept), basename(instance))
  expect_false(file.exists(instance))
  expect_true(file.exists(live))
  events <- vapply(log_rows(log), function(r) r$event, "")
  expect_identical(events, c("starting", "vanished"))
  # A second sweep does not add another record.
  shinyAssistantUI:::.aui_instance_write_json(instance, list(pid = 2147483000L, mode = "chat", port = 5003L))
  shinyAssistantUI:::.aui_sweep_stale_instances(dir)
  expect_identical(sum(vapply(log_rows(log), function(r) r$event == "vanished", TRUE)), 1L)
})

test_that("a Job whose log already has an exit is not recorded as vanished", {
  dir <- local_storage_home()
  log <- file.path(dir, "claude-chat-5-g1-p5005.log")
  shinyAssistantUI:::.claude_bg_log_event(log, "starting", mode = "chat", port = 5005L)
  shinyAssistantUI:::.claude_bg_log_event(log, "quit", mode = "chat", port = 5005L)
  shinyAssistantUI:::.aui_instance_write_json(shinyAssistantUI:::.aui_instance_path(log),
                                            list(pid = 2147483000L, mode = "chat", port = 5005L))
  shinyAssistantUI:::.aui_sweep_stale_instances(dir)
  expect_identical(vapply(log_rows(log), function(r) r$event, ""), c("starting", "quit"))
})

# ── addin_status() ────────────────────────────────────────────────────────────
test_that("addin_status() reports instances and only checks their own ports", {
  dir <- local_storage_home()
  probed <- list()
  local_mocked_bindings(.aui_probe_instance_port = function(host, port, timeout = 2) {
    probed[[length(probed) + 1L]] <<- list(host = host, port = port)
    list(ok = TRUE, ms = 3)
  })
  log <- file.path(dir, "claude-chat-6-g1-p5006.log")
  shinyAssistantUI:::.claude_bg_log_event(log, "starting", mode = "chat", port = 5006L)
  shinyAssistantUI:::.aui_instance_write_json(shinyAssistantUI:::.aui_instance_path(log), list(
    pid = Sys.getpid(), host = "127.0.0.1", port = 5006L, mode = "chat",
    package_version = "0.5.7.9045", log = log, clients = list()
  ))
  dead <- file.path(dir, "claude-chat-7-g1-p5007.log")
  shinyAssistantUI:::.aui_instance_write_json(shinyAssistantUI:::.aui_instance_path(dead), list(
    pid = 2147483000L, host = "127.0.0.1", port = 5007L, mode = "chat"))
  out <- NULL
  printed <- capture.output(out <- addin_status(probe = TRUE))
  expect_named(out, c("instances", "recent", "viewer_calls"))
  expect_length(out$instances, 1L)               # the dead one was swept
  expect_true(out$instances[[1L]]$alive)
  expect_true(out$instances[[1L]]$answers)
  expect_identical(vapply(probed, function(p) as.integer(p$port), 1L), 5006L)
  expect_true(any(grepl("running, answers", printed)))
  expect_true(any(grepl("starting", printed)))
})

test_that("the port probe refuses anything but a local host", {
  expect_true(is.na(shinyAssistantUI:::.aui_probe_instance_port("example.org", 80L)$ok))
  expect_true(is.na(shinyAssistantUI:::.aui_probe_instance_port("127.0.0.1", NA)$ok))
})

test_that("a live instance for the same request is found; a dead one is removed", {
  dir <- local_storage_home()
  live_log <- file.path(dir, "claude-chat-8-g1-p5008.log")
  shinyAssistantUI:::.aui_instance_write_json(shinyAssistantUI:::.aui_instance_path(live_log), list(
    pid = Sys.getpid(), host = "127.0.0.1", port = 5008L, mode = "chat", nonce = "n-live",
    request_key = "chat::/p", request_hash = "h1", log = live_log))
  dead_log <- file.path(dir, "claude-chat-9-g1-p5009.log")
  shinyAssistantUI:::.aui_instance_write_json(shinyAssistantUI:::.aui_instance_path(dead_log), list(
    pid = 2147483000L, host = "127.0.0.1", port = 5009L, mode = "chat", nonce = "n-dead",
    request_key = "chat::/q", request_hash = "h2"))
  seen <- list()
  probe <- function(instance) { seen[[length(seen) + 1L]] <<- instance; identical(instance$nonce, "n-live") }
  found <- shinyAssistantUI:::.aui_find_live_instance("chat::/p", "h1", probe, dir)
  expect_identical(found$port, 5008L)
  expect_null(shinyAssistantUI:::.aui_find_live_instance("chat::/p", "other-hash", probe, dir))
  expect_null(shinyAssistantUI:::.aui_find_live_instance("chat::/q", "h2", probe, dir))
  expect_false(file.exists(shinyAssistantUI:::.aui_instance_path(dead_log)))
  # Not answering: not reused (and the live process's file is kept).
  expect_null(shinyAssistantUI:::.aui_find_live_instance("chat::/p", "h1", function(i) FALSE, dir))
  expect_true(file.exists(shinyAssistantUI:::.aui_instance_path(live_log)))
})

# ── Viewer call log ───────────────────────────────────────────────────────────
test_that("Viewer calls are logged with host:port only", {
  t <- shinyAssistantUI:::.viewer_call_target
  expect_identical(t("http://127.0.0.1:45107/?viewer_pane=1&x=secret"), "127.0.0.1:45107")
  expect_identical(t("https://localhost/app?q=1"), "localhost")
  expect_identical(t("/s/abc/p/80f3d690/?viewer_pane=1"), "proxied")
  expect_identical(t("/tmp/Rtmp/file123/index.html"), "file")
  path <- tempfile(fileext = ".log")
  shinyAssistantUI:::.viewer_call_log("http://127.0.0.1:45107/?token=abc", own = FALSE, path = path)
  shinyAssistantUI:::.viewer_call_log("http://127.0.0.1:46561", own = TRUE, path = path)
  lines <- readLines(path)
  expect_length(lines, 2L)
  expect_match(lines[[1L]], "target=127.0.0.1:45107 caller=other$")
  expect_match(lines[[2L]], "caller=addin$")
  expect_false(any(grepl("token", lines)))
})

test_that("the Viewer call log stays bounded", {
  path <- tempfile(fileext = ".log")
  for (i in 1:40) shinyAssistantUI:::.viewer_call_log(sprintf("http://127.0.0.1:%d/", 5000 + i),
                                                      own = FALSE, path = path, keep = 10L)
  expect_lte(length(readLines(path)), 10L + 7L)
  expect_match(utils::tail(readLines(path), 1L), "127.0.0.1:5040")
})

test_that("the tracker logs every call and still calls the original viewer", {
  path <- tempfile(fileext = ".log")
  local_mocked_bindings(.viewer_call_log_path = function() path)
  calls <- character()
  original <- function(url, height = NULL) calls <<- c(calls, url)
  current <- original
  shinyAssistantUI:::.install_viewer_tracker(get_option = function(name) current,
                                            set_option = function(viewer) current <<- viewer)
  current("http://127.0.0.1:41000/")
  shinyAssistantUI:::.viewer_restore_own(function() current("http://127.0.0.1:41001/"))
  expect_identical(calls, c("http://127.0.0.1:41000/", "http://127.0.0.1:41001/"))
  lines <- readLines(path)
  expect_match(lines[[1L]], "41000 caller=other")
  expect_match(lines[[2L]], "41001 caller=addin")
})

# ── page_session details ──────────────────────────────────────────────────────
test_that("page_session end rows carry the page's visibility and idle time", {
  rows <- list()
  now <- 1000
  r <- shinyAssistantUI:::.new_viewer_restore(
    reopen = function(...) NULL, notify = function(...) NULL,
    emit = function(event, metrics) rows[[length(rows) + 1L]] <<- metrics,
    schedule = function(cb, delay) function() NULL, grace = 20, now = function() now
  )
  r$session_started()
  now <- 1010
  r$session_ended(NULL, list(visibility = "hidden", last_activity_at = 1004))
  end <- rows[[2L]]
  expect_identical(names(end), c("phase", "openSessions", "durationMs", "unload", "visibility", "idleMs",
                                 "pings", "pingAgoMs", "rttP50Ms", "rttMaxMs", "offlineCount", "offlineAgoMs"))
  expect_identical(end$visibility, "hidden")
  expect_equal(end$idleMs, 6000)
  expect_identical(rows[[1L]]$visibility, "unknown")
  ok <- shinyAssistantUI:::.diagnostics_canonical_row("page_session", end)
  expect_false(is.null(ok))
  expect_false(is.null(shinyAssistantUI:::.diagnostics_canonical_row("cli_idle_close", list(idleMinutes = 31, projectKey = 1, sessionKey = 2))))
})

# ── idle CLI reclaim ──────────────────────────────────────────────────────────
fake_client <- function() {
  env <- new.env(); env$disconnects <- 0L
  env$disconnect <- function() { env$disconnects <- env$disconnects + 1L; invisible(NULL) }
  env
}

reclaim_handler <- function(env = parent.frame()) {
  handler <- make_claude_handler(session_map_path = tempfile(fileext = ".rds"))
  withr::defer(attr(handler, "cleanup")(), envir = env)
  handler
}

test_that("an idle CLI is closed after the configured minutes", {
  withr::local_options(shinyAssistantUI.cli_idle_minutes = 30)
  handler <- reclaim_handler()
  client <- fake_client()
  attr(handler, ".register_client")("idle-thread", client)
  attr(handler, ".touch_client")("idle-thread", Sys.time() - 31 * 60)
  closed <- attr(handler, ".reap_idle_clients")()
  expect_identical(closed, "idle-thread")
  expect_false(attr(handler, ".has_client")("idle-thread"))
  later::run_now(0.2)
  expect_identical(client$disconnects, 1L)
})

test_that("a recently used CLI is kept", {
  withr::local_options(shinyAssistantUI.cli_idle_minutes = 30)
  handler <- reclaim_handler()
  attr(handler, ".register_client")("fresh", fake_client())
  attr(handler, ".touch_client")("fresh", Sys.time() - 10 * 60)
  expect_length(attr(handler, ".reap_idle_clients")(), 0L)
  expect_true(attr(handler, ".has_client")("fresh"))
})

test_that("reclaim never closes a busy thread", {
  withr::local_options(shinyAssistantUI.cli_idle_minutes = 1)
  handler <- reclaim_handler()
  long_ago <- Sys.time() - 120 * 60
  # A reply is running.
  attr(handler, ".register_client")("running", fake_client())
  attr(handler, "attach_ui_owner")("running", "page", list(on_chunk = function(...) NULL))
  attr(handler, ".set_active_turn")("running", "page")
  attr(handler, ".touch_client")("running", long_ago)
  # A reply kept after its page left (Plan 203).
  attr(handler, ".register_client")("kept", fake_client())
  attr(handler, "attach_ui_owner")("kept", "page-k", list(on_chunk = function(...) NULL))
  attr(handler, ".set_active_turn")("kept", "page-k")
  attr(handler, "detach_ui_owner")("page-k", keep_active = TRUE)
  attr(handler, ".touch_client")("kept", long_ago)
  # An approval card is waiting.
  attr(handler, ".register_client")("approval", fake_client())
  attr(handler, ".remember_approval_card")("approval", list(
    tool_call_id = "tool-9", tool_name = "Bash", args = list(command = "ls"),
    annotations = list(requiresApproval = TRUE)))
  attr(handler, ".touch_client")("approval", long_ago)
  expect_length(attr(handler, ".reap_idle_clients")(), 0L)
  for (tid in c("running", "kept", "approval")) expect_true(attr(handler, ".has_client")(tid), info = tid)
})

test_that("0 or NA turns reclaim off", {
  handler <- reclaim_handler()
  attr(handler, ".register_client")("t", fake_client())
  attr(handler, ".touch_client")("t", Sys.time() - 999 * 60)
  for (value in list(0, NA, "x")) {
    withr::local_options(shinyAssistantUI.cli_idle_minutes = value)
    expect_length(attr(handler, ".reap_idle_clients")(), 0L)
  }
  expect_true(attr(handler, ".has_client")("t"))
})

test_that("the clients snapshot lists thread, session, activity and busy state", {
  handler <- reclaim_handler()
  attr(handler, ".register_client")("thread-abcdef123", fake_client())
  rows <- attr(handler, ".clients_snapshot")()
  expect_length(rows, 1L)
  expect_identical(rows[[1L]]$thread, "thread-a")
  expect_true(is.na(rows[[1L]]$pid))
  expect_false(rows[[1L]]$busy)
  expect_true(any(vapply(shinyAssistantUI:::.aui_clients_snapshot(),
                         function(r) identical(r$thread, "thread-a"), TRUE)))
})

# ── retired connections leave no processes behind ────────────────────────────
test_that("disconnecting ends the CLI's leftover child processes", {
  skip_on_os(c("windows", "mac"))
  skip_if_not(dir.exists("/proc"))
  parent <- processx::process$new("sh", c("-c", "sleep 300 & sleep 300 & wait"), cleanup_tree = TRUE)
  withr::defer(parent$kill_tree())
  deadline <- Sys.time() + 5
  repeat {
    kids <- shinyAssistantUI:::.owned_descendant_pids(parent$get_pid())
    if (length(kids) >= 2L || Sys.time() > deadline) break
    Sys.sleep(0.05)
  }
  expect_gte(length(kids), 2L)
  tree <- shinyAssistantUI:::.claude_process_tree(parent$get_pid())
  # The SDK kills only the CLI itself; its children would be orphaned.
  client <- new.env()
  client$disconnect <- function() { parent$kill(); invisible(NULL) }
  shinyAssistantUI:::.disconnect_claude_client_safely(client, tree = tree)
  Sys.sleep(0.3)
  alive <- vapply(kids, function(pid) shinyAssistantUI:::.aui_pid_alive(pid), TRUE)
  expect_false(any(alive))
})

test_that("a client without a known process disconnects as before", {
  client <- fake_client()
  expect_true(shinyAssistantUI:::.disconnect_claude_client_safely(client))
  expect_identical(client$disconnects, 1L)
})

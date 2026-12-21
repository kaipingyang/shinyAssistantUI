# 0.5.8.9048: idle reclaim keeps the conversation a live page shows, and names
# what it closed (R/cli-idle-viewing.R).

viewing_client <- function() {
  env <- new.env(); env$disconnects <- 0L
  env$disconnect <- function() { env$disconnects <- env$disconnects + 1L; invisible(NULL) }
  env
}

viewing_handler <- function(env = parent.frame()) {
  handler <- make_claude_handler(session_map_path = tempfile(fileext = ".rds"))
  withr::defer(attr(handler, "cleanup")(), envir = env)
  handler
}

test_that("the conversation a visible live page shows is kept; the others are closed", {
  withr::local_options(shinyAssistantUI.cli_idle_minutes = 30)
  handler <- viewing_handler()
  for (tid in c("viewed", "other")) {
    attr(handler, ".register_client")(tid, viewing_client())
    attr(handler, ".touch_client")(tid, Sys.time() - 45 * 60)
  }
  note <- attr(handler, "note_viewing")
  note("page-1", thread_id = "viewed")
  note("page-1", visibility = "visible")
  note("page-1", heartbeat = TRUE)
  expect_message(closed <- attr(handler, ".reap_idle_clients")(), "closed the idle Claude Code process")
  expect_identical(closed, "other")
  expect_true(attr(handler, ".has_client")("viewed"))
  later::run_now(0.2)
})

test_that("a page hidden for cli_idle_minutes no longer keeps its conversation", {
  withr::local_options(shinyAssistantUI.cli_idle_minutes = 30)
  handler <- viewing_handler()
  attr(handler, ".register_client")("viewed", viewing_client())
  attr(handler, ".touch_client")("viewed", Sys.time() - 45 * 60)
  note <- attr(handler, "note_viewing")
  now <- as.numeric(Sys.time())
  note("page-1", thread_id = "viewed", now = now - 40 * 60)
  note("page-1", visibility = "hidden", now = now - 31 * 60)
  note("page-1", heartbeat = TRUE, now = now - 10)
  expect_message(closed <- attr(handler, ".reap_idle_clients")(), "closed the idle")
  expect_identical(closed, "viewed")
  later::run_now(0.2)
})

test_that("a page hidden for less than cli_idle_minutes still keeps it", {
  withr::local_options(shinyAssistantUI.cli_idle_minutes = 30)
  handler <- viewing_handler()
  attr(handler, ".register_client")("viewed", viewing_client())
  attr(handler, ".touch_client")("viewed", Sys.time() - 45 * 60)
  note <- attr(handler, "note_viewing")
  now <- as.numeric(Sys.time())
  note("page-1", thread_id = "viewed", now = now - 40 * 60)
  note("page-1", visibility = "hidden", now = now - 5 * 60)
  note("page-1", heartbeat = TRUE, now = now - 5)
  expect_length(attr(handler, ".reap_idle_clients")(), 0L)
})

test_that("a page without a recent heartbeat, an ended page, or the option off keep nothing", {
  withr::local_options(shinyAssistantUI.cli_idle_minutes = 30)
  handler <- viewing_handler()
  note <- attr(handler, "note_viewing")
  reap_one <- function(setup) {
    attr(handler, ".register_client")("viewed", viewing_client())
    attr(handler, ".touch_client")("viewed", Sys.time() - 45 * 60)
    setup()
    out <- suppressMessages(attr(handler, ".reap_idle_clients")())
    later::run_now(0.2)
    out
  }
  now <- as.numeric(Sys.time())
  expect_identical(reap_one(function() note("p-old", thread_id = "viewed", now = now - 5 * 60)), "viewed")
  expect_identical(reap_one(function() {
    note("p-end", thread_id = "viewed"); note("p-end", ended = TRUE)
  }), "viewed")
  withr::local_options(shinyAssistantUI.cli_idle_keep_viewed = FALSE)
  expect_identical(reap_one(function() note("p-off", thread_id = "viewed")), "viewed")
})

test_that("the close line names folder, title, idle minutes and memory", {
  at <- as.POSIXct("2026-12-15 11:23:00", tz = "UTC")
  line <- shinyAssistantUI:::.claude_idle_close_line(
    "/data/x/MY_PROJECT", "Beta branch deploy and the long follow-up question", "46e28097-aaaa",
    31.2, rss_bytes = 180 * 1024^2, at = at)
  expect_identical(line, paste0(
    "[CLAUDE] ", format(at, "%H:%M"),
    " closed the idle Claude Code process for \"MY_PROJECT \u00b7 Beta branch deploy and the long follow-\u2026\"",
    " (31 min idle, 180 MB). The next message resumes it."))
  title <- sub('^.*\u00b7 (.*)" \\(.*$', "\\1", line)
  expect_identical(nchar(title), 40L)
  # no memory reading, no title: the session id's first 8 characters
  line <- shinyAssistantUI:::.claude_idle_close_line("/p/proj", NULL, "46e28097-0caa-44da", 30, NULL, at = at)
  expect_match(line, "for \"proj \u00b7 46e28097\" \\(30 min idle\\)\\. The next", fixed = FALSE)
  expect_false(grepl("MB", line))
  line <- shinyAssistantUI:::.claude_idle_close_line(NULL, "  short\ttitle ", "x", 30, NULL, at = at)
  expect_match(line, "for \"short title\" \\(30 min idle\\)")
})

test_that("the title comes from the in-memory session list", {
  dirs <- shinyAssistantUI:::.session_list_cache$claude_dirs
  key <- "test-dir\034"
  assign(key, list(`/x/abc-123.jsonl` = list(stamp = 1, info = list(summary = "Cached title"))), envir = dirs)
  withr::defer(rm(list = key, envir = dirs))
  expect_identical(shinyAssistantUI:::.claude_cached_session_title("abc-123"), "Cached title")
  expect_null(shinyAssistantUI:::.claude_cached_session_title("missing"))
})

test_that("cli_idle_close carries short keys in diagnostics and the lifecycle log", {
  row <- shinyAssistantUI:::.diagnostics_canonical_row("cli_idle_close", list(
    idleMinutes = 31, projectKey = shinyAssistantUI:::.claude_short_key("/p/proj"),
    sessionKey = shinyAssistantUI:::.claude_short_key("46e28097")))
  expect_false(is.null(row))
  key <- shinyAssistantUI:::.claude_short_key("/p/proj")
  expect_true(key >= 0 && key < 2^32 && key == floor(key))
  expect_identical(key, shinyAssistantUI:::.claude_short_key("/p/proj"))
  expect_null(shinyAssistantUI:::.claude_short_key(NULL))

  log <- tempfile(fileext = ".log")
  shinyAssistantUI:::.aui_stall_configure(log, on_stall = function(...) NULL, profile = FALSE)
  withr::defer(shinyAssistantUI:::.aui_stall_disable())
  withr::local_options(shinyAssistantUI.cli_idle_minutes = 30)
  handler <- viewing_handler()
  attr(handler, ".register_client")("t1", viewing_client())
  attr(handler, ".touch_client")("t1", Sys.time() - 31 * 60)
  suppressMessages(attr(handler, ".reap_idle_clients")())
  later::run_now(0.2)
  rows <- readLines(log)
  hit <- grep("event=cli_idle_close", rows, value = TRUE)
  expect_length(hit, 1L)
  expect_match(hit, "duration_ms=18[0-9]{5}")
  expect_false(grepl("t1", hit, fixed = TRUE))
})

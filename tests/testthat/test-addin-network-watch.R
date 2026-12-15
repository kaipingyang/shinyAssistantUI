# Plan 212 (0.5.7.9054): network evidence around a blank Viewer. The page sends a
# heartbeat (`<id>_page_ping`) the Job answers (`<id>:page-pong`); the page's last
# report goes into the page_session end row. Events the page saw while it could not
# send (offline, WebSocket closed, page left) are kept in the browser and reported
# later (diagnostics `network_event` / `heartbeat_summary`).

test_that("the heartbeat interval has a default, an option and an off switch", {
  expect_identical(shinyAssistantUI:::.network_heartbeat_secs(), 15)
  withr::local_options(shinyAssistantUI.network_heartbeat_secs = 5)
  expect_identical(shinyAssistantUI:::.network_heartbeat_secs(), 5)
  withr::local_options(shinyAssistantUI.network_heartbeat_secs = 0)
  expect_identical(shinyAssistantUI:::.network_heartbeat_secs(), 0)
  withr::local_options(shinyAssistantUI.network_heartbeat_secs = "x")
  expect_identical(shinyAssistantUI:::.network_heartbeat_secs(), 15)
  withr::local_options(shinyAssistantUI.network_heartbeat_secs = 1)
  expect_identical(shinyAssistantUI:::.network_heartbeat_secs(), 5)  # never faster than 5 s
})

test_that("a watch has a per-process key that is not the Job nonce", {
  w <- shinyAssistantUI:::.new_network_watch()
  expect_match(w$key, "^[0-9a-f]{16}$")
  expect_identical(w$heartbeat_secs, 15)
  expect_false(identical(w$key, shinyAssistantUI:::.new_network_watch()$key))
})

test_that("ping reports are cleaned: numbers only, bounded, unknown fields dropped", {
  clean <- shinyAssistantUI:::.network_ping_clean
  expect_null(clean(NULL))
  expect_null(clean(list(seq = "a")))
  out <- clean(list(seq = 4, rttP50Ms = 35.4, rttMaxMs = 220, offlineCount = 2,
                    offlineAgoMs = 1500, extra = "drop me"))
  expect_identical(names(out), c("seq", "rttP50Ms", "rttMaxMs", "offlineCount", "offlineAgoMs"))
  expect_equal(out$rttP50Ms, 35)
  # Negative, missing or absurd values become 0; offlineAgoMs is NA when the page saw none.
  out <- clean(list(seq = 1, rttP50Ms = -3, rttMaxMs = 1e15, offlineCount = NULL))
  expect_equal(out$rttP50Ms, 0)
  expect_equal(out$rttMaxMs, 0)
  expect_equal(out$offlineCount, 0)
  expect_true(is.na(out$offlineAgoMs))
})

test_that("the Job answers every ping and keeps the page's last report", {
  w <- shinyAssistantUI:::.new_network_watch(heartbeat_secs = 15)
  clock <- 100
  sent <- list()
  binding <- NULL
  shiny::testServer(function(input, output, session) {
    session$sendCustomMessage <- function(type, message) sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    binding <<- shinyAssistantUI:::.bind_network_watch(w, session, "chat_input", now = function() clock)
  }, {
    expect_identical(binding$addon, list(version = 1L, key = w$key, heartbeatSecs = 15))
    stats <- binding$stats()
    expect_identical(stats$pings, 0)
    session$setInputs(chat_input_page_ping = list(seq = 1, rttP50Ms = 30, rttMaxMs = 80,
                                                   offlineCount = 0))
    clock <<- 115
    session$setInputs(chat_input_page_ping = list(seq = 2, rttP50Ms = 40, rttMaxMs = 300,
                                                   offlineCount = 1, offlineAgoMs = 2000))
    clock <<- 121
    stats <- binding$stats()
    expect_identical(stats$pings, 2)
    expect_equal(stats$pingAgoMs, 6000)
    expect_equal(stats$rttP50Ms, 40)
    expect_equal(stats$rttMaxMs, 300)
    expect_equal(stats$offlineCount, 1)
    # 2 s before the last ping, which was 6 s ago.
    expect_equal(stats$offlineAgoMs, 8000)
  })
  pongs <- Filter(function(m) identical(m$type, "chat_input:page-pong"), sent)
  expect_identical(vapply(pongs, function(m) m$message$seq, numeric(1)), c(1, 2))
})

test_that("page_session rows carry the network summary (zeros when nothing was heard)", {
  rows <- list()
  now <- 1000
  r <- shinyAssistantUI:::.new_viewer_restore(
    reopen = function(...) NULL, notify = function(...) NULL,
    emit = function(event, metrics) rows[[length(rows) + 1L]] <<- metrics,
    schedule = function(cb, delay) function() NULL, grace = 6, now = function() now
  )
  r$session_started()
  now <- 1030
  r$session_ended(NULL, NULL, list(pings = 2, pingAgoMs = 9000, rttP50Ms = 40, rttMaxMs = 300,
                                   offlineCount = 1, offlineAgoMs = 12000))
  start <- rows[[1L]]
  end <- rows[[2L]]
  expect_identical(start$pings, 0)
  expect_identical(start$offlineAgoMs, 0)
  expect_identical(end$pings, 2)
  expect_identical(end$pingAgoMs, 9000)
  expect_identical(end$rttMaxMs, 300)
  expect_identical(end$offlineAgoMs, 12000)
  for (row in rows) expect_false(is.null(shinyAssistantUI:::.diagnostics_canonical_row("page_session", row)))
  # No offline seen: offlineAgoMs is 0 and offlineCount 0.
  rows <- list()
  r$session_started()
  r$session_ended(NULL, NULL, list(pings = 1, pingAgoMs = 1000, rttP50Ms = 20, rttMaxMs = 20,
                                   offlineCount = 0, offlineAgoMs = NA))
  expect_identical(rows[[2L]]$offlineAgoMs, 0)
})

test_that("the viewer restore binding passes the network summary to the session end", {
  w <- shinyAssistantUI:::.new_network_watch(heartbeat_secs = 15)
  seen <- NULL
  restore <- list(
    session_started = function() NULL,
    session_ended = function(reason, page_state = NULL, network = NULL) seen <<- network,
    note_view = function(view) NULL
  )
  shiny::testServer(function(input, output, session) {
    net <- shinyAssistantUI:::.bind_network_watch(w, session, "chat_input")
    shinyAssistantUI:::.bind_viewer_restore(restore, session, "chat_input", network = net$stats)
  }, {
    session$setInputs(chat_input_page_ping = list(seq = 1, rttP50Ms = 25, rttMaxMs = 25, offlineCount = 0))
  })
  expect_identical(seen$pings, 1)
  expect_equal(seen$rttP50Ms, 25)
})

test_that("network events and heartbeat summaries pass the diagnostics schema", {
  row <- shinyAssistantUI:::.diagnostics_canonical_row
  for (kind in c("offline", "online", "ws_closed", "ws_open", "page_left")) {
    expect_false(is.null(row("network_event", list(kind = kind, closeCode = 1006, downMs = 0,
                                                    delayMs = 2500, replay = "previous_page"))))
  }
  expect_null(row("network_event", list(kind = "lost", closeCode = 0, downMs = 0, delayMs = 0, replay = "live")))
  expect_false(is.null(row("heartbeat_summary", list(pings = 4, rttP50Ms = 30, rttMaxMs = 90,
                                                      lastOkAgoMs = 14000, offlineCount = 1,
                                                      delayMs = 8000, replay = "previous_page"))))
})

test_that("the network report lists events around the last page departure", {
  dir <- withr::local_tempdir()
  enc <- function(event, ts, metrics) shinyAssistantUI:::.diagnostics_canonical_encode(
    shinyAssistantUI:::.diagnostics_canonical_row(event, metrics, now = function() ts))
  base <- list(openSessions = 0, durationMs = 1000, unload = "none", visibility = "hidden", idleMs = 0,
               pings = 3, pingAgoMs = 14000, rttP50Ms = 40, rttMaxMs = 900, offlineCount = 1,
               offlineAgoMs = 3000)
  lines <- c(
    enc("page_session", 1000, c(list(phase = "start"), base)),
    enc("network_event", 1100, list(kind = "offline", closeCode = 0, downMs = 0, delayMs = 0, replay = "live")),
    # Seen by the old page at 1995 and reported by the next page at 2010.
    enc("network_event", 2010, list(kind = "offline", closeCode = 0, downMs = 0, delayMs = 15000, replay = "previous_page")),
    enc("network_event", 2010, list(kind = "page_left", closeCode = 0, downMs = 0, delayMs = 12000, replay = "previous_page")),
    enc("page_session", 2000, c(list(phase = "end"), base)),
    enc("page_session", 2007, c(list(phase = "restore"), base)),
    enc("heartbeat_summary", 2010, list(pings = 3, rttP50Ms = 40, rttMaxMs = 900, lastOkAgoMs = 14000,
                                        offlineCount = 1, delayMs = 12000, replay = "previous_page"))
  )
  writeLines(sub("\n$", "", lines), file.path(dir, "diag-v1-1-aaaa.jsonl"))
  report <- shinyAssistantUI:::.addin_network_report(dir = dir, window = 60)
  expect_s3_class(report, "data.frame")
  expect_identical(attr(report, "left_at"), 2000)
  # The live offline at 1100 is far outside the window; the replayed ones are placed
  # at their real time (ts - delayMs).
  expect_false(any(report$at == 1100))
  expect_true(all(c("offline", "page_left") %in% report$kind))
  expect_equal(report$at[report$kind == "offline"], 1995)
  expect_equal(report$at[report$kind == "page_left"], 1998)
  expect_equal(report$offset_s[report$kind == "page_left"], -2)
  expect_true("heartbeat_summary" %in% report$event)
  empty <- shinyAssistantUI:::.addin_network_report(dir = withr::local_tempdir())
  expect_identical(nrow(empty), 0L)
})

# 0.5.8.9039: the browser-storage key is fixed per addin mode and user (a hash; the
# user name never reaches the page), so a new page of a new Job can report what
# the previous Job's page left. Each page still has its own random id.
test_that("the network-watch key is stable per mode and user", {
  key <- shinyAssistantUI:::.network_watch_key
  a <- key("claude-chat", user = "alice")
  expect_match(a, "^[0-9a-f]{16}$")
  expect_identical(key("claude-chat", user = "alice"), a)
  expect_false(identical(key("claude-workspace", user = "alice"), a))
  expect_false(identical(key("claude-chat", user = "bob"), a))
  expect_false(grepl("alice", a, fixed = TRUE))
  watch <- shinyAssistantUI:::.new_network_watch(mode = "claude-chat")
  expect_identical(watch$key, key("claude-chat"))
  expect_identical(shinyAssistantUI:::.new_network_watch(mode = "claude-chat")$key, watch$key)
})

# Plan 211 (0.5.7.9053): the Viewer restore comes back faster (6 s grace since 9054, 10 s in 9053; 1 s
# main-session checks) and reopens the conversation the page was showing.

new_thread_harness <- function(grace = 10) {
  make <- getFromNamespace(".new_viewer_restore", "shinyAssistantUI")
  h <- new.env(parent = emptyenv())
  h$reopened <- 0L
  h$timers <- list()
  h$clock <- 1000
  h$restore <- make(
    reopen = function() h$reopened <- h$reopened + 1L,
    notify = function(text) NULL,
    schedule = function(callback, delay) {
      id <- length(h$timers) + 1L
      h$timers[[id]] <- list(callback = callback, delay = delay, cancelled = FALSE)
      function() h$timers[[id]]$cancelled <- TRUE
    },
    grace = grace,
    now = function() h$clock
  )
  h$fire <- function() {
    for (id in seq_along(h$timers)) {
      timer <- h$timers[[id]]
      if (!timer$cancelled && is.function(timer$callback)) {
        h$timers[[id]]$callback <- NULL
        timer$callback()
      }
    }
  }
  h
}

test_that("the grace period and the watcher interval are shorter by default", {
  expect_identical(formals(shinyAssistantUI:::.new_viewer_restore)$grace, 4)
  expect_identical(formals(shinyAssistantUI:::.watch_viewer_restore)$interval, 1)
  expect_identical(formals(shinyAssistantUI:::.watch_viewer_restore)$alive_every, 20)
  expect_identical(shinyAssistantUI:::.viewer_restore_grace_secs(), 4)
  withr::local_options(shinyAssistantUI.viewer_restore_grace_secs = 3)
  expect_identical(shinyAssistantUI:::.viewer_restore_grace_secs(), 3)
  withr::local_options(shinyAssistantUI.viewer_restore_grace_secs = -1)
  expect_identical(shinyAssistantUI:::.viewer_restore_grace_secs(), 4)
})

test_that("the page brought back by the restore reopens the last conversation", {
  h <- new_thread_harness()
  expect_null(h$restore$session_started())
  h$restore$note_view(list(threadId = "sess-1", project = "/p/a", draft = "half a question"))
  h$restore$session_ended()
  h$fire()
  expect_identical(h$reopened, 1L)
  target <- h$restore$session_started()
  # 0.5.8.9045: `at` = when the page reported the view (the page picks the newer
  # of this and its own save before a reload).
  expect_true(is.numeric(target$at))
  target$at <- NULL
  expect_identical(target, list(threadId = "sess-1", project = "/p/a", draft = "half a question"))
  # Only the first page after the restore gets it.
  h$restore$session_ended()
  expect_null(h$restore$session_started())
})

test_that("a page that comes back by itself within the grace period gets no target", {
  h <- new_thread_harness()
  h$restore$session_started()
  h$restore$note_view(list(threadId = "sess-1"))
  h$restore$session_ended()
  expect_null(h$restore$session_started())       # RStudio restored the Viewer itself
})

test_that("no target without a reported view, after Quit, or long after the restore", {
  h <- new_thread_harness()
  h$restore$session_started()
  h$restore$session_ended()
  h$fire()
  expect_null(h$restore$session_started())       # the page never said where it was

  h2 <- new_thread_harness()
  h2$restore$session_started()
  h2$restore$note_view(list(threadId = "sess-2"))
  h2$restore$session_ended()
  h2$fire()
  h2$clock <- h2$clock + 31 * 60                  # nobody came back for half an hour
  expect_null(h2$restore$session_started())

  h3 <- new_thread_harness()
  h3$restore$session_started()
  h3$restore$note_view(list(threadId = "sess-3"))
  h3$restore$disable()
  h3$restore$session_ended()
  h3$fire()
  expect_null(h3$restore$session_started())
})

test_that("the latest view wins and an empty thread clears it", {
  h <- new_thread_harness()
  h$restore$session_started()
  h$restore$note_view(list(threadId = "sess-1"))
  h$restore$note_view(list(threadId = "sess-2", project = "/p/b"))
  h$restore$session_ended()
  h$fire()
  expect_identical(h$restore$session_started()$threadId, "sess-2")
  h$restore$note_view(list(threadId = ""))
  h$restore$session_ended()
  h$fire()
  expect_null(h$restore$session_started())
})

test_that("page views are cleaned before they are kept", {
  clean <- shinyAssistantUI:::.viewer_restore_clean_view
  expect_null(clean(NULL))
  expect_null(clean(list(threadId = 5)))
  expect_null(clean(list(threadId = strrep("x", 300))))
  view <- clean(list(threadId = "t_1_a", project = 3, draft = strrep("y", 60000), extra = "z"))
  expect_identical(view$threadId, "t_1_a")
  expect_null(view$project)
  expect_identical(nchar(view$draft), 50000L)
  expect_false("extra" %in% names(view))
  expect_identical(clean(list(threadId = "s", draft = ""))$draft, NULL)
})

test_that("the bound page reports its view and receives the restore target", {
  make <- getFromNamespace(".new_viewer_restore", "shinyAssistantUI")
  bind <- getFromNamespace(".bind_viewer_restore", "shinyAssistantUI")
  timers <- list()
  restore <- make(reopen = function() NULL, notify = function(text) NULL,
                  schedule = function(callback, delay) { timers[[length(timers) + 1L]] <<- callback; function() NULL })
  config <- NULL
  shiny::testServer(function(input, output, session) {
    config <<- bind(restore, session, "chat_input")
  }, {
    session$setInputs(chat_input_page_view = list(threadId = "sess-9", project = "/p/c", draft = "hi"))
  })
  expect_identical(config, list(version = 1L))
  for (cb in timers) cb()
  shiny::testServer(function(input, output, session) {
    config <<- bind(restore, session, "chat_input")
  }, {})
  # 0.5.8.9045: the target's `at` and the Job's `now` (epoch seconds) let the page
  # compare the target with its own save on its own clock.
  expect_true(is.numeric(config$restore$at) && is.numeric(config$now) && config$now >= config$restore$at)
  config$restore$at <- NULL
  config$now <- NULL
  expect_identical(config, list(version = 1L, restore = list(threadId = "sess-9", project = "/p/c", draft = "hi")))
})

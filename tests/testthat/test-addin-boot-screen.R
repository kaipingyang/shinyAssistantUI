# LOCAL-010 (0.5.7.9055): the addin page paints a boot screen before the bundle runs.
# Only the addin page defers the bundle; the public assistantUIOutput() dependency is
# unchanged (apps that insert the widget with renderUI keep the old loading order).

render_page <- function(ui) {
  rendered <- htmltools::renderTags(ui)
  deps <- htmltools::resolveDependencies(rendered$dependencies)
  # suppressDependencies("bootstrap") leaves a placeholder without a source.
  deps <- Filter(function(d) !identical(d$version, "9999"), deps)
  list(html = rendered$html, deps = htmltools::renderDependencies(deps, srcType = "file"))
}

test_that("the boot screen has the phase text, a spinner, a hidden hint and a stall timer", {
  boot <- as.character(.addin_boot_screen("starting"))
  expect_match(boot, 'id="aui-boot"', fixed = TRUE)
  expect_match(boot, 'data-phase="starting"', fixed = TRUE)
  expect_match(boot, "Starting…", fixed = TRUE)
  expect_match(boot, "aui-boot-spinner", fixed = TRUE)
  expect_match(boot, 'data-slot="aui_boot_hint" hidden', fixed = TRUE)
  expect_match(boot, "__auiBootTimer", fixed = TRUE)          # 30 s fallback without the bundle
  expect_match(boot, "30000", fixed = TRUE)
  restoring <- as.character(.addin_boot_screen("restoring"))
  expect_match(restoring, 'data-phase="restoring"', fixed = TRUE)
  expect_match(restoring, "Restoring your conversation…", fixed = TRUE)
  expect_error(.addin_boot_screen("other"))
})

test_that("the addin page puts the boot screen first in the body and defers the bundle", {
  page <- render_page(.claude_chat_ui("starting"))
  body <- sub(".*<body[^>]*>", "", page$html)
  expect_true(startsWith(trimws(body), '<div id="aui-boot"'))
  expect_lt(regexpr('id="aui-boot"', body), regexpr("assistantUI-output", body))
  expect_match(page$deps, '<script src="[^"]*shinyAssistantUI.js" defer', perl = TRUE)
})

test_that("the public output keeps the bundle synchronous", {
  page <- render_page(assistantUIOutput("chat"))
  expect_match(page$deps, "shinyAssistantUI.js", fixed = TRUE)
  expect_false(grepl("shinyAssistantUI.js\"[^>]*defer", page$deps))
  expect_false(grepl("aui-boot", page$html, fixed = TRUE))
})

test_that("the page UI asks the Viewer restore whether this page is a restore", {
  pending <- FALSE
  ui <- .addin_page_ui(list(restore_pending = function() pending))
  expect_true(is.function(ui))
  expect_match(as.character(htmltools::renderTags(ui(list()))$html), 'data-phase="starting"', fixed = TRUE)
  pending <- TRUE
  expect_match(as.character(htmltools::renderTags(ui(list()))$html), 'data-phase="restoring"', fixed = TRUE)
  plain <- .addin_page_ui(NULL)
  expect_match(as.character(htmltools::renderTags(plain(list()))$html), 'data-phase="starting"', fixed = TRUE)
})

test_that("restore_pending is TRUE from the restore request until the next page starts", {
  timers <- list()
  clock <- 1000
  restore <- .new_viewer_restore(
    reopen = function(left_at) invisible(TRUE), notify = function(...) NULL,
    schedule = function(callback, delay) { timers[[length(timers) + 1L]] <<- callback; function() NULL },
    grace = 6, now = function() clock
  )
  expect_false(restore$restore_pending())
  restore$session_started()
  restore$note_view(list(threadId = "t1"))
  restore$session_ended()
  expect_false(restore$restore_pending())     # still inside the grace period
  timers[[1]]()
  expect_true(restore$restore_pending())
  clock <- clock + 60
  restore$session_started()
  expect_false(restore$restore_pending())
})

new_test_approval_registry <- function(finalized = function() FALSE,
                                       adopt = NULL, keep = FALSE) {
  session <- shiny::MockShinySession$new()
  shiny::withReactiveDomain(session, .new_approval_registry(
    session, "chat",
    handler_adopt_pending_approval = adopt,
    keep_runs_on_disconnect = keep,
    is_finalized = finalized
  ))
}

settled_value <- function(promise) {
  value <- NULL
  promises::then(promise, function(v) value <<- v)
  deadline <- Sys.time() + 2
  while (is.null(value) && Sys.time() < deadline) later::run_now(0.02)
  value
}

test_that(".new_approval_registry resolves a waiting approval by toolCallId", {
  approvals <- new_test_approval_registry()
  pending <- approvals$make_wait("t1", "run-1")("call-1")
  expect_true(exists("call-1", envir = approvals$resolvers_env))

  approvals$resolve(list(toolCallId = "call-1", approved = TRUE))
  expect_false(exists("call-1", envir = approvals$resolvers_env))
  expect_true(settled_value(pending)$approved)
  # A second answer for the same call is ignored.
  expect_null(approvals$resolve(list(toolCallId = "call-1", approved = FALSE)))
})

test_that("cancel_pending only refuses the matching thread and run", {
  approvals <- new_test_approval_registry()
  a <- approvals$make_wait("t1", "run-1")("call-a")
  b <- approvals$make_wait("t2", "run-2")("call-b")
  c2 <- approvals$make_wait("t1", "run-3")("call-c")

  approvals$cancel_pending("t1", "run-1")
  expect_false(settled_value(a)$approved)
  expect_setequal(ls(approvals$resolvers_env), c("call-b", "call-c"))

  approvals$cancel_pending("t1")
  expect_false(settled_value(c2)$approved)
  expect_identical(ls(approvals$resolvers_env), "call-b")

  approvals$cancel_pending()
  expect_false(settled_value(b)$approved)
  expect_length(ls(approvals$resolvers_env), 0L)
})

test_that("closed threads refuse late approvals until reopened", {
  approvals <- new_test_approval_registry()
  approvals$close_thread("t1")
  expect_true(approvals$is_closed("t1"))
  late <- approvals$make_wait("t1", NULL)("call-late")
  expect_true(isTRUE(settled_value(late)$expired))
  expect_length(ls(approvals$resolvers_env), 0L)

  approvals$reopen_thread("t1")
  expect_false(approvals$is_closed("t1"))
  approvals$reopen_thread("t1")
  approvals$make_wait("t1", NULL)("call-new")
  expect_identical(ls(approvals$resolvers_env), "call-new")
})

test_that("after the page is gone kept runs hand approvals to the handler", {
  finalized <- TRUE
  adopted <- character()
  approvals <- new_test_approval_registry(
    finalized = function() finalized,
    adopt = function(thread_id, tool_call_id, resolve) {
      adopted <<- c(adopted, paste0(thread_id, "/", tool_call_id))
      TRUE
    },
    keep = TRUE
  )
  approvals$make_wait("t1", "run-1")("call-1")
  expect_identical(adopted, "t1/call-1")
  expect_length(ls(approvals$resolvers_env), 0L)

  refused <- new_test_approval_registry(finalized = function() TRUE)
  p <- refused$make_wait("t1", "run-1")("call-2")
  expect_true(isTRUE(settled_value(p)$expired))
})

test_that("the cancel attribute releases only its own resolver", {
  approvals <- new_test_approval_registry()
  pending <- approvals$make_wait("t1", "run-1")("call-1")
  expect_true(attr(pending, "cancel")())
  expect_true(isTRUE(settled_value(pending)$expired))
  expect_false(attr(pending, "cancel")())
})

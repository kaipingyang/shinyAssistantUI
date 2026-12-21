# Contract (Plan 214): desktop notifications read only what every backend already
# sends: an approval card with requiresApproval and a tool name, a non-empty error
# message, and exactly one terminal per turn. Backends: helper-contract-backends.R.

contract_each_backend("an approval card names its tool before the approval wait", function(name, h) {
  turn <- h$start("approval", "thread-notify-approval")
  expect_true(h$wait(function() length(h$pending_for("thread-notify-approval")) == 1L))
  id <- h$pending_for("thread-notify-approval")
  card <- turn$cards[[id]]
  expect_true(isTRUE(card$annotations$requiresApproval))
  expect_true(is.character(card$name) && length(card$name) == 1L && nzchar(card$name))
  h$decide(id, FALSE)
  expect_true(h$wait(function() turn$settled))
})

contract_each_backend("an error turn reports a non-empty message for the notification body", function(name, h) {
  turn <- h$start("error", "thread-notify-error")
  expect_true(h$wait(function() turn$settled))
  expect_length(turn$errors, 1L)
  expect_true(nzchar(trimws(strsplit(turn$errors[[1L]], "\n", fixed = TRUE)[[1L]][[1L]])))
})

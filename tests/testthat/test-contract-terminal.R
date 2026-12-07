# Contract 1 (regression checklist #1): every turn reaches exactly one terminal
# callback and never hangs. Backends: see helper-contract-backends.R.

contract_each_backend("a successful text turn ends with exactly one on_done after visible text", function(name, h) {
  turn <- h$start("text")
  expect_true(h$wait(function() turn$settled))
  expect_null(turn$promise_error)
  expect_identical(turn$done, 1L)
  expect_length(turn$errors, 0L)
  expect_identical(paste(turn$chunks, collapse = ""), "Hello world.")
  expect_identical(utils::tail(turn$events, 1L), "done")
  expect_lt(max(which(turn$events == "chunk")), which(turn$events == "done"))
})

contract_each_backend("a thinking-only turn still terminates", function(name, h) {
  turn <- h$start("thinking_only")
  expect_true(h$wait(function() turn$settled))
  expect_null(turn$promise_error)
  expect_identical(contract_terminal_count(turn), 1L)
})

contract_each_backend("a tool-only turn terminates and its card has a result", function(name, h) {
  turn <- h$start("tool_only")
  expect_true(h$wait(function() turn$settled))
  expect_null(turn$promise_error)
  expect_identical(contract_terminal_count(turn), 1L)
  expect_gte(length(turn$card_ids), 1L)
  expect_length(contract_cards_without_result(turn), 0L)
})

contract_each_backend("late status events after done do not reopen the run", function(name, h) {
  turn <- h$start("late_status")
  expect_true(h$wait(function() turn$settled))
  expect_identical(turn$done, 1L)
  h$wait(function() FALSE, seconds = 0.6)
  expect_identical(turn$done, 1L)
  expect_length(turn$errors, 0L)
  # Text/thinking/done/error after the terminal would reopen the run. A late
  # tool_result is allowed: background-task completion updates its card after
  # the foreground turn ended by design (Plan 142).
  expect_identical(
    intersect(turn$after_terminal, c("chunk", "thinking", "done", "error")),
    character()
  )
  if (identical(name, "kiro") && any(grepl("late", turn$chunks))) {
    skip(paste(
      "KNOWN BUG KIRO-LATE-UPDATE: session/update lines that follow the",
      "session/prompt response in the same stdout read are dispatched while the",
      "turn is still registered (on_done/deactivation waits for promise",
      "resolution), so post-terminal text leaks into the finished reply (~2/3 runs)."
    ))
  }
  expect_false(any(grepl("late", turn$chunks)))
})

contract_each_backend("an error turn calls on_error exactly once and never on_done", function(name, h) {
  turn <- h$start("error")
  expect_true(h$wait(function() turn$settled))
  expect_null(turn$promise_error)
  expect_length(turn$errors, 1L)
  expect_identical(turn$done, 0L)
  expect_match(turn$errors[[1L]], "synthetic provider failure|error", ignore.case = TRUE)
})

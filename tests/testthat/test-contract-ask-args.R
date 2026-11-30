# Contract 3 (regression checklist #10): tool-call args delivered to the UI are
# complete and never overwritten by a later, partial permission snapshot.
# Backends: see helper-contract-backends.R.

contract_card_args_after_approval <- function(h, scenario, thread) {
  turn <- h$start(scenario, thread)
  expect_true(h$wait(function() length(h$pending_for(thread)) == 1L))
  id <- h$pending_for(thread)
  args <- turn$cards[[id]]$args
  h$decide(id, TRUE)
  expect_true(h$wait(function() turn$settled))
  args
}

contract_each_backend("a partial permission snapshot does not overwrite complete streamed args", function(name, h) {
  args <- contract_card_args_after_approval(h, "approval_args", "thread-args")
  expect_equal(args[names(contract_full_input())], contract_full_input())
})

contract_each_backend("args first known from the permission request reach the card", function(name, h) {
  args <- contract_card_args_after_approval(h, "approval_args_late", "thread-args-late")
  if (identical(name, "kiro") && !length(args)) {
    skip(paste(
      "KNOWN BUG KIRO-PERM-ARGS: make_kiro_handler() shows a tool card once per id;",
      "when the ACP tool_call notification has no rawInput, the full rawInput in",
      "the later session/request_permission is dropped and the approval card has",
      "empty args."
    ))
  }
  expect_equal(args[names(contract_full_input())], contract_full_input())
})

contract_each_backend("AskUserQuestion keeps streamed questions when the permission input is empty", function(name, h) {
  if (!isTRUE(h$caps$ask_user_question)) {
    skip(sprintf("backend '%s' has no AskUserQuestion tool", name))
  }
  args <- contract_card_args_after_approval(h, "ask_user_question", "thread-ask")
  expect_equal(args$questions, contract_full_input()$questions)
})

contract_each_backend("AskUserForm args streamed in fragments arrive complete", function(name, h) {
  if (!isTRUE(h$caps$ask_user_form)) {
    skip(sprintf("backend '%s' has no AskUserForm yet (mcpServers injection is spec task 2.1)", name))
  }
  turn <- h$start("ask_user_form", "thread-form")
  expect_true(h$wait(function() turn$settled))
  expect_identical(turn$done, 1L)
  forms <- Filter(function(card) identical(card$name, "mcp__ui__AskUserForm"), turn$cards)
  expect_length(forms, 1L)
  expect_equal(forms[[1L]]$args[names(contract_full_input())], contract_full_input())
})

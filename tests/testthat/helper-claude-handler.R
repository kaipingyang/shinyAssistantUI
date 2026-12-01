# A Claude handler owns a connection coordinator whose idle reader keeps a
# `later` timer alive until the handler's cleanup runs (by design: production
# calls it from session$onSessionEnded). Tests that build a handler and never
# clean it up leak that timer into the global loop; in a single-process suite
# run a later shiny::testServer() then spins forever in `session$getOutput()`
# (shiny waits for an empty later loop). OPT-023.
#
# Use instead of make_claude_handler() in tests: cleanup is deferred to the
# caller's frame, so it runs before that frame's local_mocked_bindings revert.
local_claude_handler <- function(..., .local_envir = parent.frame()) {
  handler <- make_claude_handler(...)
  cleanup <- attr(handler, "cleanup")
  if (is.function(cleanup)) withr::defer(cleanup(), envir = .local_envir)
  handler
}

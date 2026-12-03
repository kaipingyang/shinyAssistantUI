# Fixture for verify_approval_visibility.R (Plan 190): approval buttons must be
# and stay visible while streaming, while the card grows after it appears, and
# when other cards are appended after it; a reader who scrolled up is not moved.
library(shiny)
library(shinyAssistantUI)
library(coro)

pause <- function(seconds) promises::promise(function(resolve, reject) {
  later::later(function() resolve(NULL), seconds)
})

big_file <- paste(sprintf("line %04d: some generated content for a large Write call", 1:3000),
                  collapse = "\n")

edit_old <- paste(sprintf("old line %02d", 1:40), collapse = "\n")
edit_new <- paste(sprintf("new line %02d with a change", 1:40), collapse = "\n")

turn_no <- 0L

handler <- coro::async(function(message, on_chunk, on_done, on_tool_call, on_tool_result,
                                wait_for_approval, on_tool_call_start, on_tool_call_delta, ...) {
  scenario <- trimws(message)
  # Long streamed text first, in small pieces (the follow lags behind growth).
  for (i in 1:60) {
    on_chunk(paste0("[", scenario, "] streamed line ", i, " with some padding text to wrap.\n"))
    if (i %% 3 == 0) await(pause(0.01))
  }
  turn_no <<- turn_no + 1L
  # Unique per turn: a reused tool-call id is the already-settled card of an earlier turn.
  tag <- paste0(scenario, "-t", turn_no)
  id <- paste0(tag, "-approval")
  if (scenario %in% c("s5", "s6")) {
    # Real Claude order: the card streams in (no approval yet), the CLI then asks
    # for permission and the same card is republished with requiresApproval.
    args <- list(file_path = "R/edit.R", old_string = edit_old, new_string = edit_new)
    json <- as.character(jsonlite::toJSON(args, auto_unbox = TRUE))
    on_tool_call_start(id, "Edit")
    for (piece in substring(json, seq(1, nchar(json), 80), pmin(seq(80, nchar(json) + 79, 80), nchar(json)))) {
      on_tool_call_delta(id, piece)
      await(pause(0.01))
    }
    on_tool_call(id, "Edit", args, annotations = list())
    await(pause(0.6))
    on_tool_call(id, "Edit", args, annotations = list(requiresApproval = TRUE))
  } else if (identical(scenario, "s2")) {
    on_tool_call(id, "Write", list(file_path = "R/big.R", content = big_file),
                 annotations = list(requiresApproval = TRUE))
  } else if (identical(scenario, "s3")) {
    on_tool_call(paste0(tag, "-agent"), "Agent", list(description = "parallel agent"),
                 annotations = list())
    on_tool_call(id, "Bash", list(command = "echo approve me"),
                 annotations = list(requiresApproval = TRUE, parentToolCallId = paste0(tag, "-agent")))
    # A sibling sub-agent keeps adding running tool cards after the approval card.
    for (k in 1:6) {
      await(pause(0.3))
      on_tool_call(paste0(tag, "-sibling-", k), "Read", list(file_path = paste0("R/file", k, ".R")),
                   annotations = list(parentToolCallId = paste0(tag, "-agent")))
    }
  } else {
    on_tool_call(id, "Bash", list(command = paste("echo", scenario)),
                 annotations = list(requiresApproval = TRUE))
  }
  decision <- await(wait_for_approval(id))
  on_tool_result(id, if (isTRUE(decision$approved)) "ok" else "denied")
  if (identical(scenario, "s3")) {
    for (k in 1:6) on_tool_result(paste0(tag, "-sibling-", k), "read")
    on_tool_result(paste0(tag, "-agent"), "done")
  }
  on_chunk(paste0("\n[", scenario, "] finished.\n"))
  on_done()
})

ui <- assistantUIPage(div(style = "height:100vh", assistantUIOutput("chat", height = "520px")))
server <- function(input, output, session) assistantUIServer("chat", handler = handler)
shinyApp(ui, server)

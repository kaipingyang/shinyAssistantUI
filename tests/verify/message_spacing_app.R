suppressPackageStartupMessages({
  library(shiny)
  library(shinyAssistantUI)
  library(coro)
})

# Deterministic local fixture for verify_message_spacing.R (Plan 172). No AI provider.
# "turn one": text -> tool -> tool -> approval tool -> tool -> text.
# "turn two": a tool-only turn.  "stream": slow text stream for the follow-mode check.
density <- Sys.getenv("AUI_SPACING_DENSITY", "comfortable")

intro <- paste(
  "INTRO_TEXT The study's `adsl.xpt` already exists, so ADPC can read it.",
  paste(rep("Background paragraph that makes the first answer tall enough to scroll.", 12L),
        collapse = "\n\n"),
  sep = "\n\n"
)

delay <- function(seconds) {
  promises::promise(function(resolve, reject) later::later(function() resolve(NULL), seconds))
}

handler <- coro::async(function(message, on_chunk, on_done, on_tool_call, on_tool_result,
                                wait_for_approval, ...) {
  text <- paste(unlist(message), collapse = " ")
  if (grepl("turn one", text, fixed = TRUE)) {
    on_chunk(intro)
    on_tool_call("t1", "Bash", list(command = "cd /tmp && Rscript run.R"))
    on_tool_result("t1", "ok")
    on_tool_call("t2", "Bash", list(command = "ls -la /tmp"))
    on_tool_result("t2", "listing")
    on_tool_call("t3", "Bash", list(command = "bash run_adpc.sh"),
                 annotations = list(requiresApproval = TRUE))
    await(wait_for_approval("t3"))
    on_tool_result("t3", "done")
    on_tool_call("t4", "Bash", list(command = "wc -l adpc.csv"))
    on_tool_result("t4", "42 adpc.csv")
    on_chunk("FINAL_TEXT Finished running ADPC.")
  } else if (grepl("turn two", text, fixed = TRUE)) {
    on_tool_call("t5", "Bash", list(command = "echo second"))
    on_tool_result("t5", "second")
  } else {
    for (i in seq_len(40L)) {
      on_chunk(sprintf("STREAM_%02d streamed paragraph for the follow check.\n\n", i))
      await(delay(0.08))
    }
  }
  on_done()
})

tool_part <- function(id, command, result, artifact = NULL) {
  args <- list(command = command)
  part <- list(type = "tool-call", toolCallId = id, toolName = "Bash", args = args,
               argsText = as.character(jsonlite::toJSON(args, auto_unbox = TRUE)),
               result = result, isError = FALSE)
  if (!is.null(artifact)) part$artifact <- artifact
  part
}
text_message <- function(id, role, text) {
  message <- list(id = id, role = role, content = list(list(type = "text", text = text)))
  # The runtime rejects `status` on user messages.
  if (identical(role, "assistant")) message$status <- list(type = "complete", reason = "stop")
  message
}
tool_message <- function(id, part) {
  list(id = id, role = "assistant", content = list(part),
       status = list(type = "complete", reason = "stop"))
}
history <- list(
  text_message("h-u1", "user", "turn one"),
  text_message("h-a1", "assistant", intro),
  tool_message("h-t1", tool_part("ht1", "cd /tmp && Rscript run.R", "ok")),
  tool_message("h-t2", tool_part("ht2", "ls -la /tmp", "listing")),
  tool_message("h-t3", tool_part("ht3", "bash run_adpc.sh", "done",
                                 list(isError = FALSE, approvalResult = "approved"))),
  tool_message("h-t4", tool_part("ht4", "wc -l adpc.csv", "42 adpc.csv")),
  text_message("h-a2", "assistant", "FINAL_TEXT Finished running ADPC."),
  text_message("h-u2", "user", "turn two"),
  tool_message("h-t5", tool_part("ht5", "echo second", "second"))
)

ui <- bslib::page_fluid(
  tags$style("html,body,.container-fluid{margin:0;padding:0}"),
  assistantUIOutput("chat", height = "100vh")
)

server <- function(input, output, session) {
  controls <- assistantUIServer(
    "chat", handler = handler, composer_density = density,
    show_thread_list = TRUE, persistence = "client",
    on_session_load = function(session_id, thread_id, send_thread, cursor = NULL,
                               limit = 50L, ...) {
      send_thread(history, cursor = NULL, has_more = FALSE)
      invisible(NULL)
    }
  )
  session$onFlushed(function() {
    controls$send_sessions(list(sessions = list(
      list(id = "spacing-history", title = "Spacing History",
           createdAt = "2026-11-30T00:00:00Z")
    )))
  }, once = TRUE)
}

shinyApp(ui, server)

# Fixture for verify_background_activity.R (Plan 191): background agents, their
# own shells and main-process shells reported over several turns, the CLI
# background snapshot, and a stopped agent continued by SendMessage.
library(shiny)
library(shinyAssistantUI)

handler <- function(message, on_chunk, on_done, on_task, ...) {
  step <- trimws(message)
  if (identical(step, "launch")) {
    on_task("agent-a", "started", description = "Prototype A: lazy data in teal",
            tool_name = "local_agent", task_type = "local_agent", subagent_type = "general-purpose",
            tool_use_id = "toolu_agent_a")
    on_task("agent-b", "started", description = "Prototype B: own shell over teal",
            tool_name = "local_agent", task_type = "local_agent")
    on_task("sh-b1", "started", description = "drive.js current_r1 (MODE=current PORT=8651)",
            tool_name = "local_bash", task_type = "local_bash", parent_task_id = "agent-b",
            owned_by_subagent = TRUE)
    on_task("sh-b2", "started",
            description = "until [ -s proto_b/out/current_r1/result.json ] || ! pgrep -f TAG=current_r1; do sleep 5; done",
            tool_name = "local_bash", task_type = "local_bash", parent_task_id = "agent-b",
            owned_by_subagent = TRUE)
    on_task("sh-main", "started", description = "Rerun end-to-end test",
            tool_name = "local_bash", task_type = "local_bash")
    on_task("", "snapshot", tasks = list(
      list(taskId = "agent-a", taskType = "local_agent", description = "Prototype A: lazy data in teal"),
      list(taskId = "agent-b", taskType = "local_agent", description = "Prototype B: own shell over teal"),
      list(taskId = "sh-b1", taskType = "local_bash", parentTaskId = "agent-b"),
      list(taskId = "sh-b2", taskType = "local_bash", parentTaskId = "agent-b"),
      list(taskId = "sh-main", taskType = "local_bash")
    ))
    on_chunk("Launched two prototypes in the background.")
  } else if (identical(step, "progress")) {
    on_task("agent-a", "progress", description = "Benchmarking DuckDB", tool_name = "Bash")
    # Agent B waits for its own shells: the CLI reports it completed meanwhile.
    on_task("agent-b", "notification", status = "completed", summary = "Waiting for the drive script")
    on_chunk("Agent A is benchmarking; agent B waits for its shells.")
  } else if (identical(step, "snapshot")) {
    # sh-main ended without a notification (e.g. the CLI restarted): the snapshot drops it.
    on_task("", "snapshot", tasks = list(
      list(taskId = "agent-a", taskType = "local_agent"),
      list(taskId = "sh-b1", taskType = "local_bash", parentTaskId = "agent-b"),
      list(taskId = "sh-b2", taskType = "local_bash", parentTaskId = "agent-b")
    ))
    on_chunk("Snapshot updated.")
  } else if (identical(step, "restart")) {
    # After a restart the CLI reports agent A stopped; SendMessage starts it again.
    on_task("agent-a", "notification", status = "stopped", summary = "Did not finish before the session ended")
    on_task("agent-a", "started", description = "Prototype A: lazy data in teal",
            tool_name = "local_agent", task_type = "local_agent")
    on_chunk("Continued agent A with SendMessage.")
  } else if (identical(step, "finish")) {
    for (id in c("sh-b1", "sh-b2")) on_task(id, "notification", status = "completed", summary = paste(id, "finished"))
    on_task("agent-a", "notification", status = "completed", summary = "Prototype A: 4x faster filter panel")
    on_task("", "snapshot", tasks = list())
    on_chunk("All background work finished.")
  } else if (identical(step, "talk")) {
    # Plan 198: forwarded sub-agent text for agent A (two turns).
    on_task("", "output", tool_use_id = "toolu_agent_a",
            text = "Reading the teal module list.\nFound 12 modules; 3 load data eagerly.")
    on_task("", "output", tool_use_id = "toolu_agent_a",
            text = "Switching tm_data to lazy loading cut startup from 8.1 s to 2.0 s.")
    # Text for an unknown Agent call is ignored.
    on_task("", "output", tool_use_id = "toolu_unknown", text = "STRAY_SUBAGENT_TEXT")
    on_chunk("Agent A reported progress.")
  } else if (identical(step, "fail")) {
    # Plan 202: a shell that fails turns the bar red for a minute.
    on_task("sh-fail", "started", description = "make check", tool_name = "local_bash", task_type = "local_bash")
    on_task("sh-fail", "notification", status = "failed", summary = "make check failed")
    on_chunk("A shell failed.")
  } else if (identical(step, "many")) {
    # Plan 202: many running tasks; the popover list scrolls, its header stays.
    for (i in 1:25) on_task(sprintf("sh-many-%02d", i), "started", description = sprintf("long job %02d", i),
                            tool_name = "local_bash", task_type = "local_bash")
    on_chunk("Started 25 shells.")
  } else if (identical(step, "long")) {
    # Plan 196: a long reply, so the reading position can be checked when the
    # inspector drawer pushes the chat column narrower.
    on_chunk(paste(sprintf("Paragraph %02d: %s", 1:40, strrep("some wrapped text ", 12)), collapse = "\n\n"))
  } else {
    on_chunk(paste("Echo:", step))
  }
  on_done()
}

ui <- bslib::page_fluid(assistantUIOutput("chat", height = "620px"))
server <- function(input, output, session) assistantUIServer("chat", handler = handler)
shinyApp(ui, server)

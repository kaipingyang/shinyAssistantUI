# Fixture:验证 ③ Edit 标题(不再 Edit(false))+ ④ diff 真实行号(从文件真实行,非 1)。
library(shiny)
library(shinyAssistantUI)

# 真实文件:old_string 落在第 4 行。server 会算出 diffStartLine=4。
tmp <- file.path(tempdir(), "edit_target_demo.R")
writeLines(c(
  "# header line 1",
  "# line 2",
  "# line 3",
  "old_target <- 1",
  "# line 5"
), tmp)

handler <- function(message, on_chunk, on_done, on_tool_call, on_tool_result, ...) {
  on_chunk("editing:\n")
  # ③ 复现:布尔字段 replace_all 放首位(旧逻辑会把标题显示成 Edit(false))。
  # ④ old_string 在第 4 行 → diff 应显示行号 4。
  # 不设 defaultOpen → 依赖 Edit 自动展开(editLikeTool)。
  on_tool_call(
    "e1", "Edit",
    list(replace_all = FALSE, file_path = tmp,
         old_string = "old_target <- 1", new_string = "old_target <- 2")
  )
  on_tool_result("e1", "ok", is_error = FALSE)
  on_done()
}

# 0.5.8.9043: the width follows the window (capped at 1200 px) so the gate can check
# the title row at 420 px and 1200 px. tempdir() is the project, so the backend
# confirms the file and the Preview eye shows next to Open in RStudio.
ui <- assistantUIPage(
  div(style = "width: 100%; max-width: 1200px;", assistantUIOutput("chat", height = "82vh")),
  div(style = "display:none", textOutput("opened"))
)
server <- function(input, output, session) {
  opened <- reactiveVal(character())
  output$opened <- renderText(paste(opened(), collapse = "\n"))
  outputOptions(output, "opened", suspendWhenHidden = FALSE)
  # OPT-009: the file-path button renders only when the host can open files
  # (by design); the fixture records the request instead of opening anything.
  assistantUIServer("chat", handler = handler, working_dir = normalizePath(tempdir()),
                    on_open_file = function(path, line = NULL, ...) {
                      opened(c(isolate(opened()), path))
                      invisible(TRUE)
                    },
                    file_reference_resolver = function(path, thread_id = NULL, project = NULL, ...) {
                      if (file.exists(path)) normalizePath(path) else NULL
                    },
                    file_preview_reader = function(path, thread_id = NULL, project = NULL, ...) {
                      shinyAssistantUI:::.file_preview_read(path, if (is.null(project)) normalizePath(tempdir()) else project)
                    })
}
shinyApp(ui, server)

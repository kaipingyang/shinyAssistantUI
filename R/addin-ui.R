# RStudio addin — UI shell & client-side action items
# 从 addin.R 拆出（Plan 16 Phase 2，行为不变）。

# Addin 专用全屏 UI：fillPage 建立 html/body 的 100% 高度链，但不加载
# Bootstrap，避免其全局样式覆盖 widget 内的 Tailwind/shadcn 组件。
.claude_chat_ui <- function(boot_phase = "starting") {
  assistantUIPage(
    .addin_boot_screen(boot_phase),
    .addin_chat_output("chat", height = "100%")
  )
}

# LOCAL-010 (0.5.7.9055): the addin page's output. Same element as assistantUIOutput(),
# but the bundle is deferred so the boot screen above it paints before the bundle
# runs. The public assistantUIOutput() dependency stays synchronous.
.addin_chat_output <- function(outputId, height = "100%") {
  htmltools::attachDependencies(
    shiny::tags$div(
      id = outputId, class = "assistantUI assistantUI-output",
      style = htmltools::css(width = "100%", height = htmltools::validateCssUnit(height))
    ),
    list(.assistantui_dependency(defer = TRUE), .katex_dependency())
  )
}

# LOCAL-010: plain HTML/CSS boot screen, the first element of the addin page body.
# The bundle (boot-screen.ts) changes the phase and removes it when React mounts; the
# inline timer turns it into a hint after 30 s if the bundle never runs.
.addin_boot_screen <- function(phase = c("starting", "restoring")) {
  phase <- match.arg(phase)
  text <- if (identical(phase, "restoring")) "Restoring your conversation\u2026" else "Starting\u2026"
  css <- paste0(
    "#aui-boot{position:fixed;inset:0;z-index:2147483000;display:flex;flex-direction:column;",
    "align-items:center;justify-content:center;gap:12px;padding:16px;background:#fff;color:#64748b;",
    "font:13px/1.45 system-ui,-apple-system,'Segoe UI',Roboto,sans-serif;text-align:center}",
    "#aui-boot [hidden]{display:none!important}",
    "#aui-boot .aui-boot-spinner{width:22px;height:22px;border-radius:50%;border:2px solid #dbe2ea;",
    "border-top-color:#1d4ed8;animation:aui-boot-spin .8s linear infinite}",
    "#aui-boot .aui-boot-skeleton{display:grid;gap:10px;width:min(560px,86%)}",
    "#aui-boot .aui-boot-skeleton i{display:block;height:12px;border-radius:6px;",
    "background:linear-gradient(90deg,#eef1f5 25%,#e3e8ef 50%,#eef1f5 75%);background-size:200% 100%;",
    "animation:aui-boot-shine 1.4s ease-in-out infinite}",
    "#aui-boot .aui-boot-skeleton i:nth-child(2){width:82%}#aui-boot .aui-boot-skeleton i:nth-child(3){width:64%}",
    "#aui-boot .aui-boot-hint{max-width:34em;font-size:12px;color:#475569}",
    "@keyframes aui-boot-spin{to{transform:rotate(360deg)}}",
    "@keyframes aui-boot-shine{from{background-position:200% 0}to{background-position:-200% 0}}",
    "@media (prefers-reduced-motion:reduce){#aui-boot .aui-boot-spinner,#aui-boot .aui-boot-skeleton i{animation:none}}"
  )
  stall <- paste0(
    "(function(){window.__auiBootTimer=setTimeout(function(){var b=document.getElementById('aui-boot');",
    "if(!b)return;b.setAttribute('data-phase','stalled');",
    "var t=b.querySelector('[data-slot=aui_boot_text]');if(t)t.textContent='Still loading';",
    "var s=b.querySelector('.aui-boot-spinner');if(s)s.hidden=true;",
    "var h=b.querySelector('[data-slot=aui_boot_hint]');if(h)h.hidden=false;},30000);})();"
  )
  shiny::tags$div(
    id = "aui-boot", `data-slot` = "aui_boot", `data-phase` = phase,
    role = "status", `aria-live` = "polite",
    shiny::tags$style(shiny::HTML(css)),
    shiny::tags$div(class = "aui-boot-spinner", `aria-hidden` = "true"),
    shiny::tags$div(class = "aui-boot-skeleton", hidden = NA, `aria-hidden` = "true",
                    shiny::tags$i(), shiny::tags$i(), shiny::tags$i()),
    shiny::tags$div(`data-slot` = "aui_boot_text", text),
    shiny::tags$div(class = "aui-boot-hint", `data-slot` = "aui_boot_hint", hidden = NA,
                    "Reopen the addin from the Addins menu if this does not change."),
    shiny::tags$script(shiny::HTML(stall))
  )
}

# LOCAL-010: the addin page is built per request, so a page the Viewer restore brought
# back says "Restoring your conversation…" from its first paint.
.addin_page_ui <- function(viewer_restore = NULL, head = NULL) {
  function(req) {
    pending <- is.list(viewer_restore) && is.function(viewer_restore$restore_pending) &&
      isTRUE(tryCatch(viewer_restore$restore_pending(), error = function(e) FALSE))
    page <- .claude_chat_ui(if (pending) "restoring" else "starting")
    if (is.null(head)) page else htmltools::tagList(head, page)
  }
}

# 客户端本地动作项（不发给 AI）：上下文用量 / compact / 清空 / MCP 状态。
.claude_action_items <- function(include_export = TRUE) {
  items <- list(
    list(section = "Context", id = "context", command = "context",
         label = "Context usage", description = "Show current context-window usage"),
    list(section = "Context", id = "compact", command = "compact",
         label = "Compact conversation", description = "Summarize this conversation to free context"),
    list(section = "Context", id = "clear", command = "clear",
         label = "New conversation", description = "Clear this conversation and start fresh"),
    list(section = "Customize", id = "mcp", command = "mcp",
         label = "MCP status", description = "Show connected MCP servers"),
    list(section = "Customize", id = "model", command = "model",
         label = "Switch model", description = "Choose which model answers your prompts"),
    list(section = "Support", id = "export-support-bundle",
         command = "export-support-bundle", label = "Export support bundle",
         description = "Create a private diagnostics bundle for support")
  )
  if (isTRUE(include_export)) items else Filter(
    function(item) !identical(item$id, "export-support-bundle"), items
  )
}

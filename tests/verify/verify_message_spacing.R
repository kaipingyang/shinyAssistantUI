#!/usr/bin/env Rscript
# Measures the vertical gaps between parts of one assistant message (text, tool card,
# text, tool card) in the installed widget, for comfortable and compact density.
# AUI_SPACING_OUT selects the evidence directory.
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()

main <- function() {
  root <- normalizePath(".")
  out <- Sys.getenv("AUI_SPACING_OUT", file.path(root, ".kiro/verification-evidence",
                                                paste0("spacing-", format(Sys.time(), "%Y%m%d-%H%M%S"))))
  dir.create(out, recursive = TRUE, showWarnings = FALSE)
  results <- list()
  for (density in c("comfortable", "compact")) {
    port <- httpuv::randomPort()
    app <- browser <- NULL
    cleanup <- make_verification_cleanup(function() browser, function() app, character())
    app <- callr::r_bg(function(port, density) {
      suppressMessages({ library(shiny); library(shinyAssistantUI) })
      handler <- function(message, on_chunk, on_done, on_tool_call, on_tool_result, ...) {
        on_chunk("The study's `adsl.xpt` already exists, so ADPC can read it.")
        on_tool_call("t1", "Bash", list(command = "cd /tmp && Rscript run.R"))
        on_tool_result("t1", "ok")
        on_chunk("\n\nRunning ADPC on the study data.")
        on_tool_call("t2", "Bash", list(command = "bash run_adpc.sh"))
        on_tool_result("t2", "done")
        on_chunk("\n\nFinished.")
        on_done()
      }
      ui <- assistantUIPage(assistantUIOutput("chat", height = "100vh"))
      server <- function(input, output, session) {
        assistantUIServer("chat", handler = handler, composer_density = density)
      }
      shiny::runApp(shinyApp(ui, server), port = port, launch.browser = FALSE)
    }, args = list(port = port, density = density))
    for (i in 1:200) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }
    browser <- ChromoteSession$new(width = 1000, height = 900)
    errors <- list()
    browser$Runtime$consoleAPICalled(callback_ = function(e) if (identical(e$type, "error")) errors[[length(errors) + 1L]] <<- e$args)
    browser$Runtime$exceptionThrown(callback_ = function(e) errors[[length(errors) + 1L]] <<- e$exceptionDetails$text)
    value <- function(code) browser$Runtime$evaluate(code, returnByValue = TRUE)$result$value
    browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); browser$Page$loadEventFired()
    for (i in 1:100) { if (isTRUE(value("!!document.querySelector('.aui-lexical-input[contenteditable=true]')"))) break; Sys.sleep(0.2) }
    Sys.sleep(1)
    p <- value("(()=>{const e=document.querySelector('.aui-lexical-input');const r=e.getBoundingClientRect();return {x:r.x+20,y:r.y+10}})()")
    browser$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
    browser$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
    browser$Input$insertText(text = "run adpc")
    browser$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
    browser$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
    for (i in 1:100) { if (isTRUE(value("document.body.innerText.includes('Finished.')"))) break; Sys.sleep(0.2) }
    Sys.sleep(1.5)
    gaps <- value("(()=>{const c=document.querySelector('[data-slot=aui_thread-viewport]');
      const tool=[...c.querySelectorAll('*')].filter(e=>/^Used tool/.test(e.textContent.trim())&&e.getBoundingClientRect().height>0&&e.getBoundingClientRect().height<40).at(-1);
      const chain=[];let e=tool;while(e&&e!==c){const s=getComputedStyle(e);const r=e.getBoundingClientRect();
        chain.push({el:(e.dataset.slot||e.className.toString().split(' ').slice(0,2).join('.')||e.tagName).slice(0,50),top:Math.round(r.top),h:Math.round(r.height),
          m:s.marginTop+'/'+s.marginBottom,p:s.paddingTop+'/'+s.paddingBottom,gap:s.rowGap,display:s.display});e=e.parentElement}
      const ps=[...c.querySelectorAll('p')].map(p=>({t:p.textContent.slice(0,20),top:Math.round(p.getBoundingClientRect().top),bottom:Math.round(p.getBoundingClientRect().bottom)}));
      const tools=[...c.querySelectorAll('*')].filter(e=>/^Used tool/.test(e.textContent.trim())&&e.children.length<6&&e.getBoundingClientRect().height<60).map(e=>({top:Math.round(e.getBoundingClientRect().top),bottom:Math.round(e.getBoundingClientRect().bottom)}));
      const slots=[...c.querySelectorAll('[data-slot=aui_message-slot]')].map(sl=>{const r=sl.getBoundingClientRect();const root=sl.querySelector('[data-slot=aui_assistant-message-root],[data-role=user]');const rr=root?.getBoundingClientRect();const ct=sl.querySelector('[data-slot=aui_assistant-message-content]')?.getBoundingClientRect();const kids=root?[...root.children].map(k=>{const kr=k.getBoundingClientRect();return (k.dataset.slot||k.className.toString().split(' ')[0]).slice(0,30)+':'+Math.round(kr.top)+'-'+Math.round(kr.bottom)+':'+getComputedStyle(k).position}):[];return {slot:Math.round(r.top)+'-'+Math.round(r.bottom),root:rr&&(Math.round(rr.top)+'-'+Math.round(rr.bottom)),content:ct&&(Math.round(ct.top)+'-'+Math.round(ct.bottom)),kids}});
      const pads=[...c.querySelectorAll('[data-slot=aui_message-slot]')].slice(0,-1).map(sl=>sl.style.paddingBottom);
      return {chain,ps,tools,slots,pads}})()")
    browser$screenshot(file.path(out, paste0(density, ".png")), show = FALSE)
    results[[density]] <- gaps
    if (length(errors)) stop(density, ": browser console errors: ", paste(unlist(errors), collapse = " | "))
    cat(density, toJSON(gaps, auto_unbox = TRUE), "\n")
    cleanup()
  }
  writeLines(toJSON(results, auto_unbox = TRUE, pretty = TRUE), file.path(out, "gaps.json"))
  pads <- vapply(results, function(r) paste(unique(unlist(r$pads)), collapse = ","), "")
  cat("SPACING row gaps:", paste(names(pads), pads, collapse = "; "), "\n")
  if (!identical(pads[["comfortable"]], "24px") || !identical(pads[["compact"]], "8px")) {
    stop("unexpected message gaps: ", paste(names(pads), pads, collapse = "; "))
  }
  cat("SPACING_DONE evidence=", out, "\n", sep = "")
}
main()

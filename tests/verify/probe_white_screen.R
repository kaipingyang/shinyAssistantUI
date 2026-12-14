#!/usr/bin/env Rscript
# Batch 4 probe: what does the user see after the tab is hidden, frozen, disconnected
# or discarded? Uses an installed widget with a long history; no Claude CLI.
# Reports per scenario whether the chat is still visible, and screenshots.
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()

main <- function() {
  root <- normalizePath(".")
  out <- Sys.getenv("AUI_WHITE_OUT", file.path(root, ".kiro/verification-evidence",
                                              paste0("white-screen-", format(Sys.time(), "%Y%m%d-%H%M%S"))))
  dir.create(out, recursive = TRUE, showWarnings = FALSE)
  port <- httpuv::randomPort()
  app <- browser <- NULL
  cleanup <- make_verification_cleanup(function() browser, function() app, character())
  on.exit(cleanup(), add = TRUE)
  app <- callr::r_bg(function(port) {
    suppressMessages({ library(shiny); library(shinyAssistantUI) })
    handler <- function(message, on_chunk, on_done, ...) { on_chunk(paste("echo:", message)); on_done() }
    ui <- assistantUIPage(assistantUIOutput("chat", height = "100vh"))
    server <- function(input, output, session) {
      assistantUIServer("chat", handler = handler)
      observeEvent(input$probe_close, session$close())
    }
    shiny::runApp(shinyApp(ui, server), port = port, launch.browser = FALSE)
  }, args = list(port = port))
  for (i in 1:300) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }

  browser <- ChromoteSession$new(width = 1000, height = 800)
  value <- function(code) tryCatch(browser$Runtime$evaluate(code, returnByValue = TRUE, timeout = 5)$result$value, error = function(e) NULL)
  wait_for <- function(code, secs) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(value(code))) return(TRUE); Sys.sleep(0.2) }; FALSE }
  send <- function(text) {
    p <- value("(()=>{const e=document.querySelector('.aui-lexical-input');const r=e.getBoundingClientRect();return {x:r.x+20,y:r.y+10}})()")
    browser$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
    browser$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
    browser$Input$insertText(text = text)
    browser$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
    browser$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  }
  state <- function() value("(()=>{const m=document.querySelectorAll('[data-role=assistant]').length;
    const ov=document.getElementById('shiny-disconnected-overlay');
    const root=document.querySelector('.assistantUI-output');
    return {messages:m, composer:!!document.querySelector('.aui-lexical-input[contenteditable=true]'),
      rootChildren:root?root.children.length:-1, disconnectedOverlay:!!ov,
      overlayOpacity: ov?getComputedStyle(ov).opacity:null, bodyText:document.body.innerText.length,
      shinyConnected: !!(window.Shiny&&Shiny.shinyapp&&Shiny.shinyapp.isConnected&&Shiny.shinyapp.isConnected()),
      visibility: document.visibilityState}})()")
  shot <- function(name) try(browser$screenshot(file.path(out, paste0(name, ".png")), show = FALSE), silent = TRUE)
  results <- list()
  record <- function(name) { s <- state(); results[[name]] <<- s; cat(sprintf("%-26s %s\n", name, toJSON(s, auto_unbox = TRUE))); shot(name) }

  browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); browser$Page$loadEventFired()
  stopifnot(wait_for("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30))
  for (i in 1:40) { send(paste("message", i, strrep("lorem ipsum ", 40))); wait_for(sprintf("document.querySelectorAll('[data-role=assistant]').length>=%d", i), 10) }
  record("0-baseline")

  # 1) hidden -> visible
  browser$Emulation$setFocusEmulationEnabled(enabled = FALSE)
  browser$Page$setWebLifecycleState(state = "frozen"); Sys.sleep(3)
  browser$Page$setWebLifecycleState(state = "active"); Sys.sleep(2)
  record("1-frozen-then-active")

  # 2) long freeze (server keeps running; websocket pings are not answered while frozen)
  browser$Page$setWebLifecycleState(state = "frozen"); Sys.sleep(70)
  browser$Page$setWebLifecycleState(state = "active"); Sys.sleep(5)
  record("2-frozen-70s-then-active")

  # 3) server closes the session (network drop / RStudio proxy timeout)
  value("Shiny.setInputValue('probe_close', Date.now(), {priority:'event'})"); Sys.sleep(4)
  record("3-session-closed")

  # 4) reload restores the page?
  browser$Page$reload(); browser$Page$loadEventFired()
  wait_for("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30)
  record("4-after-reload")

  writeLines(toJSON(results, auto_unbox = TRUE, pretty = TRUE), file.path(out, "results.json"))
  cat("WHITE_SCREEN_PROBE_DONE evidence=", out, "\n", sep = "")
}
main()

#!/usr/bin/env Rscript
# Backend streaming-latency gate (Plan 170 §3, spec addin-backend-decoupling task 0.4).
#
# A fake backend CLI (tests/verify/fixtures/backend_latency_peer.R) emits 20 text deltas
# 100 ms apart; each delta embeds the epoch time the PEER process produced it
# ("[cNN@<s.ms>] "). The real installed package serves assistantUIServer() with
#   claude  make_claude_handler() -> ClaudeAgentSDK stream-json transport -> fake peer
#   kiro    make_kiro_handler()   -> .acp_client JSON-RPC stdio transport  -> fake peer
# Headless Chromium submits through the real composer (CDP insertText + Enter) and a
# MutationObserver records when each stamp first becomes visible (Date.now()).
# PASS per backend: 20/20 deltas, arrival spread >= 70% of production spread,
# first delta visible < 500 ms after produced, median lag < 300 ms,
# 0 console errors and 0 window error events.
#
# AUI_LATENCY_BACKEND=claude|kiro|all (default all). Run through the bounded runner:
#   node .kiro/skills/shinyassistantui-verify/scripts/run-verification-bounded.mjs \
#     browser --files tests/verify/verify_backend_stream_latency.R --timeout 300
# No network, no model, no user configuration: each app runs with a temporary HOME.
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
source("tests/verify/window_error_capture.R")

N_DELTAS <- 20L
project <- normalizePath(".")
peer_script <- file.path(project, "tests/verify/fixtures/backend_latency_peer.R")
stopifnot(file.exists(peer_script))

latency_app <- function(backend, port, root, peer_script, libs) {
  suppressMessages({ library(shiny); library(shinyAssistantUI) })
  rscript <- file.path(R.home("bin"), "Rscript")
  Sys.setenv(HOME = root, AUI_LATENCY_DELTAS = "20", AUI_LATENCY_INTERVAL = "0.1",
             AUI_LATENCY_STAMPS = file.path(root, "stamps.tsv"),
             R_LIBS = paste(libs, collapse = ":"))
  handler <- if (identical(backend, "claude")) {
    suppressPackageStartupMessages(library(ClaudeAgentSDK))
    Sys.setenv(CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1")
    cli <- file.path(root, "claude")
    writeLines(c("#!/bin/sh",
                 sprintf("exec '%s' --vanilla '%s' claude \"$@\"", rscript, peer_script)), cli)
    Sys.chmod(cli, "0755")
    # make_claude_handler() rebuilds ClaudeAgentOptions per connection and does NOT
    # carry `cli_path` through (R/handlers.R make_opts), so the SDK resolves `claude`
    # via PATH. Put the fake first on PATH and refuse to run unless it wins; also drop
    # model credentials/endpoints from this process so a stray real CLI cannot reach
    # a model. (Values are never printed.)
    Sys.setenv(PATH = paste(root, Sys.getenv("PATH"), sep = .Platform$path.sep))
    stopifnot(identical(unname(Sys.which("claude")), cli))
    secret_like <- grep("^(ANTHROPIC_|CLAUDE_CODE_|AWS_|OPENAI_|DATABRICKS_)",
                        names(Sys.getenv()), value = TRUE)
    if (length(secret_like)) Sys.unsetenv(secret_like)
    make_claude_handler(
      options = ClaudeAgentOptions(cli_path = cli, cwd = root,
                                   include_partial_messages = TRUE,
                                   permission_mode = "default"),
      session_map_path = file.path(root, "session-map.rds")
    )
  } else {
    make_kiro_handler(command = rscript, args = c("--vanilla", peer_script, "kiro"),
                      cwd = root, env = c(R_LIBS = paste(libs, collapse = ":")),
                      approval = TRUE)
  }
  # Hop probe: stamp when on_chunk reaches the Shiny server (peer -> R hop).
  # The wrapper declares `...` so the server passes every callback through.
  inner <- handler
  r_side <- file.path(root, "r_side.tsv")
  handler <- function(...) {
    args <- list(...)
    forward <- args$on_chunk
    args$on_chunk <- function(text) {
      cat(sprintf("%s\t%.3f\n", gsub("\n", " ", text), as.numeric(Sys.time())),
          file = r_side, append = TRUE)
      forward(text)
    }
    declared <- names(formals(inner))
    if (!"..." %in% declared) args <- args[intersect(names(args), declared)]
    do.call(inner, args)
  }
  for (a in setdiff(names(attributes(inner)), "srcref")) attr(handler, a) <- attr(inner, a)
  ui <- assistantUIPage(assistantUIOutput("chat", height = "100vh"))
  server <- function(input, output, session) {
    assistantUIServer("chat", handler = handler, persistence = "none")
  }
  shiny::runApp(shinyApp(ui, server), port = port, launch.browser = FALSE)
}

run_backend <- function(backend) {
  port <- httpuv::randomPort()
  root <- tempfile(paste0("aui-latency-", backend, "-"))
  dir.create(root)
  app <- browser <- NULL
  cleanup <- make_verification_cleanup(function() browser, function() app, character())
  on.exit(cleanup(), add = TRUE)
  app <- callr::r_bg(latency_app, args = list(backend = backend, port = port, root = root,
                                              peer_script = peer_script, libs = .libPaths()),
                     stdout = file.path(root, "app.log"), stderr = "2>&1")
  for (i in 1:300) {
    if (!app$is_alive() || tryCatch({
      readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE
    }, error = function(e) FALSE)) break
    Sys.sleep(0.1)
  }
  if (!app$is_alive()) stop(backend, " app died: ", paste(readLines(file.path(root, "app.log")), collapse = "\n"))
  browser <- ChromoteSession$new(width = 900, height = 700)
  window_errors <- capture_browser_window_errors(browser, stage = function() backend)
  console_errors <- character()
  browser$Runtime$consoleAPICalled(callback_ = function(e) {
    if (identical(e$type, "error")) {
      text <- paste(vapply(e$args, function(a) as.character(a$value %||% a$description %||% ""), ""), collapse = " ")
      console_errors[[length(console_errors) + 1L]] <<- text
      cat("CONSOLE_ERROR", backend, substr(text, 1, 300), "\n")
    }
  })
  browser$Runtime$exceptionThrown(callback_ = function(e) {
    text <- e$exceptionDetails$exception$description %||% e$exceptionDetails$text %||% "exception"
    console_errors[[length(console_errors) + 1L]] <<- text
    cat("EXCEPTION", backend, substr(text, 1, 300), "\n")
  })
  value <- function(code) browser$Runtime$evaluate(code, returnByValue = TRUE)$result$value
  browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); browser$Page$loadEventFired()
  for (i in 1:150) {
    if (isTRUE(value("!!document.querySelector('.aui-lexical-input[contenteditable=true]')"))) break
    Sys.sleep(0.2)
  }
  Sys.sleep(1)
  value(paste0(
    "(()=>{window.__arr={};const seen=new Set();new MutationObserver(()=>{",
    "const t=document.body.innerText;for(const m of t.matchAll(/\\[c(\\d\\d)@([0-9.]+)\\]/g)){",
    "if(!seen.has(m[1])){seen.add(m[1]);window.__arr[m[1]]={sent:parseFloat(m[2]),seen:Date.now()/1000}}}})",
    ".observe(document.body,{subtree:true,childList:true,characterData:true});return true})()"))
  p <- value("(()=>{const e=document.querySelector('.aui-lexical-input');const r=e.getBoundingClientRect();return {x:r.x+20,y:r.y+10}})()")
  browser$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
  browser$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
  browser$Input$insertText(text = "stream the latency fixture")
  browser$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  browser$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  for (i in 1:200) {
    if (isTRUE(value(sprintf("Object.keys(window.__arr).length>=%d", N_DELTAS)))) break
    Sys.sleep(0.2)
  }
  Sys.sleep(1.5)  # let the terminal message / final reconciliation land
  arr <- value("window.__arr")
  # Rule 4 evidence: each stamp should be visible exactly once after the turn ends.
  occurrences <- value("(document.body.innerText.match(/\\[c\\d\\d@[0-9.]+\\]/g)||[]).length")
  stamps <- tryCatch(utils::read.delim(file.path(root, "stamps.tsv"), header = FALSE),
                     error = function(e) NULL)
  if (!length(arr)) {
    cat("PAGE_TEXT", backend, substr(value("document.body.innerText"), 1, 1500), "\n")
    cat("APP_LOG", backend, "\n"); cat(tail(readLines(file.path(root, "app.log")), 40), sep = "\n")
    return(list(backend = backend, deltas = 0L, pass = FALSE))
  }
  sent <- vapply(arr, `[[`, 0, "sent"); seen <- vapply(arr, `[[`, 0, "seen")
  r_hop <- tryCatch({
    rs <- utils::read.delim(file.path(root, "r_side.tsv"), header = FALSE, quote = "")
    sent_r <- as.numeric(sub("^.*@([0-9.]+)\\].*$", "\\1", rs[[1]]))
    d <- (rs[[2]] - sent_r) * 1000
    list(median = round(stats::median(d)), max = round(max(d)))
  }, error = function(e) list(median = NA_real_, max = NA_real_))
  lag <- seen - sent
  res <- list(
    backend = backend, deltas = length(arr),
    peer_stamps = if (is.null(stamps)) NA_integer_ else nrow(stamps),
    peer_to_r_median_ms = r_hop$median, peer_to_r_max_ms = r_hop$max,
    r_to_page_median_ms = round(stats::median(lag) * 1000) - r_hop$median,
    produce_span_s = round(max(sent) - min(sent), 3),
    arrive_span_s = round(max(seen) - min(seen), 3),
    spread_ratio = round((max(seen) - min(seen)) / (max(sent) - min(sent)), 3),
    first_delta_lag_ms = round(lag[[which.min(sent)]] * 1000),
    median_lag_ms = round(stats::median(lag) * 1000),
    max_lag_ms = round(max(lag) * 1000),
    lag_ms = unname(round(lag[order(sent)] * 1000)),
    visible_stamp_occurrences = occurrences,
    console_errors = length(console_errors),
    window_errors = length(window_errors())
  )
  res$pass <- res$deltas == N_DELTAS && res$spread_ratio >= 0.7 &&
    res$first_delta_lag_ms < 500 && res$median_lag_ms < 300 &&
    res$console_errors == 0L && res$window_errors == 0L
  res
}

`%||%` <- function(x, y) if (is.null(x)) y else x

main <- function() {
  stopifnot(identical(
    normalizePath(find.package("shinyAssistantUI")),
    file.path(Sys.getenv("AUI_VERIFY_LIB", .libPaths()[1]), "shinyAssistantUI")
  ))
  which <- Sys.getenv("AUI_LATENCY_BACKEND", "all")
  backends <- if (identical(which, "all")) c("claude", "kiro") else which
  stopifnot(all(backends %in% c("claude", "kiro")))
  res <- lapply(backends, function(b) tryCatch(run_backend(b), error = function(e) {
    cat("BACKEND_ERROR", b, conditionMessage(e), "\n")
    list(backend = b, deltas = 0L, pass = FALSE, error = conditionMessage(e))
  }))
  for (r in res) cat("BACKEND_STREAM", toJSON(r, auto_unbox = TRUE), "\n")
  ok <- all(vapply(res, function(r) isTRUE(r$pass), logical(1)))
  cat("BACKEND_STREAM_LATENCY_DONE", if (ok) "PASS" else "FAIL", "\n")
  if (!ok) stop("backend streaming-latency gate failed")
}
main()

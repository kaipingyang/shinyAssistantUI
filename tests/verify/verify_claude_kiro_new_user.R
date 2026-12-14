#!/usr/bin/env Rscript
# Gate (real, uses the user's Kiro subscription for two short requests): a NEW user
# with a current claude-kiro but no Kiro API key, in a throwaway HOME.
#   addin shows "Kiro proxy is not ready" + Open setup -> the real installer opens
#   -> the key is typed into its Part 2 and saved -> WITHOUT reloading the addin
#   the proxy becomes ready and a prompt gets a real reply; the installer page
#   stays connected the whole time (field report 2026-12-02).
# The key is read from the real setup with `claude-kiro --with-key printenv` into a
# variable of this process and typed into the page; it is never printed or logged.
# The throwaway HOME (its ~/.bashrc then holds the key) lives under this R process's
# tempdir(), which R removes on exit; the proxy started there is stopped on exit too.
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()

main <- function() {
  real_home <- path.expand("~")
  real_launcher <- file.path(real_home, ".local/bin/claude-kiro")
  real_kiro <- file.path(real_home, ".local/opt/kiro-rs/kiro-rs")
  real_claude <- file.path(real_home, ".local/bin/claude")
  if (!all(file.exists(c(real_launcher, real_kiro, real_claude)))) {
    cat("NEW_USER_SKIPPED claude-kiro / kiro-rs / claude missing\n"); return(invisible())
  }
  work <- tempfile("aui-newuser-"); home <- file.path(work, "home"); proj <- file.path(work, "project")
  dir.create(file.path(home, ".local/bin"), recursive = TRUE)
  dir.create(file.path(home, ".local/opt/kiro-rs"), recursive = TRUE)
  dir.create(proj)
  # A current launcher (the shipped copy), the kiro.rs program and claude; no key.
  shipped <- system.file("claude-kiro", "setup-claude-kiro", "bin", "claude-kiro", package = "shinyAssistantUI")
  file.copy(shipped, file.path(home, ".local/bin/claude-kiro")); Sys.chmod(file.path(home, ".local/bin/claude-kiro"), "0755")
  kiro_bin <- normalizePath(real_kiro)
  file.copy(kiro_bin, file.path(home, ".local/opt/kiro-rs", basename(kiro_bin)), copy.mode = TRUE)
  file.symlink(basename(kiro_bin), file.path(home, ".local/opt/kiro-rs/kiro-rs"))
  file.symlink(normalizePath(real_claude), file.path(home, ".local/bin/claude"))
  writeLines("# simulated new user: no Kiro API key yet", file.path(home, ".bashrc"))
  Sys.chmod(file.path(home, ".bashrc"), "0600")
  cat("NEW_USER_HOME", work, "\n")

  sim_env <- c(HOME = home, PATH = paste(file.path(home, ".local/bin"), Sys.getenv("PATH"), sep = ":"),
               KIRO_API_KEY = "")
  stop_proxy <- function() try(processx::run(file.path(home, ".local/bin/claude-kiro"), "--stop-proxy",
                                             env = c("current", sim_env), error_on_status = FALSE, timeout = 30),
                               silent = TRUE)
  port <- httpuv::randomPort()
  app <- browser <- installer <- NULL
  cleanup <- make_verification_cleanup(function() browser, function() app, character())
  on.exit({ try(installer$close(), silent = TRUE); cleanup(); stop_proxy() }, add = TRUE)
  app <- callr::r_bg(function(root, env, proj, port) {
    setwd(root); do.call(Sys.setenv, as.list(env))
    suppressMessages({ library(shiny); library(shinyAssistantUI) })
    # Headless Chromium cannot pass the Workbench proxy: serve the installer on localhost.
    utils::assignInNamespace(".claude_kiro_public_url",
                             function(port, ...) sprintf("http://127.0.0.1:%d/", as.integer(port)),
                             "shinyAssistantUI")
    app <- shinyAssistantUI:::.claude_chat_app(project = proj, prewarm = FALSE)
    shiny::runApp(app, host = "127.0.0.1", port = port, launch.browser = FALSE)
  }, args = list(root = normalizePath("."), env = sim_env, proj = proj, port = port),
  supervise = TRUE, stdout = file.path(work, "app.log"), stderr = "2>&1", env = c(callr::rcmd_safe_env(), sim_env))
  for (i in 1:900) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }

  browser <- ChromoteSession$new(width = 1200, height = 860)
  errors <- list()
  browser$Runtime$enable()
  browser$Runtime$exceptionThrown(callback_ = function(e) errors[[length(errors) + 1L]] <<- e$exceptionDetails$text)
  value <- function(code, s = browser) s$Runtime$evaluate(code, returnByValue = TRUE)$result$value
  wait_for <- function(code, secs, s = browser) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(tryCatch(value(code, s), error = function(e) FALSE))) return(TRUE); Sys.sleep(0.25) }; FALSE }
  click <- function(sel, s = browser) {
    p <- value(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return null;e.scrollIntoView({block:'center',behavior:'instant'});const r=e.getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2}})()", toJSON(sel, auto_unbox = TRUE)), s)
    if (is.null(p)) stop("missing ", sel)
    s$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
    s$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
  }
  status_text <- "(()=>{const e=document.querySelector('[data-slot=aui_service_status]');return e?e.dataset.status+'|'+e.innerText.replace(/\\s+/g,' '):''})()"
  check <- list()
  record <- function(name, ok, detail = "") { check[[name]] <<- isTRUE(ok); cat(sprintf("[%s] %s %s\n", if (isTRUE(ok)) "PASS" else "FAIL", name, detail)) }

  browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); browser$Page$loadEventFired()
  record("no key: banner says the Kiro proxy is not ready (no Kiro API key found)",
         wait_for(sprintf("%s.startsWith('failed|') && %s.includes('no Kiro API key found')", status_text, status_text), 120),
         substr(gsub("https?://\\S+", "<url>", value(status_text)), 1, 120))
  record("claude-kiro is current: no install/upgrade notice",
         !isTRUE(value("!!document.querySelector('[data-slot=aui_claude_kiro_notice]')")))
  record("Open setup is offered next to Retry",
         isTRUE(value("!!document.querySelector('[data-slot=aui_service_open_setup]')")))

  click("[data-slot=aui_service_open_setup]")
  record("installer opens from the addin",
         wait_for("document.querySelector('[data-slot=aui_claude_kiro_notice]')?.dataset.status==='installer'", 90))
  url <- value("document.querySelector('[data-slot=aui_claude_kiro_link]')?.href || ''")
  installer <- ChromoteSession$new(width = 1200, height = 1000)
  installer$Page$navigate(url, wait_ = FALSE); try(installer$Page$loadEventFired(timeout_ = 120), silent = TRUE)
  record("installer Part 2 key field is shown", wait_for("!!document.querySelector('#api_key') && document.querySelector('#api_key').offsetParent!==null", 60, installer))
  connected <- "!document.querySelector('#shiny-disconnected-overlay')"

  # Type the real key into the installer (read into this process only; never printed).
  key <- tryCatch(processx::run(real_launcher, c("--with-key", "printenv", "KIRO_API_KEY"),
                                env = c("current", HOME = real_home), error_on_status = FALSE, timeout = 30)$stdout,
                  error = function(e) "")
  key <- trimws(key)
  if (!nzchar(key)) { record("real key available", FALSE); stop("no real Kiro key to type") }
  # Let the installer finish its first round of checks before typing.
  wait_for("!document.querySelector('.shiny-notification .progress, .shiny-progress-container') && !document.body.innerText.includes('Checking your environment')", 90, installer)
  click("#api_key", installer)
  installer$Input$insertText(text = key)
  rm(key); invisible(gc())
  record("key typed into the installer", isTRUE(value("document.querySelector('#api_key').value.length > 20", installer)))
  t_save <- Sys.time()
  click("#btn_key", installer)
  saved <- wait_for("document.body.innerText.includes('Key saved')", 30, installer)
  if (!saved) {
    cat("DEBUG notifications:", value("[...document.querySelectorAll('.shiny-notification')].map(e=>e.innerText).join(' || ')", installer), "\n")
    cat("DEBUG log tail:", value("(document.querySelector('pre')?.innerText||'').slice(-600)", installer), "\n")
    cat("DEBUG btn:", value("(()=>{const b=document.querySelector('#btn_key');return b?b.outerHTML.slice(0,200):'none'})()", installer), "\n")
  }
  record("installer reports Key saved", saved)
  record("temp ~/.bashrc now has the KIRO_API_KEY line",
         any(grepl("^export KIRO_API_KEY=", readLines(file.path(home, ".bashrc"), warn = FALSE))))

  # No reload of the addin page from here on.
  ok_ready <- wait_for("(()=>{const e=document.querySelector('[data-slot=aui_service_status]');return !e || e.dataset.status==='ready'})()", 90)
  record("addin proxy becomes ready by itself (no reload)", ok_ready,
         sprintf("(%.1fs after Save)", as.numeric(difftime(Sys.time(), t_save, units = "secs"))))
  record("installer page still connected", isTRUE(value(connected, installer)))

  stopifnot(wait_for("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30))
  click(".aui-lexical-input[contenteditable=true]")
  browser$Input$insertText(text = "Reply with exactly the word KIROOK and nothing else.")
  browser$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  browser$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  t0 <- Sys.time()
  record("real reply through Kiro without reloading",
         wait_for("[...document.querySelectorAll('[data-role=assistant]')].some(e=>e.innerText.includes('KIROOK'))", 180),
         sprintf("(%.1fs)", as.numeric(difftime(Sys.time(), t0, units = "secs"))))
  Sys.sleep(3)
  record("installer page still connected at the end", isTRUE(value(connected, installer)))
  record("no addin page errors", length(errors) == 0L)
  ok <- all(unlist(check))
  cat("NEW_USER_DONE", if (ok) "PASS" else "FAIL", "\n")
  if (!ok) stop("new-user key flow gate failed")
}
main()

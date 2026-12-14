#!/usr/bin/env Rscript
# Gate: the addin on the Kiro backend. Banner shows "Kiro proxy is ready", a real
# prompt gets a streamed reply through the kiro.rs proxy, Settings switches the
# backend to copilot-api (banner + file follow) and back to Kiro. Uses the user's
# Kiro subscription for one short prompt. Skips when claude-kiro is missing.
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()

main <- function() {
  launcher <- path.expand("~/.local/bin/claude-kiro")
  if (!file.exists(launcher)) { cat("KIRO_BACKEND_SKIPPED no claude-kiro\n"); return(invisible()) }
  root <- normalizePath("."); port <- httpuv::randomPort()
  work <- tempfile("kiro-backend-"); dir.create(work)
  backend_file <- file.path(work, "backend.json")
  app <- browser <- NULL
  cleanup <- make_verification_cleanup(function() browser, function() app, character())
  on.exit({ cleanup(); unlink(work, recursive = TRUE) }, add = TRUE)
  app <- callr::r_bg(function(root, env) {
    setwd(root); do.call(Sys.setenv, env)
    source("tests/verify/kiro_backend_app.R")
  }, args = list(root = root, env = list(
    AUI_REAL_HOME = path.expand("~"), AUI_HOME = file.path(work, "home"),
    AUI_BACKEND_FILE = backend_file, AUI_PROJECT = file.path(work, "project"),
    AUI_PORT = as.character(port))), supervise = TRUE, stdout = file.path(work, "app.log"), stderr = "2>&1")
  for (i in 1:600) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }
  browser <- ChromoteSession$new(width = 1100, height = 820)
  errors <- list()
  browser$Runtime$enable()
  browser$Runtime$exceptionThrown(callback_ = function(e) errors[[length(errors) + 1L]] <<- e$exceptionDetails$text)
  browser$Runtime$consoleAPICalled(callback_ = function(e) if (identical(e$type, "error")) errors[[length(errors) + 1L]] <<- e$args)
  value <- function(code) browser$Runtime$evaluate(code, returnByValue = TRUE)$result$value
  wait_for <- function(code, secs) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(value(code))) return(TRUE); Sys.sleep(0.2) }; FALSE }
  click <- function(sel) {
    p <- value(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return null;const r=e.getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2}})()", toJSON(sel, auto_unbox = TRUE)))
    if (is.null(p)) stop("missing ", sel)
    browser$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
    browser$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
  }
  status_text <- "(()=>{const e=document.querySelector('[data-slot=aui_service_status]');return e?e.dataset.status+'|'+e.innerText:''})()"
  check <- list()
  record <- function(name, ok, detail = "") { check[[name]] <<- isTRUE(ok); cat(sprintf("[%s] %s %s\n", if (isTRUE(ok)) "PASS" else "FAIL", name, detail)) }

  browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); browser$Page$loadEventFired()
  record("banner reports the Kiro proxy ready",
         wait_for(sprintf("%s.startsWith('ready|') && %s.includes('Kiro proxy is ready')", status_text, status_text), 90),
         value(status_text))

  # One real prompt through the proxy; the kiro.rs log of this host must grow.
  host <- sub("\\..*$", "", Sys.info()[["nodename"]])
  kiro_log <- path.expand(file.path("~/.local/opt/kiro-rs/hosts", host, "kiro-rs.log"))
  log_size <- function() if (file.exists(kiro_log)) file.size(kiro_log) else NA_real_
  before <- log_size()
  stopifnot(wait_for("!!document.querySelector('.aui-composer-input, [contenteditable=true]')", 30))
  click(".aui-composer-input, [contenteditable=true]")
  browser$Input$insertText(text = "Reply with exactly the word KIROOK and nothing else.")
  browser$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  browser$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  t0 <- Sys.time()
  ok <- wait_for("[...document.querySelectorAll('[data-role=assistant]')].some(e=>e.innerText.includes('KIROOK'))", 150)
  record("real reply via Kiro", ok, sprintf("(%.1fs)", as.numeric(difftime(Sys.time(), t0, units = "secs"))))
  record("request went through kiro.rs", isTRUE(log_size() > before), sprintf("(log %s -> %s bytes)", before, log_size()))
  log <- paste(readLines(file.path(work, "app.log"), warn = FALSE), collapse = "\n")
  record("no copilot-api fallback in log", !grepl("4141", log))

  # Settings: switch to copilot-api, then back to Kiro.
  click(".aui-sidebar-settings button[aria-label=Settings]")
  record("backend selector shows Kiro", wait_for("document.querySelector('[data-slot=aui_backend_select] select')?.value==='kiro'", 10))
  record("copilot auto-start hidden on Kiro", isTRUE(value("!document.querySelector('[data-slot=aui_copilot_auto_start]')")))
  set_backend <- function(v) value(sprintf("(()=>{const s=document.querySelector('[data-slot=aui_backend_select] select');const set=Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype,'value').set;set.call(s,'%s');s.dispatchEvent(new Event('change',{bubbles:true}));return s.value})()", v))
  set_backend("copilot")
  record("banner follows copilot-api", wait_for(sprintf("%s.includes('copilot-api')", status_text), 30), value(status_text))
  record("backend file says copilot", wait_for("true", 0.1) && identical(tryCatch(fromJSON(backend_file)$backend, error = function(e) ""), "copilot"))
  record("copilot auto-start visible", wait_for("!!document.querySelector('[data-slot=aui_copilot_auto_start]')", 10))
  set_backend("kiro")
  record("back to Kiro proxy ready", wait_for(sprintf("%s.includes('Kiro proxy is ready')", status_text), 60), value(status_text))
  record("backend file says kiro", identical(tryCatch(fromJSON(backend_file)$backend, error = function(e) ""), "kiro"))
  record("no page errors", length(errors) == 0L, if (length(errors)) substr(paste(unlist(errors), collapse = " | "), 1, 300) else "")
  ok <- all(unlist(check))
  cat("KIRO_BACKEND_DONE", if (ok) "PASS" else "FAIL", "\n")
  if (!ok) { cat(tail(strsplit(log, "\n")[[1]], 30), sep = "\n"); stop("Kiro backend gate failed") }
}
main()

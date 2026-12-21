#!/usr/bin/env Rscript
# Plan 191 polish — no blank line between a reasoning block and the tool card
# that follows it (same gap as tool card -> reasoning); reasoning before the
# answer text keeps its separation.
#   Rscript tests/verify/verify_reasoning_spacing.R
#   AUI_SHOTS=/tmp/plan191-shots Rscript tests/verify/verify_reasoning_spacing.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
root <- normalizePath(".")
port <- httpuv::randomPort()
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
app <- callr::r_bg(function(root, port) {
  setwd(root); suppressMessages(library(shiny))
  shiny::runApp("tests/verify/reasoning_spacing_app.R", host = "127.0.0.1", port = port,
                launch.browser = FALSE)
}, args = list(root = root, port = port), supervise = TRUE,
stdout = tempfile("rs-out-"), stderr = tempfile("rs-err-"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit(cleanup(), add = TRUE)
for (i in 1:200) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-60s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
b <- ChromoteSession$new(width = 900, height = 800)
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 15) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.1) }; FALSE }
b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30)
ev("document.querySelector('.aui-lexical-input[contenteditable=true]').focus()")
b$Input$insertText(text = "go")
b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
chk("turn finishes", waitf("document.body.innerText.includes('Done reading.')"))
Sys.sleep(0.8)
if (nzchar(shots)) writeBin(jsonlite::base64_dec(b$Page$captureScreenshot(format = "png")$data),
                            file.path(shots, "20-reasoning-spacing.png"))
g <- ev(paste0(
  "(()=>{const box=(sel,root=document)=>root.querySelector(sel)?.getBoundingClientRect();",
  "const tool=id=>box('[data-slot=tool-fallback-root]',document.querySelector('[data-message-id=tool-'+id+']'));",
  "const reasons=[...document.querySelectorAll('[data-slot=reasoning-root]')].map(e=>e.getBoundingClientRect());",
  "const text=box('[data-slot=aui_assistant-text]');",
  "const t1=tool('t1'),t2=tool('t2'),t3=tool('t3');",
  "if(!t1||!t2||!t3||reasons.length<3||!text)return null;",
  "return {reasonToTool:Math.round(t1.top-reasons[0].bottom),toolToTool:Math.round(t3.top-t2.bottom),",
  "toolToReason:Math.round(reasons[1].top-t1.bottom),reasonToText:Math.round(text.top-reasons[2].bottom)}})()"))
chk("layout measured", is.list(g), if (is.list(g)) jsonlite::toJSON(g, auto_unbox = TRUE) else "missing parts")
if (is.list(g)) {
  # Consecutive tool cards sit closer (one run of tool messages); the reasoning
  # block must be separated from a tool card the same way in both directions.
  chk("reasoning -> tool card gap equals tool card -> reasoning gap",
      abs(g$reasonToTool - g$toolToReason) <= 2 && g$reasonToTool <= 12,
      sprintf("(%s vs %s px; tool -> tool %s px)", g$reasonToTool, g$toolToReason, g$toolToTool))
  chk("reasoning -> answer text keeps its separation", g$reasonToText >= 12,
      sprintf("(%s px)", g$reasonToText))
}
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("REASONING_SPACING_DONE\n")

#!/usr/bin/env Rscript
# Screenshots of the Settings panel (Plan 191 polish) at sidebar widths, Kiro
# and copilot backends. Visual review only; no assertions beyond "opened".
#   AUI_SHOTS=/tmp/plan191-shots Rscript tests/verify/shoot_settings.R
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
root <- normalizePath(".")
shots <- Sys.getenv("AUI_SHOTS", tempfile("settings-shots-"))
dir.create(shots, recursive = TRUE, showWarnings = FALSE)
port <- httpuv::randomPort()
status_file <- tempfile("kiro-status-")
# AUI_SETTINGS_FIXTURE=full uses the settings UX fixture (every Claude option).
fixture <- Sys.getenv("AUI_SETTINGS_FIXTURE", "kiro")
app <- callr::r_bg(function(root, port, status_file, fixture) {
  setwd(root); Sys.setenv(AUI_KIRO_STATUS = "current", AUI_KIRO_STATUS_FILE = status_file,
                         AUI_TEST_DENSITY = "comfortable")
  file <- if (identical(fixture, "full")) "tests/verify/settings_ux_app.R" else "tests/verify/claude_kiro_notice_app.R"
  shiny::runApp(file, host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, port = port, status_file = status_file, fixture = fixture), supervise = TRUE)
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit(cleanup(), add = TRUE)
for (i in 1:200) { if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }
b <- ChromoteSession$new(width = 1100, height = 760)
b$Emulation$setDeviceMetricsOverride(width = as.integer(Sys.getenv("AUI_SHOT_WIDTH", "1100")), height = 760, deviceScaleFactor = 1, mobile = FALSE)
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 15) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.1) }; FALSE }
b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
waitf("!!document.querySelector('button[aria-label=Settings]')", 30)
shoot <- function(name) {
  ev("document.querySelector('[data-slot=aui_settings_body]')?.scrollTo(0,0)")
  r <- ev("(()=>{const d=document.querySelector('[data-slot=aui_settings_dialog]').getBoundingClientRect();return {x:d.left,y:d.top,w:d.width,h:d.height}})()")
  png <- b$Page$captureScreenshot(format = "png", clip = list(x = r$x, y = r$y, width = r$w, height = r$h, scale = 1))$data
  writeBin(jsonlite::base64_dec(png), file.path(shots, paste0(name, ".png")))
  cat("shot", name, round(r$w), "x", round(r$h), "\n")
}
ev("document.querySelector('button[aria-label=Settings]').click()")
cat("opened:", waitf("!!document.querySelector('[data-slot=aui_settings_dialog]')", 5), "\n")
shoot(paste0("30-settings-", fixture))
if (!identical(fixture, "full")) ev("(()=>{const s=document.querySelector('[data-slot=aui_backend_select] select');if(!s)return false;s.value='copilot';s.dispatchEvent(new Event('change',{bubbles:true}));return true})()")
Sys.sleep(1.5)
if (identical(fixture, "full")) {
  ev("document.querySelector('[data-slot=aui_settings_body]').scrollTo(0, 99999)")
  Sys.sleep(0.3)
  r <- ev("(()=>{const d=document.querySelector('[data-slot=aui_settings_dialog]').getBoundingClientRect();return {x:d.left,y:d.top,w:d.width,h:d.height}})()")
  png <- b$Page$captureScreenshot(format = "png", clip = list(x = r$x, y = r$y, width = r$w, height = r$h, scale = 1))$data
  writeBin(jsonlite::base64_dec(png), file.path(shots, "31-settings-full-bottom.png"))
} else shoot("31-settings-copilot")
cat("SETTINGS_SHOTS_DONE", shots, "\n")

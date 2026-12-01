#!/usr/bin/env Rscript
# Spec addin-backend-decoupling 2.1 remainder — browser gate with the REAL kiro-cli.
# Launches the real "Kiro Chat" shell (`.claude_chat_app(backend = "kiro")`) from the
# INSTALLED package with a live R console server (so run_r + output review + AskUserForm
# are injected exactly as in the Background Job), sends ONE real prompt asking Kiro to
# run 1+1 with run_r, approves the run_r permission card and the output review in the
# browser, and checks the tool card settles with "[1] 2", the reply streams and there
# are 0 console/window errors. Uses one Kiro model request. Isolated HOME for the
# addin's own files; kiro-cli runs through a wrapper with the real HOME (sign-in).
# Opt-in: AUI_ALLOW_REAL_KIRO=1 Rscript tests/verify/verify_kiro_addin_real.R (after R CMD INSTALL .)
if (!identical(Sys.getenv("AUI_ALLOW_REAL_KIRO"), "1")) {
  cat("SKIP: set AUI_ALLOW_REAL_KIRO=1 (uses one real Kiro request)\n"); quit(save = "no")
}
real_kiro <- Sys.which("kiro-cli")
if (!nzchar(real_kiro)) { cat("SKIP: kiro-cli is not on PATH\n"); quit(save = "no") }
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
repo <- normalizePath(Sys.getenv("AUI_REPO", "."), mustWork = TRUE)
source(file.path(repo, "tests", "verify", "window_error_capture.R"))
source(file.path(repo, "tests", "verify", "owned_process_cleanup.R"))
register_owned_process_cleanup()
port <- as.integer(Sys.getenv("AUI_KIRO_REAL_PORT", "9587"))

root <- tempfile("aui-kiro-real-")
home <- file.path(root, "home"); bin <- file.path(root, "bin"); project <- file.path(root, "proj")
for (d in c(home, bin, project)) dir.create(d, recursive = TRUE)
project <- normalizePath(project)
writeLines(c("#!/bin/sh",
             sprintf("HOME=%s; export HOME", shQuote(path.expand("~"))),
             sprintf("exec %s \"$@\"", shQuote(normalizePath(real_kiro)))),
           file.path(bin, "kiro-cli"))
Sys.chmod(file.path(bin, "kiro-cli"), "0755")

out <- file.path(root, "app.out"); err <- file.path(root, "app.err")
app <- callr::r_bg(function(project, port, home, bin) {
  Sys.setenv(HOME = home, PATH = paste(bin, Sys.getenv("PATH"), sep = ":"),
             SHINYASSISTANTUI_KIRO_SESSIONS_DIR = file.path(home, "kiro-sessions"))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
  ns <- asNamespace("shinyAssistantUI")
  console_url <- paste0("ipc://", tempfile("kiro-real-console-", fileext = ".sock"))
  stopifnot(isTRUE(ns$.addin_start_r_console_server(console_url, echo = FALSE)))
  app <- ns$.claude_chat_app(project, prewarm = FALSE, backend = "kiro", console_url = console_url)
  shiny::runApp(app, host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(project = project, port = port, home = home, bin = bin), stdout = out, stderr = err)
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
for (i in 1:240) {
  if (!app$is_alive()) break
  if (file.exists(err) && any(grepl("Listening on", readLines(err, warn = FALSE)))) break
  Sys.sleep(0.25)
}
if (!app$is_alive()) { cat(tail(readLines(err, warn = FALSE), 30), sep = "\n"); stop("app failed to boot") }

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-56s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
chromote::set_chrome_args(unique(c(chromote::default_chrome_args(),
                                   "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
b <- ChromoteSession$new(width = 1100, height = 900)
console_errors <- character()
b$Runtime$enable()
b$Runtime$consoleAPICalled(callback_ = function(m) {
  if (identical(m$type, "error")) console_errors <<- c(console_errors, substr(paste(unlist(lapply(m$args, `[[`, "value")), collapse = " "), 1, 200))
})
b$Runtime$exceptionThrown(callback_ = function(m) console_errors <<- c(console_errors, paste("exception:", m$exceptionDetails$text)))
window_errors <- capture_browser_window_errors(b, stage = function() "kiro-real")
val <- function(js) {
  r <- b$Runtime$evaluate(js, returnByValue = TRUE)
  if (!is.null(r$exceptionDetails)) stop(r$exceptionDetails$text)
  r$result$value
}
waitf <- function(js, timeout = 30, interval = 0.2) {
  deadline <- Sys.time() + timeout
  repeat {
    if (isTRUE(tryCatch(val(js), error = function(e) FALSE))) return(TRUE)
    if (Sys.time() >= deadline) return(FALSE)
    Sys.sleep(interval)
  }
}
click_sel <- function(sel) {
  p <- val(sprintf(paste0("(function(){const e=document.querySelector(%s);if(!e)return null;",
    "e.scrollIntoView({block:'center'});const r=e.getBoundingClientRect();",
    "return JSON.stringify({x:r.left+Math.min(20,r.width/2),y:r.top+r.height/2})})()"), toJSON(sel, auto_unbox = TRUE)))
  if (is.null(p)) return(FALSE)
  p <- fromJSON(p)
  b$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
  b$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
  TRUE
}
composer <- ".aui-lexical-input[contenteditable='true']"
running_js <- "!!document.querySelector('[aria-label=\"Stop generating\"]')"

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
chk("page mounts (composer present)", waitf(sprintf("!!document.querySelector(%s)", toJSON(composer, auto_unbox = TRUE)), 40))
click_sel(composer); Sys.sleep(0.3)
b$Input$insertText(text = Sys.getenv("AUI_KIRO_REAL_PROMPT", "Load the run_r tool from the r_session MCP server, then use run_r to compute 1+1 and tell me the result.")); Sys.sleep(0.3)
b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
chk("run starts", waitf(running_js, 20))

# Drive the turn: approve run_r permission cards (deny any other tool), approve run_r
# output review. Returns a log of actions.
act_js <- paste0(
  "(function(){const acts=[];",
  "for(const card of document.querySelectorAll('.aui-shiny-tool')){",
  " const bs=Array.from(card.querySelectorAll('.aui-shiny-approval button:not([disabled])'));",
  " if(!bs.length)continue; const t=card.innerText; const runr=/run_r/.test(t);",
  " const b=runr?bs.find(x=>!/deny|reject|no\\b|tell/i.test(x.textContent)):bs.find(x=>/deny|reject/i.test(x.textContent));",
  " if(b){b.click();acts.push((runr?'approve:':'deny:')+t.split('\\n')[0].slice(0,60));}}",
  "const r=document.querySelector('[data-run-r-review-action=approve]:not([disabled])');",
  "if(r){const code=document.querySelector('[data-run-r-review-code]')?.innerText||'';",
  " const text=document.querySelector('[data-run-r-review-text]')?.value||'';",
  " r.click();acts.push('review-approve code='+code.slice(0,40)+' text='+text.slice(0,40));}",
  "return JSON.stringify(acts)})()")
actions <- character()
deadline <- Sys.time() + 240
repeat {
  a <- tryCatch(fromJSON(val(act_js)), error = function(e) character())
  if (length(a)) { actions <- c(actions, a); cat("  action:", a, sep = "\n    ") }
  if (!isTRUE(val(running_js)) || Sys.time() > deadline) break
  Sys.sleep(0.4)
}
chk("run finished within budget", !isTRUE(val(running_js)))
chk("run_r permission approved in the UI", any(grepl("^approve:", actions)), paste(actions, collapse = " | "))
chk("run_r output review shown + approved", any(grepl("^review-approve", actions)))
chk("review showed the evaluated output [1] 2", any(grepl("review-approve.*\\[1\\] 2", actions)))
chk("approval recorded (approved)", isTRUE(val("!!document.querySelector('[data-approval-result=\"approved\"]')")))
settled_js <- paste0("(function(){",
  "if(document.querySelector('[data-slot=tool-fallback-trigger][data-status=running]'))return false;",
  "if(document.querySelector('.aui-shiny-tool .animate-spin'))return false;",
  "return !document.querySelector('.aui-shiny-approval button:not([disabled])')})()")
chk("tool cards settled", waitf(settled_js, 10))
card <- val(paste0("(function(){const c=Array.from(document.querySelectorAll('.aui-shiny-tool')).find(x=>/run_r/.test(x.innerText));",
                   "return c?c.innerText.replace(/\\s+/g,' ').slice(0,300):null})()"))
chk("run_r tool card present", !is.null(card), substr(card %||% "", 1, 120))
# Result may sit in a collapsed body; check the card's full textContent.
card_full <- val(paste0("(function(){const c=Array.from(document.querySelectorAll('.aui-shiny-tool')).find(x=>/run_r/.test(x.innerText));",
                        "return c?c.textContent:''})()"))
chk("run_r tool card carries the result [1] 2", grepl("[1] 2", card_full, fixed = TRUE))
reply <- val(paste0("(function(){const ms=document.querySelectorAll('[data-role=assistant], .aui-assistant-message-root');",
                    "return ms.length?ms[ms.length-1].innerText.slice(-300):document.body.innerText.slice(-300)})()"))
chk("assistant reply streamed and mentions 2", grepl("2", reply), gsub("\\s+", " ", substr(reply, 1, 160)))
Sys.sleep(0.5)
chk("0 console errors / exceptions", length(console_errors) == 0L, paste(unique(console_errors), collapse = " || "))
chk("0 window errors", length(window_errors()) == 0L, as.character(length(window_errors())))
chk("app still alive", app$is_alive())
app_err_tail <- tail(readLines(err, warn = FALSE), 40)
cleanup()
unlink(root, recursive = TRUE, force = TRUE)
if (length(fail)) { cat(gsub("https?://[^ \"]+", "<url>", app_err_tail), sep = "\n"); stop("FAILED: ", paste(fail, collapse = ", ")) }
cat("KIRO_REAL_TOOL_VERIFY_DONE\n")

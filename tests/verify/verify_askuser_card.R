# 0.5.8.9059 gate: the answered AskUserQuestion card stays open, checks the chosen
# answers, shows Other text and notes in the card, and replaces the raw result with
# a one-line note only when declined / failed / different (live and history).
# Usage: AUI_VERIFY_LIB=<lib with the build> Rscript tests/verify/verify_askuser_card.R
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")  # keep R children away from the user's RStudio
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x

project <- aui_source_root()
lib <- Sys.getenv("AUI_VERIFY_LIB", .libPaths()[1])
port <- as.integer(Sys.getenv("AUI_VERIFY_PORT", httpuv::randomPort(min = 20000L, max = 40000L)))
work <- tempfile("aui-askuser-card-")
dir.create(file.path(work, "home"), recursive = TRUE)
out_log <- file.path(work, "app.out")
err_log <- file.path(work, "app.err")
failures <- character()
chk <- function(name, cond, detail = "") {
  ok <- isTRUE(cond); cat(sprintf("[%s] %-58s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) failures <<- c(failures, name); invisible(ok)
}

app <- callr::r_bg(function(project, port, lib) {
  .libPaths(c(lib, .libPaths()))
  setwd(project)
  cat("installed=", find.package("shinyAssistantUI"), "\n", sep = "")
  shiny::runApp("tests/verify/askuser_card_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(project = project, port = port, lib = lib), stdout = out_log, stderr = err_log,
env = c(callr::rcmd_safe_env(), HOME = file.path(work, "home"),
        SHINYASSISTANTUI_HOME = file.path(work, "home", ".shinyassistantui")),
supervise = TRUE)
on.exit({
  try(if (app$is_alive()) app$kill_tree(), silent = TRUE)
  try(app$wait(timeout = 5000L), silent = TRUE)
}, add = TRUE)
deadline <- Sys.time() + 40
repeat {
  if (!app$is_alive() || Sys.time() > deadline) break
  if (file.exists(err_log) && any(grepl("Listening on", readLines(err_log, warn = FALSE)))) break
  Sys.sleep(0.25)
}
if (!app$is_alive() || !any(grepl("Listening on", readLines(err_log, warn = FALSE)))) {
  cat(tail(readLines(err_log, warn = FALSE), 20), sep = "\n"); stop("boot failed")
}
chk("fixture uses the build under test",
    any(grepl(paste0("installed=", normalizePath(lib), "/shinyAssistantUI"),
              readLines(out_log, warn = FALSE), fixed = TRUE)),
    paste(grep("^installed=", readLines(out_log, warn = FALSE), value = TRUE), collapse = " | "))

chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
browser <- ChromoteSession$new(width = 760, height = 1000)
chrome_process <- browser$parent$get_browser()$get_process()
on.exit({
  try(browser$close(), silent = TRUE)
  try(browser$parent$close(), silent = TRUE)
  try(if (chrome_process$is_alive()) chrome_process$kill_tree(), silent = TRUE)
  try(chrome_process$wait(timeout = 10000L), silent = TRUE)
}, add = TRUE)
console_errors <- character()
browser$Runtime$enable()
browser$Runtime$consoleAPICalled(callback_ = function(m) if (identical(m$type, "error")) console_errors <<- c(console_errors, "err"))
browser$Runtime$exceptionThrown(callback_ = function(m) console_errors <<- c(console_errors, "exc"))
value <- function(s) { r <- browser$Runtime$evaluate(s, returnByValue = TRUE); if (!is.null(r$exceptionDetails)) stop(r$exceptionDetails$text); r$result$value }
wait_for <- function(s, t = 15, i = 0.05) { d <- Sys.time() + t; repeat { if (isTRUE(tryCatch(value(s), error = function(e) FALSE))) return(TRUE); if (Sys.time() >= d) return(FALSE); Sys.sleep(i) } }
q <- function(x) jsonlite::toJSON(x, auto_unbox = TRUE)
click_at <- function(js_rect) {
  j <- value(js_rect); if (is.null(j)) return(FALSE); p <- fromJSON(j)
  browser$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
  browser$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L); TRUE
}
rect_of <- function(sel) sprintf("(function(){const e=document.querySelector(%s);if(!e)return null;e.scrollIntoView({block:'center'});const r=e.getBoundingClientRect();return JSON.stringify({x:r.left+r.width/2,y:r.top+r.height/2})})()", q(sel))
click_sel <- function(sel) click_at(rect_of(sel))
jclick <- function(sel) value(sprintf("(function(){var e=document.querySelector(%s);if(!e)return false;e.click();return true;})()", q(sel)))
press_enter <- function() {
  browser$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  browser$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
send <- function(text) {
  click_sel(".aui-lexical-input[contenteditable='true']"); Sys.sleep(0.3)
  browser$Input$insertText(text = text); Sys.sleep(0.2); invisible(press_enter())
}
click_thread <- function(label) click_at(sprintf(
  "(function(){const e=Array.from(document.querySelectorAll('[data-slot=aui_thread-list-item]')).find(x=>(x.innerText||'').includes(%s));if(!e)return null;const r=e.getBoundingClientRect();return JSON.stringify({x:r.left+20,y:r.top+r.height/2})})()",
  q(label)))
# The card under test is the last AskUserQuestion card on the page.
CARD <- "Array.from(document.querySelectorAll('.aui-shiny-tool[data-tool-name=AskUserQuestion]')).pop()"
card_js <- function(body) value(sprintf("(function(){const c=%s;if(!c)return null;%s})()", CARD, body))
card_state <- function() fromJSON(card_js(paste0(
  "const t=c.querySelector('[data-slot=tool-fallback-trigger]');",
  "const sel=Array.from(c.querySelectorAll('[data-question-option][data-question-selected=true]')).map(e=>e.getAttribute('data-question-option'));",
  "const other=Array.from(c.querySelectorAll('[data-question-option-other]')).map(e=>e.innerText.replace(/\\s+/g,' ').trim());",
  "const note=c.querySelector('[data-ask-result-note]');",
  "return JSON.stringify({open:t&&t.getAttribute('aria-expanded'),sel:sel,checks:c.querySelectorAll('[data-question-check]').length,",
  "other:other,notes:(c.querySelector('[data-question-notes]')||{}).innerText||'',",
  "note:note?note.innerText:null,noteKind:note?note.getAttribute('data-ask-result-note'):null,",
  "rawResult:!!c.querySelector('.aui-shiny-tool-result'),decision:!!c.querySelector('[data-approval-result]'),",
  "form:!!c.querySelector('[data-slot=ask-user-question]'),answerLine:!!c.querySelector('[data-question-answer]')});")))

browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); browser$Page$loadEventFired()
chk("widget mounted", wait_for("!!document.querySelector('.aui-root')", 20))

# --- live: answer with Other text + multi-select -------------------------------
send("go")
chk("live question form rendered", wait_for("!!document.querySelector('[data-slot=ask-user-question]')", 15))
invisible(jclick("[data-ask-option='Blue'] input")); Sys.sleep(0.1)
invisible(jclick("[data-ask-option='R'] input")); Sys.sleep(0.1)
invisible(jclick("[data-ask-option='Go'] input")); Sys.sleep(0.1)
invisible(value("document.querySelector('[data-ask-custom=\"1\"]').focus(); true"))
invisible(browser$Input$insertText(text = "Rust")); Sys.sleep(0.15)
invisible(jclick("[data-ask-submit]"))
chk("live reply finished", wait_for("document.body.innerText.includes('LIVE_DONE')", 15))
chk("live result arrived (form gone)", wait_for(sprintf("(function(){const c=%s;return !!c && !c.querySelector('[data-slot=ask-user-question]')})()", CARD), 8))
Sys.sleep(0.4)
s <- card_state()
chk("live: card stays open after answering", identical(s$open, "true"), s$open)
chk("live: chosen options selected with a check",
    setequal(s$sel, c("Blue", "R", "Go")) && s$checks == 4L, paste(paste(s$sel, collapse = ","), s$checks))
chk("live: Other text shown as a checked row", identical(s$other, "\u2611 Other: Rust \u2713") ||
      any(grepl("Other: Rust", s$other, fixed = TRUE)), paste(s$other, collapse = " | "))
chk("live: notes from the result shown in the card", grepl("match the logo", s$notes, fixed = TRUE), s$notes)
chk("live: no raw result block and no note", !isTRUE(s$rawResult) && is.null(s$note))
chk("live: no separate Approved line", !isTRUE(s$decision))

# --- live: decline ----------------------------------------------------------------
send("decline")
chk("second question form rendered", wait_for(sprintf("(function(){const c=%s;return !!c && !!c.querySelector('[data-slot=ask-user-question]')})()", CARD), 15))
invisible(value(sprintf("(function(){const c=%s;const b=Array.from(c.querySelectorAll('button')).find(x=>x.innerText.trim()==='Skip');if(b)b.click();return !!b})()", CARD)))
chk("declined result arrived", wait_for(sprintf("(function(){const c=%s;return !!c && !!c.querySelector('[data-ask-result-note]')})()", CARD), 15))
s <- card_state()
chk("live decline: card open, one Declined line, no raw result",
    identical(s$open, "true") && identical(s$note, "Declined") && !isTRUE(s$rawResult) && s$checks == 0L,
    paste(s$open, s$note, s$rawResult, s$checks))

# --- history ----------------------------------------------------------------------
open_history <- function(label, id) {
  chk(paste("opened", label), click_thread(label))
  chk(paste(label, "loaded"), wait_for(sprintf("document.body.innerText.includes(%s)", q(paste("LOADED", id))), 10))
  Sys.sleep(0.4)
  card_state()
}
s <- open_history("Hist text", "h-text")
chk("history text: open by default, answers from result text checked",
    identical(s$open, "true") && setequal(s$sel, c("Red", "Python", "Go")) && s$checks == 3L,
    paste(s$open, paste(s$sel, collapse = ","), s$checks))
chk("history text: no raw result, no note, no form, no Answer line",
    !isTRUE(s$rawResult) && is.null(s$note) && !isTRUE(s$form) && !isTRUE(s$answerLine))

s <- open_history("Hist declined", "h-declined")
chk("history declined: open, Declined note, no raw result",
    identical(s$open, "true") && identical(s$note, "Declined") && !isTRUE(s$rawResult) && !isTRUE(s$decision),
    paste(s$open, s$note, s$rawResult))

s <- open_history("Hist differs", "h-differs")
chk("history differs: shown answer kept, one-line differs note",
    identical(s$sel, "Blue") && identical(s$noteKind, "differs") && grepl("Color: Red", s$note %||% "", fixed = TRUE),
    paste(paste(s$sel, collapse = ","), s$note))

s <- open_history("Hist other", "h-other")
chk("history other: Other rows, notes and R checked",
    "R" %in% s$sel && any(grepl("Other: Teal", s$other, fixed = TRUE)) &&
      any(grepl("Other: Rust", s$other, fixed = TRUE)) && grepl("darker please", s$notes, fixed = TRUE) &&
      is.null(s$note) && !isTRUE(s$rawResult),
    paste(paste(s$other, collapse = " | "), s$notes))

chk("no browser console errors", length(console_errors) == 0,
    if (length(console_errors)) paste(utils::head(console_errors, 3), collapse = " | ") else "0 errors")
try(browser$close(), silent = TRUE)
try(browser$parent$close(), silent = TRUE)
try(if (chrome_process$is_alive()) chrome_process$kill_tree(), silent = TRUE)
try(chrome_process$wait(timeout = 10000L), silent = TRUE)
try(if (app$is_alive()) app$kill_tree(), silent = TRUE)
try(app$wait(timeout = 5000L), silent = TRUE)
chk("app and browser exited", !app$is_alive() && !chrome_process$is_alive())
if (length(failures)) stop("verification failed: ", paste(failures, collapse = ", "))
cat("ASKUSER_CARD_VERIFY_DONE\n")

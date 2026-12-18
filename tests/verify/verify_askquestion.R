# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")  # keep R children away from the user's RStudio
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x
owned_children <- function() {
  path <- sprintf("/proc/%d/task/%d/children", Sys.getpid(), Sys.getpid())
  if (!file.exists(path)) return(integer())
  scan(path, what = integer(), quiet = TRUE)
}
cleanup_owned_supervisors <- function() {
  pids <- owned_children()
  pids <- pids[vapply(pids, function(pid) {
    path <- sprintf("/proc/%d/comm", pid)
    value <- if (file.exists(path)) tryCatch(readLines(path, n = 1L, warn = FALSE), error = function(e) "") else ""
    length(value) && identical(value[[1L]], "supervisor")
  }, logical(1))]
  for (pid in pids) try(tools::pskill(pid, tools::SIGTERM), silent = TRUE)
  deadline <- Sys.time() + 2
  while (length(intersect(owned_children(), pids)) && Sys.time() < deadline) Sys.sleep(0.05)
  for (pid in intersect(owned_children(), pids)) try(tools::pskill(pid, tools::SIGKILL), silent = TRUE)
  deadline <- Sys.time() + 2
  while (length(owned_children()) && Sys.time() < deadline) Sys.sleep(0.05)
  length(owned_children())
}
project <- aui_source_root()
home_library <- Sys.getenv("AUI_VERIFY_LIB", .libPaths()[1])
port <- 9633L
unlink(c("/tmp/aui-ask.out", "/tmp/aui-ask.err"))
failures <- character()
chk <- function(name, cond, detail = "") {
  ok <- isTRUE(cond); cat(sprintf("[%s] %-52s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) failures <<- c(failures, name); invisible(ok)
}
app <- callr::r_bg(function(project, port, home_library) {
  .libPaths(c(home_library, .libPaths()))
  setwd(project); suppressPackageStartupMessages(library(shiny))
  cat("installed=", find.package("shinyAssistantUI"), "\n", sep = "")
  shiny::runApp("tests/verify/askquestion_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(project = project, port = port, home_library = home_library), stdout = "/tmp/aui-ask.out", stderr = "/tmp/aui-ask.err", supervise = FALSE)
on.exit({
  try(if (app$is_alive()) app$kill_tree(), silent = TRUE)
  try(app$wait(timeout = 5000L), silent = TRUE)
}, add = TRUE)
for (i in seq_len(100)) { if (!app$is_alive()) break; if (file.exists("/tmp/aui-ask.err") && any(grepl("Listening on", readLines("/tmp/aui-ask.err", warn = FALSE)))) break; Sys.sleep(0.25) }
if (!app$is_alive()) { cat(tail(readLines("/tmp/aui-ask.err", warn = FALSE), 20), sep = "\n"); stop("boot failed") }

chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
browser <- ChromoteSession$new(width = 720, height = 900)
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
click_sel <- function(sel) {
  j <- value(sprintf("(function(){const e=document.querySelector(%s);if(!e)return null;const r=e.getBoundingClientRect();return JSON.stringify({x:r.left+r.width/2,y:r.top+r.height/2})})()", jsonlite::toJSON(sel, auto_unbox = TRUE)))
  if (is.null(j)) return(FALSE); p <- fromJSON(j)
  browser$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
  browser$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L); TRUE
}
press_key <- function(key, code, vk) {
  browser$Input$dispatchKeyEvent(type = "keyDown", key = key, code = code, windowsVirtualKeyCode = vk)
  browser$Input$dispatchKeyEvent(type = "keyUp",   key = key, code = code, windowsVirtualKeyCode = vk)
}

browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); browser$Page$loadEventFired()
chk("widget mounted", wait_for("!!document.querySelector('.aui-root')", 15))
value("window.__askInvalidSeen=!!document.querySelector('[data-ask-questions-invalid]');window.__askInvalidObserver=new MutationObserver(()=>{if(document.querySelector('[data-ask-questions-invalid]'))window.__askInvalidSeen=true});window.__askInvalidObserver.observe(document.documentElement,{childList:true,subtree:true});true")
click_sel(".aui-lexical-input[contenteditable='true']"); Sys.sleep(0.35)
browser$Input$insertText(text = "go"); Sys.sleep(0.25)
press_key("Enter", "Enter", 13L); Sys.sleep(0.3)

chk("streamed AskUserQuestion card rendered", wait_for("!!document.querySelector('[data-slot=\"ask-user-question\"]')", 15))
chk("no invalid AskUserQuestion warning was ever inserted",
    isTRUE(value("window.__askInvalidSeen===false && !document.querySelector('[data-ask-questions-invalid]')")))
app_stdout <- if (file.exists("/tmp/aui-ask.out")) readLines("/tmp/aui-ask.out", warn = FALSE) else character()
chk("fixture uses Home installed package",
    any(grepl(paste0("installed=", home_library, "/shinyAssistantUI"), app_stdout, fixed = TRUE)),
    paste(grep("^installed=", app_stdout, value = TRUE), collapse = " | "))
chk("two questions rendered", isTRUE(value("document.querySelectorAll('[data-ask-question]').length===2")),
    value("document.querySelectorAll('[data-ask-question]').length+''"))
click_thread <- function(label) {
  j <- value(sprintf(
    "(function(){const e=Array.from(document.querySelectorAll('[data-slot=aui_thread-list-item]')).find(x=>(x.innerText||'').includes(%s));if(!e)return null;const r=e.getBoundingClientRect();return JSON.stringify({x:r.left+20,y:r.top+r.height/2})})()",
    jsonlite::toJSON(label, auto_unbox = TRUE)
  ))
  if (is.null(j)) return(FALSE)
  p <- fromJSON(j)
  browser$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
  browser$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
  TRUE
}
chk("options rendered (Red/Blue/R/Python)",
    isTRUE(value("['Red','Blue','R','Python'].every(l => !!document.querySelector('[data-ask-option=\"'+l+'\"]'))")))
if (!isTRUE(value("document.querySelector('[data-slot=tool-fallback-trigger]')?.getAttribute('aria-expanded') === 'true'"))) {
  value("(function(){const e=document.querySelector('[data-slot=tool-fallback-trigger]');if(!e)return false;e.click();return true;})()")
  wait_for("document.querySelector('[data-slot=tool-fallback-trigger]')?.getAttribute('aria-expanded') === 'true'", 4)
}
chk("option preview renders multiline text without creating an iframe",
    isTRUE(value("(function(){const p=document.querySelector('[data-ask-option-preview=Red]');return !!p && p.innerText.includes('red swatch') && p.innerText.includes('<iframe src=/PRIVATE') && !p.querySelector('iframe');})()")))

chk("tool args use readable questions view (not JSON)",
    isTRUE(value("!!document.querySelector('[data-arg-view=\"questions\"]') && !document.querySelector('[data-args-format=\"json\"]') && document.querySelector('[data-arg-view=\"questions\"]').innerText.includes('Single choice') && document.querySelector('[data-arg-view=\"questions\"]').innerText.includes('Multiple choice')")))

# BUG回归：单选先 Blue 再输入 Teal → Other 必须接管；多选 R + SQL 可叠加。
jclick <- function(sel) value(sprintf("(function(){var e=document.querySelector(%s);if(!e)return false;e.click();return true;})()", jsonlite::toJSON(sel, auto_unbox = TRUE)))
jclick("[data-ask-option='Blue'] input"); Sys.sleep(0.15)
value("document.querySelector('[data-ask-custom=\"0\"]').focus(); true")
browser$Input$insertText(text = "Teal"); Sys.sleep(0.15)
jclick("[data-ask-option='R'] input"); Sys.sleep(0.15)
value("document.querySelector('[data-ask-custom=\"1\"]').focus(); true")
browser$Input$insertText(text = "SQL"); Sys.sleep(0.15)
chk("single Other becomes selected and old Blue is cleared",
    isTRUE(value("document.querySelector('[data-ask-custom-selector=\"0\"]').checked && !document.querySelector('[data-ask-option=\"Blue\"] input').checked")))
chk("multi Other is checked alongside R",
    isTRUE(value("document.querySelector('[data-ask-custom-selector=\"1\"]').checked && document.querySelector('[data-ask-option=\"R\"] input').checked")))
jclick("[data-ask-submit]")
chk("answers round-trip: custom overrides single; multi includes custom",
    wait_for("(function(){var t=document.getElementById('decision')?.textContent||'';return t.includes('\\\"Fav color?\\\":\\\"Teal\\\"') && t.includes('\\\"Which langs?\\\":[\\\"R\\\",\\\"SQL\\\"]');})()", 12),
    value("document.getElementById('decision')?.textContent"))
if (!isTRUE(value("document.querySelector('button[aria-label=\"Used tool: AskUserQuestion\"]')?.getAttribute('aria-expanded') === 'true'"))) {
  jclick("button[aria-label='Used tool: AskUserQuestion']")
  wait_for("document.querySelector('button[aria-label=\"Used tool: AskUserQuestion\"]')?.getAttribute('aria-expanded') === 'true'", 4)
}

chk("live tool record keeps submitted option selected", wait_for(
    "!!document.querySelector('[data-question-option=R][data-question-selected=true]') && !document.querySelector('[data-slot=ask-user-question]')", 8))
chk("live tool record keeps custom and multiple answers", isTRUE(value(
    "(function(){const v=document.querySelector('[data-arg-view=questions]');return !!v&&v.innerText.includes('Other: Teal')&&v.innerText.includes('Other: SQL')&&v.querySelector('[data-question-option=R]')?.innerText.includes('☑')&&!!v.querySelector('[data-question-option=R] [data-question-check]')})()"
)))
chk("long Ask result scrolls inside shared result viewport", wait_for(
    "(function(){const v=document.querySelector('[data-slot=tool-result-scroll]');if(!v)return false;const r=v.getBoundingClientRect(),c=getComputedStyle(v);return c.overflowY==='auto'&&r.height<=385&&v.scrollHeight>v.clientHeight&&(v.textContent||'').includes('answer result line 160')})()", 8))

# session-load / 历史完成态：answers必须保留在结构化视图，不能恢复审批表单。
chk("clicked AskUserQuestion history thread", click_thread("Ask history"))
chk("historical AskUserQuestion loaded", wait_for(
    "document.body.innerText.includes('Historical answers restored')", 8))
if (!isTRUE(value("document.querySelector('[data-slot=tool-fallback-trigger]')?.getAttribute('aria-expanded') === 'true'"))) {
  value("(function(){const e=document.querySelector('[data-slot=tool-fallback-trigger]');if(!e)return false;e.click();return true;})()")
  wait_for("document.querySelector('[data-slot=tool-fallback-trigger]')?.getAttribute('aria-expanded') === 'true'", 4)
}
chk("history keeps structured questions and submitted answers",
    isTRUE(value("(function(){const v=document.querySelector('[data-arg-view=questions]');return !!v && !document.querySelector('[data-args-format=json]') && v.innerText.includes('Other: Teal') && v.innerText.includes('Other: SQL');})()")))
chk("history marks the corresponding option selected",
    isTRUE(value("document.querySelector('[data-arg-view=questions] [data-question-option=R]')?.getAttribute('data-question-selected')==='true' && document.querySelector('[data-arg-view=questions] [data-question-option=R]')?.innerText.includes('☑')")))
chk("history does not restore interactive question form",
    isTRUE(value("!document.querySelector('[data-slot=ask-user-question]')")))
# 0.5.8.9059: the checked answers stand for the approval; no separate Approved line.
chk("history shows the answers checked instead of an Approved line",
    isTRUE(value("!document.querySelector('[data-approval-result]') && !!document.querySelector('[data-arg-view=questions] [data-question-option=R] [data-question-check]')")))

chk("no invalid AskUserQuestion warning appeared through history restore",
    isTRUE(value("window.__askInvalidSeen===false && !document.querySelector('[data-ask-questions-invalid]')")))
chk("no browser console errors", length(console_errors) == 0, if (length(console_errors)) paste(utils::head(console_errors, 3), collapse = " | ") else "0 errors")
try(browser$close(), silent = TRUE)
try(browser$parent$close(), silent = TRUE)
try(if (chrome_process$is_alive()) chrome_process$kill_tree(), silent = TRUE)
try(chrome_process$wait(timeout = 10000L), silent = TRUE)
try(if (app$is_alive()) app$kill_tree(), silent = TRUE)
try(app$wait(timeout = 5000L), silent = TRUE)
remaining_children <- cleanup_owned_supervisors()
chk("owned browser/app descendants exit", identical(remaining_children, 0L), remaining_children)
if (length(failures)) stop("verification failed: ", paste(failures, collapse = ", "))
cat("ASKQUESTION_VERIFY_DONE\n")

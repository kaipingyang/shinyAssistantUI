#!/usr/bin/env Rscript
# LOCAL-004 (0.5.7.9050): tool kind icons in light tiles tinted by kind, a spinner
# in the tile while the tool runs, a red corner dot when it failed; and the tool
# card / thinking panels open and close by animating their measured height frame
# by frame (the old keyframes animated from `auto` and jumped half-way).
#   Rscript tests/verify/verify_tool_tile_collapse.R
#   AUI_SHOTS=/tmp/aui-9050-shots R_LIBS=/tmp/aui-9050-lib Rscript tests/verify/verify_tool_tile_collapse.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
root <- normalizePath(".")
port <- httpuv::randomPort()
home <- tempfile("aui-tile-home-"); dir.create(home)
app <- callr::r_bg(function(root, port) {
  setwd(root); suppressMessages(library(shiny))
  cat("PKG", find.package("shinyAssistantUI"), as.character(utils::packageVersion("shinyAssistantUI")), "\n")
  shiny::runApp("tests/verify/tool_tile_collapse_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, port = port), supervise = TRUE,
   env = c(callr::rcmd_safe_env(), HOME = home, SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"),
           R_LIBS = Sys.getenv("R_LIBS"), R_LIBS_USER = Sys.getenv("R_LIBS_USER", .libPaths()[[1]])))
for (i in 1:300) {
  if (!app$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE },
                                  error = function(e) FALSE)) break
  Sys.sleep(0.1)
}
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit({ cleanup(); unlink(home, recursive = TRUE) }, add = TRUE)
cat(grep("^PKG", app$read_output_lines(), value = TRUE), sep = "\n")

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-66s %s\n", if (ok) "PASS" else "FAIL", name, paste(detail, collapse = " ")))
  if (!ok) fail <<- c(fail, name)
}
b <- ChromoteSession$new(width = 1000, height = 900)
errs <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, "exception"))
ev <- function(js, await = FALSE) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE, awaitPromise = await)$result$value,
                                           error = function(e) NULL)
waitf <- function(js, secs = 15) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.15) }; FALSE }
shot <- function(name) if (nzchar(shots)) writeBin(
  jsonlite::base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
send <- function(text, done = NULL) {
  ev("(()=>{const e=document.querySelector('.aui-lexical-input[contenteditable=true]');e.focus();return 1})()"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  if (is.null(done)) TRUE else waitf(sprintf("document.body.innerText.includes(%s)", toJSON(done, auto_unbox = TRUE)), 20)
}
card <- function(label) sprintf("[...document.querySelectorAll('.aui-shiny-tool')].find(e=>e.querySelector('[data-slot=tool-fallback-trigger]')?.getAttribute('aria-label')?.includes(%s))",
                                toJSON(label, auto_unbox = TRUE))
evdbg <- function(js, await = TRUE) { r <- tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE, awaitPromise = await), error = function(e) { cat("EVAL ERROR", conditionMessage(e), "\n"); NULL }); if (!is.null(r$exceptionDetails)) cat("EXC", toJSON(r$exceptionDetails$exception$description, auto_unbox = TRUE), "\n"); r$result$value }
tile <- function(label) sprintf("(%s)?.querySelector('[data-slot=aui_tool_tile]')", card(label))

# Samples the panel height on every animation frame after clicking the trigger.
define_sampler <- function() ev("window.__auiSample=(root,trigSel,panelSel)=>new Promise(res=>{const t=root.querySelector(trigSel);const f=[];const t0=performance.now();
  const step=()=>{const p=root.querySelector(panelSel);f.push(p?Math.round(p.getBoundingClientRect().height*10)/10:0);
    if(performance.now()-t0<700)requestAnimationFrame(step);else res(f)};t.click();requestAnimationFrame(step)});true")
sample <- function(root_js, trig, panel) unlist(evdbg(sprintf("window.__auiSample(%s,%s,%s)", root_js,
  toJSON(trig, auto_unbox = TRUE), toJSON(panel, auto_unbox = TRUE)), await = TRUE))
smooth <- function(f, opening) {
  if (length(f) < 5) return(list(ok = FALSE, why = "too few frames"))
  full <- max(f)
  if (full < 20) return(list(ok = FALSE, why = sprintf("panel too small (%.1f)", full)))
  d <- diff(f); if (!opening) d <- -d
  mids <- sum(f > 1 & f < full - 1)
  ok <- all(d >= -1) && mids >= 3 && max(abs(diff(f))) < 0.6 * full &&
    (if (opening) tail(f, 1) >= full - 1 else tail(f, 1) <= 1)
  list(ok = ok, why = sprintf("full=%.0f mids=%d maxstep=%.0f frames=%s", full, mids, max(abs(diff(f))),
                              paste(head(round(f), 24), collapse = ",")))
}

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 40)
define_sampler()
chk("tool reply rendered", send("kinds", "DONE_KINDS"))
Sys.sleep(1)

# 1) Tiles tinted by kind.
tones <- ev(sprintf("JSON.stringify(%s.map(l=>{const t=%s;return t?[t.dataset.tone,getComputedStyle(t).backgroundColor,getComputedStyle(t).width]:null}))",
  toJSON(c("Bash(ls -la)", "Read(analysis.R)", "Edit(analysis.R)", "WebFetch(", "Agent(", "r_session", "TodoWrite", "Grep(")),
  "(()=>{const r=[...document.querySelectorAll('.aui-shiny-tool')].find(e=>e.querySelector('[data-slot=tool-fallback-trigger]')?.getAttribute('aria-label')?.includes(l));return r?.querySelector('[data-slot=aui_tool_tile]')})()"))
tones <- jsonlite::fromJSON(tones)
if (!is.matrix(tones)) tones <- matrix(NA_character_, 8, 3)
cat("tiles:", apply(tones, 1, paste, collapse = " "), sep = "\n  ")
chk("each kind has its tone", identical(tones[, 1], c("shell", "read", "edit", "web", "agent", "mcp", "other", "read")))
chk("tile is 24px with a non-transparent background", all(tones[, 3] == "24px") && !any(tones[, 2] %in% c("rgba(0, 0, 0, 0)", "transparent")))
chk("the six coloured tones differ", length(unique(tones[1:6, 2])) == 6)
# LOCAL-012 (0.5.7.9055): Edit / Write indigo; Agent a different purple.
chk("Edit tile is indigo (LOCAL-012)", identical(tones[3, 2], "rgb(236, 238, 254)"), tones[3, 2])
chk("Agent tile stays apart from the indigo edit tile", identical(tones[5, 2], "rgb(244, 232, 253)"), tones[5, 2])
chk("tool name is bold", isTRUE(ev(sprintf("Number(getComputedStyle((%s).querySelector('[data-slot=tool-fallback-name]')).fontWeight)>=600", card("Bash(ls -la)")))))
chk("args are muted monospace", isTRUE(ev(sprintf("(()=>{const a=(%s).querySelector('[data-slot=tool-fallback-args]');const s=getComputedStyle(a);return /mono/i.test(s.fontFamily)||/Menlo|Consolas|Courier/i.test(s.fontFamily)})()", card("Bash(ls -la)")))))
chk("failed Grep has a red corner dot", isTRUE(ev(sprintf("(()=>{const d=(%s)?.querySelector('[data-slot=aui_tool_tile_failed]');return !!d&&d.getClientRects().length>0&&getComputedStyle(d).backgroundColor==='rgb(220, 38, 38)'})()", tile("Grep(")))))
chk("finished cards have no dot and no spinner", isTRUE(ev(sprintf("(()=>{const t=%s;return t.dataset.state==='idle'&&!t.querySelector('[data-slot=aui_tool_tile_failed]')&&!t.querySelector('.animate-spin')})()", tile("Bash(ls -la)")))))
shot("01-tiles-finished-and-failed")

# 2) Collapse / expand animate the height frame by frame.
read_card <- card("Read(analysis.R)")
open_f <- sample(read_card, "[data-slot=tool-fallback-trigger]", "[data-slot=tool-fallback-content]")
s <- smooth(open_f, TRUE); chk("tool card opens with a smooth height", s$ok, s$why)
Sys.sleep(0.3); shot("03-tool-card-expanded")
close_f <- sample(read_card, "[data-slot=tool-fallback-trigger]", "[data-slot=tool-fallback-content]")
s <- smooth(close_f, FALSE); chk("tool card closes with a smooth height (no jump to 0)", s$ok, s$why)
reason <- "document.querySelector('[data-slot=reasoning-root]')"
if (isTRUE(ev(sprintf("!!%s", reason)))) {
  if (isTRUE(ev(sprintf("!!%s.querySelector('[data-slot=reasoning-content]')", reason)))) {
    sample(reason, "[data-slot=reasoning-trigger]", "[data-slot=reasoning-content]"); Sys.sleep(0.3)
  }
  o <- sample(reason, "[data-slot=reasoning-trigger]", "[data-slot=reasoning-content]")
  s <- smooth(o, TRUE); chk("thinking opens with a smooth height", s$ok, s$why)
  Sys.sleep(0.3)
  c2 <- sample(reason, "[data-slot=reasoning-trigger]", "[data-slot=reasoning-content]")
  s <- smooth(c2, FALSE); chk("thinking closes with a smooth height", s$ok, s$why)
} else chk("thinking block rendered", FALSE)

# 3) Running → spinner in the tile, then the kind icon again.
send("slow")
chk("running tool shows a spinner in its tile", waitf(sprintf("(()=>{const t=%s;return !!t&&t.dataset.state==='running'&&!!t.querySelector('[data-slot=tool-fallback-trigger-icon].animate-spin')})()", tile("Bash(sleep 8)")), 10))
Sys.sleep(0.5); shot("02-tile-running")
chk("after finishing the tile shows the kind icon", waitf("document.body.innerText.includes('DONE_SLOW')", 20) &&
  waitf(sprintf("(()=>{const t=%s;return t.dataset.state==='idle'&&!t.querySelector('.animate-spin')})()", tile("Bash(sleep 8)")), 5))
chk("no page exceptions", length(errs) == 0, length(errs))

cat(sprintf("\n%d checks failed\n", length(fail)))
if (length(fail)) quit(status = 1L, save = "no")

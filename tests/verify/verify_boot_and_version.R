#!/usr/bin/env Rscript
# 0.5.7.9055 — LOCAL-010 boot screen, LOCAL-011 version line, LOCAL-013 popover chips.
#
#   1. The Job prints "[ADDIN] shinyAssistantUI <ver> · Claude Code Chat · <label>" after
#      "Listening on" (label only, never a path).
#   2. Boot screen: the page's first paint (warm cache, 5 loads) comes before 0.6 s; it
#      shows "Starting…", moves to "Loading conversations…" on shiny:connected and is
#      gone once the app has mounted. The bundle is deferred on the addin page.
#   3. A page the Viewer restore brings back says "Restoring your conversation…" from
#      the first byte of HTML, and the screen goes away after the restored page mounts.
#   4. If the bundle never runs, the screen turns into an actionable hint after 30 s.
#   5. Settings shows the version line (with a copy button); the Quit confirmation too.
#   6. MCP / Context / Performance popovers: "Open in panel →" is a blue pill in a fixed
#      header above the body.
#   7. An ordinary app that inserts assistantUIOutput() with renderUI still mounts it;
#      its bundle is not deferred and it has no boot screen.
# Screenshots go to AUI_SHOTS (default /tmp/aui-9055-shots).
# Temporary HOME and storage; the user's ~/.shinyassistantui is checked untouched.
#   R_LIBS=<lib with this build> Rscript tests/verify/verify_boot_and_version.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x)) y else x

real_home_dirs <- path.expand(c("~/.shinyassistantui/logs/jobs", "~/.shinyassistantui/diagnostics"))
real_before <- lapply(real_home_dirs, function(d) if (dir.exists(d)) sort(list.files(d, all.files = TRUE, no.. = TRUE)) else character())
shots <- Sys.getenv("AUI_SHOTS", "/tmp/aui-9055-shots"); dir.create(shots, showWarnings = FALSE, recursive = TRUE)

work <- tempfile("boot-version-")
dir.create(file.path(work, "home"), recursive = TRUE)
project <- file.path(work, "home", "projects", "demo_app"); dir.create(project, recursive = TRUE)

start_app <- function(tag) {
  spec <- file.path(work, paste0("spec-", tag, ".rds"))
  saveRDS(list(project = normalizePath(project), prewarm = FALSE, permission_mode = "default",
               .claude_bg_nonce = paste0("nonce-", tag), .claude_bg_mode = "chat"), spec)
  port <- httpuv::randomPort()
  reopen_log <- file.path(work, paste0("reopen-", tag, ".log"))
  proc <- callr::r_bg(function(spec, port, work, tag, reopen_log) {
    Sys.setenv(SHINYASSISTANTUI_HOME = file.path(work, paste0("storage-", tag)), HOME = file.path(work, "home"))
    cat("LIB", find.package("shinyAssistantUI"), as.character(packageVersion("shinyAssistantUI")), "\n")
    # The main session's watcher is not here: record the request instead.
    assignInNamespace(".viewer_restore_request", function(path, ...) {
      cat(format(as.numeric(Sys.time()), nsmall = 3), "\n", file = reopen_log, append = TRUE)
      invisible(TRUE)
    }, "shinyAssistantUI")
    run <- getFromNamespace(".claude_run_in_job", "shinyAssistantUI")
    run(spec, port, log_path = file.path(work, paste0("job-", tag, ".log")), nonce = paste0("nonce-", tag), mode = "chat")
  }, args = list(spec = spec, port = port, work = work, tag = tag, reopen_log = reopen_log),
  supervise = TRUE, stdout = file.path(work, paste0("app-", tag, ".out")), stderr = file.path(work, paste0("app-", tag, ".err")))
  for (i in 1:300) {
    if (!proc$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE },
                                     error = function(e) FALSE)) break
    Sys.sleep(0.1)
  }
  list(proc = proc, port = port, reopen_log = reopen_log,
       out = function() paste(c(readLines(file.path(work, paste0("app-", tag, ".out")), warn = FALSE),
                                readLines(file.path(work, paste0("app-", tag, ".err")), warn = FALSE)), collapse = "\n"))
}

app <- start_app("main")
b <- NULL
apps <- list(app)
cleanup <- make_verification_cleanup(function() b, function() NULL)
on.exit({ cleanup(); for (a in apps) try(a$proc$kill(), silent = TRUE) }, add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-72s %s\n", if (ok) "PASS" else "FAIL", name, paste(detail, collapse = " ")))
  if (!ok) fail <<- c(fail, name)
}
lib_line <- grep("^LIB ", strsplit(app$out(), "\n")[[1]], value = TRUE)
want_lib <- Sys.getenv("AUI_VERIFY_LIB", strsplit(Sys.getenv("R_LIBS"), ":")[[1]][1] %||% "")
chk("the app loads the build under test", nzchar(want_lib) && grepl(normalizePath(want_lib), lib_line, fixed = TRUE), lib_line)
version <- sub(".* ", "", trimws(lib_line))

# 1. Version line in the Job output.
t <- Sys.time() + 10
while (Sys.time() < t && !grepl("[ADDIN] shinyAssistantUI", app$out(), fixed = TRUE)) Sys.sleep(0.2)
out_lines <- strsplit(app$out(), "\n")[[1]]
vline <- grep("[ADDIN] shinyAssistantUI", out_lines, fixed = TRUE, value = TRUE)
listening <- grep("Listening on", out_lines, fixed = TRUE)
chk("the Job prints the version line after 'Listening on'",
    length(vline) == 1L && length(listening) == 1L &&
      grep("[ADDIN] shinyAssistantUI", out_lines, fixed = TRUE) > listening, vline)
chk("the line names version and mode, and only a library label",
    length(vline) == 1L && grepl(sprintf("shinyAssistantUI %s · Claude Code Chat · ", version), vline, fixed = TRUE) &&
      !grepl("/", sub(".*· ", "", vline), fixed = TRUE), vline)

# Leaving a page by navigating away would park it in the back/forward cache with its
# WebSocket open (the Job would never see it leave): turn that cache off.
chrome <- Chromote$new(browser = Chrome$new(args = c(chromote::get_chrome_args(), "--disable-back-forward-cache")))
b <- ChromoteSession$new(width = 1100, height = 720, parent = chrome)
b$Runtime$enable()
b$Page$enable()
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 15) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.1) }; FALSE }
mounted <- "!!document.querySelector('.aui-lexical-input[contenteditable=true]')"
url <- sprintf("http://127.0.0.1:%d/", app$port)
# Records every boot phase the page shows and when the boot screen goes away.
watch_js <- paste0(
  "window.__boot={phases:[],gone:null,first:null,root:null};",
  "new MutationObserver(()=>{if(window.__boot.root===null&&document.querySelector('.aui-root'))window.__boot.root=performance.now();",
  "const b=document.getElementById('aui-boot');",
  "if(b){if(window.__boot.first===null)window.__boot.first=performance.now();",
  "const p=b.getAttribute('data-phase');const a=window.__boot.phases;if(a[a.length-1]!==p)a.push(p);}",
  "else if(window.__boot.first!==null&&window.__boot.gone===null)window.__boot.gone=performance.now();",
  "}).observe(document,{subtree:true,childList:true,attributes:true,attributeFilter:['data-phase']});")
watch_id <- b$Page$addScriptToEvaluateOnNewDocument(watch_js)$identifier
blank <- function() { invisible(b$Page$navigate("about:blank")); Sys.sleep(2.5) }

# 2. Boot screen (warm cache).
invisible(b$Page$navigate(url)); waitf(mounted, 40)
blank()
fcp <- numeric(); mount_ms <- numeric(); phases <- list(); gone <- logical()
for (i in 1:5) {
  invisible(b$Page$navigate(url))
  ok <- waitf(mounted, 40)
  Sys.sleep(0.5)
  fcp[i] <- ev("(performance.getEntriesByName('first-contentful-paint')[0]||{}).startTime||NaN") %||% NaN
  bt <- ev("JSON.stringify(window.__boot)")
  bt <- if (is.null(bt)) list() else fromJSON(bt)
  phases[[i]] <- bt$phases
  mount_ms[i] <- bt$root %||% NaN
  timing <- ev(paste0("(()=>{const n=performance.getEntriesByType('navigation')[0];const r=performance.getEntriesByType('resource');",
    "const js=r.find(e=>/shinyAssistantUI\\.js/.test(e.name));const css=r.find(e=>/style\\.css/.test(e.name));",
    "return 'responseEnd='+Math.round(n.responseEnd)+' domInteractive='+Math.round(n.domInteractive)+",
    "' dcl='+Math.round(n.domContentLoadedEventStart)+' css='+(css?Math.round(css.responseEnd):'-')+' js='+(js?Math.round(js.responseEnd):'-')})()")) %||% ""
  gone[i] <- ok && isTRUE(ev("!document.getElementById('aui-boot')"))
  blank()
}
cat(sprintf("  first contentful paint (ms): %s | median %.0f\n", paste(round(fcp), collapse = ", "), stats::median(fcp)))
cat(sprintf("  phases: %s\n", paste(vapply(phases, function(p) paste(p, collapse = ">"), ""), collapse = " | ")))
cat(sprintf("  timing (last load): %s\n", timing))
chk("boot screen present in the HTML, first in the body", {
  html <- paste(readLines(url, warn = FALSE), collapse = "\n")
  body <- sub(".*<body[^>]*>", "", html)
  startsWith(trimws(body), '<div id="aui-boot"') && grepl('data-phase="starting"', body, fixed = TRUE)
})
chk("the addin page defers the bundle", grepl('shinyAssistantUI.js" defer', paste(readLines(url, warn = FALSE), collapse = ""), fixed = TRUE))
cat(sprintf("  app mounted (.aui-root) (ms): %s | median %.0f\n", paste(round(mount_ms), collapse = ", "), stats::median(mount_ms)))
chk("first paint (warm cache) median below 0.6 s", is.finite(stats::median(fcp)) && stats::median(fcp) < 600,
    sprintf("median %.0f ms", stats::median(fcp)))
chk("something is on screen well before the app mounts (median gap >= 150 ms)",
    is.finite(stats::median(mount_ms - fcp)) && stats::median(mount_ms - fcp) >= 150,
    sprintf("median gap %.0f ms", stats::median(mount_ms - fcp)))
chk("the screen goes Starting -> Loading conversations (5/5)", length(phases) == 5L && all(vapply(phases, function(p)
  length(p) >= 1 && p[[1]] == "starting" && "connecting" %in% p, logical(1))), paste(sapply(phases, paste, collapse = ">"), collapse = " | "))
chk("the screen is gone once the app has mounted (5/5)", all(gone))

# 3. A page the Viewer restore brings back.
invisible(b$Page$navigate(url)); waitf(mounted, 40)
blank()
t <- Sys.time() + 15
while (Sys.time() < t && !file.exists(app$reopen_log)) Sys.sleep(0.2)
chk("the Job asks for its page after the page left", file.exists(app$reopen_log),
    if (!file.exists(app$reopen_log)) paste(grep("ADDIN|restore|Error", strsplit(app$out(), "\n")[[1]], value = TRUE), collapse = " / ") else "")
html <- paste(readLines(url, warn = FALSE), collapse = "\n")
chk("the next page's HTML says Restoring your conversation",
    grepl('data-phase="restoring"', html, fixed = TRUE) && grepl("Restoring your conversation…", html, fixed = TRUE))
# Screenshot of the restoring screen: keep the bundle away so the screen stays.
b$Network$enable()
b$Network$setBlockedURLs(urls = list("*shinyAssistantUI.js*"))
invisible(b$Page$navigate(url)); Sys.sleep(1.5)
chk("restoring screen visible while the bundle has not run", isTRUE(ev(
  "(()=>{const b=document.getElementById('aui-boot');return !!b&&b.getAttribute('data-phase')==='restoring'&&b.offsetHeight>0})()")))
writeBin(jsonlite::base64_dec(b$Page$captureScreenshot()$data), file.path(shots, "boot-restoring-wide.png"))
b$Network$setBlockedURLs(urls = list())
# That page (bundle blocked, Shiny connected) was the restored one: leave again and
# wait for the next restore request before loading the page for real.
n_requests <- function() if (file.exists(app$reopen_log)) length(readLines(app$reopen_log, warn = FALSE)) else 0L
before <- n_requests()
blank()
t <- Sys.time() + 20
while (Sys.time() < t && n_requests() <= before) Sys.sleep(0.2)
invisible(b$Page$navigate(url))
chk("the restored page mounts and the screen goes away", waitf(mounted, 40) && waitf("!document.getElementById('aui-boot')", 12))
bt <- fromJSON(ev("JSON.stringify(window.__boot)") %||% "{}")
chk("the restored page started with the Restoring phase", length(bt$phases) >= 1 && bt$phases[[1]] == "restoring",
    paste(bt$phases, collapse = ">"))

# 4. The bundle never runs: an actionable hint after 30 s.
blank()
b$Network$setBlockedURLs(urls = list("*shinyAssistantUI.js*"))
invisible(b$Page$navigate(url)); Sys.sleep(1.5)
writeBin(jsonlite::base64_dec(b$Page$captureScreenshot()$data), file.path(shots, "boot-starting-wide.png"))
b$Emulation$setDeviceMetricsOverride(width = 420, height = 720, deviceScaleFactor = 1, mobile = FALSE)
Sys.sleep(0.4)
writeBin(jsonlite::base64_dec(b$Page$captureScreenshot()$data), file.path(shots, "boot-starting-narrow.png"))
b$Emulation$clearDeviceMetricsOverride()
chk("without the bundle the screen turns into a hint after 30 s", waitf(paste0(
  "(()=>{const b=document.getElementById('aui-boot');if(!b)return false;",
  "const h=b.querySelector('[data-slot=aui_boot_hint]');",
  "return b.getAttribute('data-phase')==='stalled'&&h&&!h.hidden&&/Addins menu/.test(h.textContent)})()"), 40))
writeBin(jsonlite::base64_dec(b$Page$captureScreenshot()$data), file.path(shots, "boot-stalled-wide.png"))
b$Network$setBlockedURLs(urls = list())
blank()

# 5. Version in Settings and in the Quit confirmation.
invisible(b$Page$navigate(url)); waitf(mounted, 40); Sys.sleep(1)
ev("document.querySelector('[aria-label=Settings]').click()")
chk("Settings shows the version line with a copy button", waitf(sprintf(paste0(
  "(()=>{const v=document.querySelector('[data-slot=aui_addin_version]');",
  "return !!v&&v.textContent.includes('shinyAssistantUI %s')&&v.textContent.includes('Claude Code Chat')&&",
  "!!v.querySelector('[data-slot=aui_addin_version_copy]')})()"), version), 8),
  ev("(document.querySelector('[data-slot=aui_addin_version]')||{}).textContent"))
ev("(()=>{const v=document.querySelector('[data-slot=aui_addin_version]');if(v)v.scrollIntoView({block:'end'});return true})()")
Sys.sleep(0.4)
writeBin(jsonlite::base64_dec(b$Page$captureScreenshot()$data), file.path(shots, "settings-version-wide.png"))
ev("document.querySelector('[aria-label=\"Close settings\"]').click()"); Sys.sleep(0.4)
ev("document.querySelector('[data-slot=aui_addin_quit]').click()")
chk("the Quit confirmation names the running version", waitf(sprintf(
  "(()=>{const v=document.querySelector('[data-slot=aui_addin_quit_version]');return !!v&&v.textContent.includes('shinyAssistantUI %s')})()",
  version), 5))
Sys.sleep(0.3)
writeBin(jsonlite::base64_dec(b$Page$captureScreenshot()$data), file.path(shots, "quit-confirm-version-wide.png"))
ev("document.querySelector('[data-slot=aui_addin_quit_cancel]').click()"); Sys.sleep(0.3)

# 6. Popover headers.
chip_check <- paste0(
  "((panelSel, chipSel)=>{const p=document.querySelector(panelSel);if(!p)return 'no panel';",
  "const h=p.querySelector('[data-slot=aui_popover_header]');if(!h)return 'no header';",
  "const c=h.querySelector(chipSel);if(!c)return 'no chip in header';",
  "const body=p.querySelector('[data-slot=aui_popover_body]');",
  "if(!body||!(h.compareDocumentPosition(body)&Node.DOCUMENT_POSITION_FOLLOWING))return 'header not above body';",
  "const s=getComputedStyle(c);",
  "if(s.backgroundColor!=='rgb(230, 239, 252)')return 'bg '+s.backgroundColor;",
  "if(s.color!=='rgb(29, 78, 216)')return 'color '+s.color;",
  "if(parseFloat(s.borderTopLeftRadius)<8)return 'radius '+s.borderTopLeftRadius;",
  "if(c.getBoundingClientRect().top>body.getBoundingClientRect().top)return 'chip below body';",
  "return 'ok'})")
popovers <- list(
  list(name = "MCP servers", opener = "[data-slot=aui_mcp_status]", panel = "[data-slot=aui_mcp_panel]",
       chip = "[data-slot=aui_mcp_open_panel]", shot = "popover-mcp-chip-wide.png"),
  # 0.5.8.9021: the composer ring opens it; like Performance, the chip is in the footer.
  list(name = "Context usage", opener = "[data-context-entry]", panel = "[data-slot=aui_context_panel]",
       chip = "[data-slot=aui_context_open_panel]", shot = "popover-context-chip-wide.png", footer = TRUE),
  list(name = "Performance", opener = "[aria-label='Performance diagnostics']", panel = "[data-slot=aui_performance_panel]",
       chip = "[data-slot=aui_performance_open_panel]", shot = "popover-performance-chip-wide.png", footer = TRUE)
)
for (p in popovers) {
  has <- isTRUE(ev(sprintf("!!document.querySelector(%s)", toJSON(p$opener, auto_unbox = TRUE))))
  if (!has) { cat(sprintf("  (%s: opener not on this page, skipped)\n", p$name)); next }
  ev(sprintf("document.querySelector(%s).click()", toJSON(p$opener, auto_unbox = TRUE))); Sys.sleep(0.6)
  if (isTRUE(p$footer)) {
    res <- ev(sprintf(paste0("((panelSel, chipSel)=>{const p=document.querySelector(panelSel);if(!p)return 'no panel';",
      "if(!p.querySelector('[data-slot=aui_popover_header]'))return 'no header';const c=p.querySelector(chipSel);if(!c)return 'no chip';",
      "const s=getComputedStyle(c);if(s.color!=='rgb(29, 78, 216)')return 'color '+s.color;return 'ok'})(%s,%s)"),
      toJSON(p$panel, auto_unbox = TRUE), toJSON(p$chip, auto_unbox = TRUE)))
    chk(sprintf("%s: header above the body, Open in panel is a blue pill", p$name), identical(res, "ok"), res)
  } else {
    res <- ev(sprintf("%s(%s,%s)", chip_check, toJSON(p$panel, auto_unbox = TRUE), toJSON(p$chip, auto_unbox = TRUE)))
    chk(sprintf("%s: Open in panel is a blue pill in the header above the body", p$name), identical(res, "ok"), res)
  }
  writeBin(jsonlite::base64_dec(b$Page$captureScreenshot()$data), file.path(shots, p$shot))
  ev(sprintf("document.querySelector(%s).click()", toJSON(p$chip, auto_unbox = TRUE))); Sys.sleep(0.5)
  chk(sprintf("%s: the chip opens the inspector drawer", p$name),
      isTRUE(ev("!!document.querySelector('[data-slot=aui_inspector]')||!!document.querySelector('[data-slot=aui_inspector_drawer]')")))
  ev("(()=>{const x=document.querySelector('[data-slot=aui_inspector_close]')||document.querySelector('[aria-label=\"Close panel\"]');if(x)x.click();return true})()")
  Sys.sleep(0.3)
}

# 7. An ordinary app inserting the widget with renderUI.
plain_port <- httpuv::randomPort()
plain <- callr::r_bg(function(port, work) {
  Sys.setenv(SHINYASSISTANTUI_HOME = file.path(work, "storage-plain"), HOME = file.path(work, "home"))
  library(shiny); library(shinyAssistantUI)
  ui <- bslib::page_fluid(uiOutput("slot"))
  server <- function(input, output, session) {
    output$slot <- renderUI({ invalidateLater(800); isolate(assistantUIOutput("chat", height = "400px")) })
    assistantUIServer("chat", handler = function(message, on_chunk, on_done, ...) on_done())
  }
  shiny::runApp(shinyApp(ui, server), port = port, launch.browser = FALSE)
}, args = list(port = plain_port, work = work), supervise = TRUE,
stdout = file.path(work, "plain.out"), stderr = file.path(work, "plain.err"))
apps <- c(apps, list(list(proc = plain)))
for (i in 1:200) { if (tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", plain_port), warn = FALSE); TRUE }, error = function(e) FALSE)) break; Sys.sleep(0.1) }
invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d/", plain_port)))
chk("renderUI-inserted assistantUIOutput still mounts", waitf("!!document.querySelector('.aui-root')", 40))
chk("…with a synchronous bundle and no boot screen", isTRUE(ev(paste0(
  "(()=>{const s=[...document.scripts].find(s=>/shinyAssistantUI\\.js/.test(s.src));",
  "return !!s&&!s.defer&&!document.getElementById('aui-boot')})()"))))

real_after <- lapply(real_home_dirs, function(d) if (dir.exists(d)) sort(list.files(d, all.files = TRUE, no.. = TRUE)) else character())
new_real <- unlist(Map(function(dir, a, bf) file.path(dir, setdiff(a, bf)), real_home_dirs, real_after, real_before))
ours <- Filter(function(f) any(grepl("nonce-main|boot-version-", readLines(f, warn = FALSE))), new_real[file.exists(new_real)])
cat(sprintf("  new files in the user's ~/.shinyassistantui during the gate: %d (the user's own Job may write)\n", length(new_real)))
chk("nothing from this gate was written to the user's ~/.shinyassistantui", !length(ours), paste(basename(ours), collapse = ", "))

cat(sprintf("\nverify_boot_and_version: %d checks failed\n", length(fail)))
if (length(fail)) quit(status = 1L, save = "no")

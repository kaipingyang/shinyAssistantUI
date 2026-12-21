# 0.5.9.9000 gate: a conversation's draft keeps all its pasted images across
# thread switches (they used to be dropped: the composer is rebuilt per thread
# and only the text was kept).
# Installed package + headless Chromium; temporary HOME/SHINYASSISTANTUI_HOME,
# a stub handler (no CLI, no model), two server sessions from synthetic history.
# Images are synthetic PNGs made with a canvas and pasted with a real
# ClipboardEvent on the Lexical input (the composer's paste path).
#   R_LIBS=<private lib> Rscript tests/verify/verify_draft_attachments.R
# Checks: paste #1 in A, switch to B and back: text + #1; paste #2, switch to B
# and back twice: #1 and #2 in order; B never shows A's images; remove #1, switch
# away and back: only #2; 0 page exceptions.
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x) || !length(x) || is.na(x[1])) y else x
root <- tempfile("draft-attach-"); dir.create(root, mode = "0700")
root <- normalizePath(root)
sessions <- c(Alpha = "61111111-1111-4111-8111-111111111111",
              Beta = "62222222-1111-4111-8111-111111111111")
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(root, port, sessions) {
  config <- file.path(root, "claude-config")
  Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config,
             SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
  message("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=", packageVersion("shinyAssistantUI"))
  dir <- file.path(config, "projects", gsub("[^a-zA-Z0-9]", "-", root))
  dir.create(dir, recursive = TRUE)
  for (title in names(sessions)) {
    sid <- sessions[[title]]
    rec <- function(role, content, id, parent) as.character(jsonlite::toJSON(list(
      type = role, uuid = id, parentUuid = parent, sessionId = sid, cwd = root,
      timestamp = "2026-12-20T00:00:00Z", message = list(role = role, content = content)
    ), auto_unbox = TRUE, null = "null"))
    writeLines(c(rec("user", paste0("HELLO_", title), paste0(title, "-u"), NULL),
                 rec("assistant", list(list(type = "text", text = paste0("HISTORY_READY_", title))),
                     paste0(title, "-a"), paste0(title, "-u"))),
               file.path(dir, paste0(sid, ".jsonl")))
  }
  handler <- function(message, on_chunk, on_done, ...) on_done()
  ui <- bslib::page_fluid(tags$head(tags$link(rel = "icon", href = "data:,")),
                          assistantUIOutput("chat", height = "94vh"))
  server <- function(input, output, session) {
    loader <- make_claude_session_loader(file.path(root, "session-map.rds"))
    api <- assistantUIServer(
      "chat", handler, persistence = "server", show_thread_list = TRUE,
      on_session_load = function(session_id, thread_id, send_thread, cursor = NULL, limit = 50L, project = NULL) {
        loader(session_id, thread_id, send_thread, cursor, limit, project)
      }
    )
    session$onFlushed(function() {
      api$send_sessions(list(sessions = lapply(names(sessions), function(title)
        list(id = sessions[[title]], title = title, project = root))))
    }, once = TRUE)
  }
  runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, port = port, sessions = sessions),
supervise = TRUE, stderr = stderr, stdout = file.path(root, "app.out"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit({ cleanup(); unlink(root, recursive = TRUE) }, add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok); cat(sprintf("[%s] %-66s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
for (i in 1:300) {
  if (!app$is_alive() || (file.exists(stderr) && any(grepl("Listening on", readLines(stderr, warn = FALSE), fixed = TRUE)))) break
  Sys.sleep(0.1)
}
cat(grep("INSTALL=", readLines(stderr, warn = FALSE), value = TRUE), sep = "\n")
chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
b <- ChromoteSession$new(width = 1200, height = 900)
errs <- character()
invisible(b$Runtime$enable())
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, m$exceptionDetails$text %||% "exception"))
ev <- function(js, await = FALSE) tryCatch(
  b$Runtime$evaluate(js, returnByValue = TRUE, awaitPromise = await)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
q <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
has <- function(text) sprintf("(document.body?.innerText??'').includes(%s)", q(text))
input <- ".aui-lexical-input[contenteditable=true]"
# Widths of the composer's image tiles, in order (each synthetic PNG has its own width).
widths_js <- "Array.from(document.querySelectorAll('.aui-composer-attachments img.aui-attachment-tile-image')).map(i => i.naturalWidth)"
widths <- function() unlist(ev(widths_js)) %||% integer()
wait_widths <- function(expected, secs = 10) {
  waitf(sprintf("JSON.stringify(%s) === %s", widths_js, q(as.character(toJSON(as.integer(expected))))), secs)
}
paste_png <- function(width, name) invisible(ev(sprintf("(async () => {
  const c = document.createElement('canvas'); c.width = %d; c.height = 4;
  const g = c.getContext('2d'); g.fillStyle = '#%s'; g.fillRect(0, 0, c.width, c.height);
  const blob = await new Promise(r => c.toBlob(r, 'image/png'));
  const dt = new DataTransfer(); dt.items.add(new File([blob], %s, { type: 'image/png' }));
  const el = document.querySelector(%s); el.focus();
  el.dispatchEvent(new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true }));
  return true; })()", width, if (width == 11) "d33" else "36c", q(name), q(input)), await = TRUE))
open_thread <- function(title) {
  ok <- ev(sprintf("(() => { const row = [...document.querySelectorAll('[data-slot=aui_thread-list-item]')]
    .find(x => x.innerText.includes(%s));
    const t = row?.querySelector('[data-slot=aui_thread-list-item-trigger]');
    if (!t) return false; t.click(); return true; })()", q(title)))
  ok <- isTRUE(ok) && waitf(has(paste0("HISTORY_READY_", title)), 20)
  if (!ok) cat("  debug:", substr(ev("document.body.innerText") %||% "", 1, 400), "\n")
  ok
}

invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d", port)))
chk("page and thread list load", waitf(has("Beta"), 60))
chk("open A", open_thread("Alpha"))
chk("composer ready", waitf(sprintf("!!document.querySelector(%s)", q(input)), 20))
invisible(b$Input$insertText(text = "draft for A"))
paste_png(11, "shot1.png")
chk("A: screenshot #1 pasted", wait_widths(11), paste(widths(), collapse = ","))

chk("switch to B", open_thread("Beta"))
chk("B shows no images of A", wait_widths(integer(), 5), paste(widths(), collapse = ","))
chk("back to A", open_thread("Alpha"))
chk("A: draft text kept", waitf(has("draft for A"), 10))
chk("A: screenshot #1 kept after a switch", wait_widths(11), paste(widths(), collapse = ","))
paste_png(17, "shot2.png")
chk("A: screenshot #2 pasted", wait_widths(c(11, 17)), paste(widths(), collapse = ","))

for (round in 1:2) {
  chk(sprintf("round %d: switch to B", round), open_thread("Beta"))
  chk(sprintf("round %d: B shows no images", round), wait_widths(integer(), 5), paste(widths(), collapse = ","))
  chk(sprintf("round %d: back to A", round), open_thread("Alpha"))
  chk(sprintf("round %d: A keeps #1 and #2 in order", round), wait_widths(c(11, 17)), paste(widths(), collapse = ","))
}
chk("A: draft text still kept", waitf(has("draft for A"), 10))

# Remove #1 (the tile's remove button appears on hover; click it directly).
invisible(ev("(() => { const r = document.querySelectorAll('.aui-composer-attachments .aui-attachment-tile-remove');
  if (!r.length) return false; r[0].click(); return true; })()"))
chk("A: #1 removed", wait_widths(17), paste(widths(), collapse = ","))
chk("switch to B after removal", open_thread("Beta"))
chk("back to A after removal", open_thread("Alpha"))
chk("A: removed #1 stays removed", wait_widths(17), paste(widths(), collapse = ","))
Sys.sleep(1)
chk("A: no duplicate tiles appear later", identical(as.integer(widths()), 17L), paste(widths(), collapse = ","))

chk("0 page exceptions", length(errs) == 0, paste(head(errs, 3), collapse = " | "))
cat(sprintf("\nverify_draft_attachments: %s (%d failed)\n", if (length(fail)) "FAIL" else "PASS", length(fail)))
if (length(fail)) quit(status = 1)

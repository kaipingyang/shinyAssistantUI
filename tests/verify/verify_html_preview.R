# 0.5.9.9016 gate: multi-file HTML preview served from the page's folder.
# Installed package (use a temporary library) + headless Chromium; no CLI, no provider.
#   R_LIBS=<temp library> Rscript tests/verify/verify_html_preview.R
#   AUI_SHOTS=/tmp/aui-html-shots R_LIBS=<temp library> Rscript tests/verify/verify_html_preview.R
# The synthetic site tests/verify/fixtures/html_preview_site is copied to a project in a
# temporary HOME, with a web font copied from the system fonts (font check skipped when
# none is found). Checks: the Files tab loads index.html from R's static mount
# (iframe src, sandbox "allow-scripts allow-forms allow-popups", data-mode isolated);
# relative CSS, image and @font-face load; the page's script runs with origin "null";
# a link inside the iframe opens sub/page.html, whose ../css applies; the dotfile is
# never served (from the page, and from the addin page with ./, // and %2e spellings);
# response headers (CSP sandbox + ACAO * isolated, neither trusted; no-store both);
# aui:insert puts text into the composer without sending; aui:send asks first (Cancel
# replies declined and sends nothing, Send sends); a message from the addin page or
# another iframe is ignored; aui:open-file opens a project file, `..` is refused; an
# unknown action is answered unknown_action; Open in new tab uses the same URL;
# Trust this folder asks, then reloads without sandbox (same origin), stores the folder,
# Settings lists it, Remove there and Revoke in the toolbar go back to isolated.
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x) || !length(x) || is.na(x[1])) y else x
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
root <- normalizePath(tempfile("html-preview-"), mustWork = FALSE); dir.create(root, mode = "0700")
root <- normalizePath(root)
project <- file.path(root, "projects", "site")
dir.create(dirname(project), recursive = TRUE)
fixture <- normalizePath("tests/verify/fixtures/html_preview_site")
stopifnot(file.copy(fixture, dirname(project), recursive = TRUE))
stopifnot(file.rename(file.path(dirname(project), basename(fixture)), project))
stopifnot(file.exists(file.path(project, ".secret")))
font_src <- Filter(file.exists, c("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
                                  Sys.glob("/usr/share/fonts/*/*/*.ttf")))[1]
have_font <- !is.na(font_src)
if (have_font) { dir.create(file.path(project, "fonts")); invisible(file.copy(font_src, file.path(project, "fonts", "fixture.ttf"))) }
port <- httpuv::randomPort()
stderr <- file.path(root, "app.err")
app <- callr::r_bg(function(root, project, port) {
  `%||%` <- function(x, y) if (is.null(x) || !length(x) || (length(x) == 1L && is.na(x))) y else x
  Sys.setenv(HOME = root, SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
  message("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=", packageVersion("shinyAssistantUI"))
  opened <- list(); sent <- list()
  ui <- bslib::page_fluid(tags$head(tags$link(rel = "icon", href = "data:,")),
                          assistantUIOutput("chat", height = "94vh"),
                          div(style = "display:none", textOutput("probe")))
  server <- function(input, output, session) {
    tick <- reactiveVal(0L)
    output$probe <- renderText({ tick(); as.character(jsonlite::toJSON(list(opened = opened, sent = sent), auto_unbox = TRUE, null = "null")) })
    outputOptions(output, "probe", suspendWhenHidden = FALSE)
    assistantUIServer(
      "chat", working_dir = project, show_thread_list = TRUE, html_preview = TRUE,
      handler = function(message, on_chunk, on_done, ...) {
        sent[[length(sent) + 1L]] <<- message
        tick(isolate(tick()) + 1L)
        on_chunk("REPLY_OK")
        on_done()
      },
      on_open_file = function(path, line = NULL, ...) {
        opened[[length(opened) + 1L]] <<- path
        tick(isolate(tick()) + 1L)
        TRUE
      },
      file_preview_reader = function(path, thread_id = NULL, project = NULL, cursor = NULL) {
        shinyAssistantUI:::.file_preview_read(path, project, cursor = cursor)
      },
      project_tree_reader = function(op, path = "", cursor = NULL, show_hidden = FALSE, query = NULL,
                                     thread_id = NULL, project = NULL) {
        shinyAssistantUI:::.project_tree_list(project, path, cursor = cursor, show_hidden = show_hidden)
      }
    )
  }
  runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(root = root, project = project, port = port), supervise = TRUE, stderr = stderr,
stdout = file.path(root, "app.out"))
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit({ cleanup(); unlink(root, recursive = TRUE) }, add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok); cat(sprintf("[%s] %-72s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
for (i in 1:300) {
  if (!app$is_alive() || (file.exists(stderr) && any(grepl("Listening on", readLines(stderr, warn = FALSE), fixed = TRUE)))) break
  Sys.sleep(0.1)
}
cat(grep("INSTALL=", readLines(stderr, warn = FALSE), value = TRUE), sep = "\n")
if (!app$is_alive()) { cat(readLines(stderr, warn = FALSE), sep = "\n"); stop("app did not start") }
chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
b <- ChromoteSession$new(width = 1400, height = 900)
errs <- character()
invisible(b$Runtime$enable())
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, m$exceptionDetails$text %||% "exception"))
ev <- function(js, await = FALSE) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE, awaitPromise = await)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 20) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }; FALSE }
q <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
shot <- function(name) if (nzchar(shots)) writeBin(base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
probe <- function() tryCatch(fromJSON(ev("document.getElementById('probe').textContent"), simplifyVector = FALSE), error = function(e) list())
click_sel <- function(sel) isTRUE(ev(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return false;e.scrollIntoView({block:'center'});e.click();return true})()", q(sel))))
row <- function(path) sprintf("[data-slot=aui_project_row][data-path=%s]", q(path))
tab_on <- function(tab) sprintf("document.querySelector('[data-slot=aui_inspector]')?.dataset.tab===%s", q(tab))
FRAME <- "document.querySelector('[data-slot=aui_html_frame]')"
COMPOSER <- "(document.querySelector('.aui-lexical-input[contenteditable=true]')?.textContent||'')"
preview <- function(rel) {
  if (!isTRUE(ev("!!document.querySelector('[data-slot=aui_inspector]')"))) click_sel("[data-slot=aui_inspector_toggle]")
  waitf("!!document.querySelector('[data-slot=aui_inspector_tab][data-tab=project]')", 10) &&
    click_sel("[data-slot=aui_inspector_tab][data-tab=project]") && waitf(tab_on("project"), 5) &&
    waitf(sprintf("!!document.querySelector(%s)", q(row(rel))), 10) && click_sel(row(rel)) && waitf(tab_on("files"), 10)
}
# Fixture reports (type aui:fixture) arrive at the addin window; gather them there.
reports <- function() ev("JSON.stringify(window.__rep||[])") %||% "[]"
rep_list <- function() fromJSON(reports(), simplifyVector = FALSE)
last_rep <- function(pred) { r <- Filter(pred, rep_list()); if (length(r)) r[[length(r)]] else NULL }
wait_rep <- function(pred, secs = 15) { t <- Sys.time() + secs; while (Sys.time() < t) { r <- last_rep(pred); if (!is.null(r)) return(r); Sys.sleep(0.2) }; NULL }
to_frame <- function(cmd) invisible(ev(sprintf("(()=>{const f=%s;if(!f)return false;f.contentWindow.postMessage({cmd:%s},'*');return true})()", FRAME, q(cmd))))
clear_rep <- function() invisible(ev("window.__rep=[];true"))
headers_of <- function(url) ev(sprintf("fetch(%s,{cache:'no-store'}).then(r=>({status:r.status,csp:r.headers.get('content-security-policy'),acao:r.headers.get('access-control-allow-origin'),cache:r.headers.get('cache-control')}))", q(url)), await = TRUE)
status_of <- function(url) ev(sprintf("fetch(%s,{cache:'no-store'}).then(r=>r.status,()=>-1)", q(url)), await = TRUE)

invisible(b$Page$navigate(sprintf("http://127.0.0.1:%d/", port), timeout_ = 60)); invisible(b$Page$loadEventFired(timeout_ = 60))
chk("page opens", waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 40))
invisible(ev("window.__rep=[];window.addEventListener('message',e=>{if(e.data&&e.data.type==='aui:fixture')window.__rep.push(e.data)});true"))

# ── isolated mount ───────────────────────────────────────────────────────────
chk("open index.html from the Project tab", preview("index.html"))
chk("iframe loads from R's static mount", waitf(sprintf("(()=>{const f=%s;return !!f&&/aui-html-i[0-9a-f]{10}-[0-9a-f]+\\/index\\.html$/.test(f.getAttribute('src')||'')&&!f.hasAttribute('srcdoc')})()", FRAME), 15),
    ev(sprintf("%s?.getAttribute('src')", FRAME)) %||% "")
chk("isolated: sandbox allow-scripts allow-forms allow-popups, no same-origin",
    identical(ev(sprintf("%s?.getAttribute('sandbox')", FRAME)), "allow-scripts allow-forms allow-popups") &&
      identical(ev(sprintf("%s?.dataset.mode", FRAME)), "isolated"))
chk("toolbar says Isolated", identical(ev("document.querySelector('[data-slot=aui_html_mode]')?.innerText.trim()"), "Isolated"))
r <- wait_rep(function(x) grepl("/index\\.html$", x$page %||% "") && isTRUE(x$scriptRan))
chk("the page's script runs", !is.null(r))
chk("its origin is \"null\"", identical(r$origin, "null"), r$origin %||% "")
chk("relative CSS applies", identical(r$color, "rgb(12, 34, 56)"), r$color %||% "")
chk("relative image loads", isTRUE((r$img %||% 0) > 0), as.character(r$img %||% ""))
if (have_font) chk("@font-face web font loads (ACAO *)", isTRUE(r$font)) else cat("[SKIP] no system font for the web font check\n")
chk("the dotfile is not readable from the page", !identical(r$secretStatus, 200L) && !identical(r$secretStatus, 200), as.character(r$secretStatus %||% ""))
src <- ev(sprintf("%s.getAttribute('src')", FRAME))
prefix <- sub("/index\\.html$", "", src)
for (u in c(".secret", "./.secret", "/.secret", "%2esecret", "%2Esecret", "sub/../.secret", "css/../.secret", "", "/")) {
  st <- status_of(paste0(prefix, "/", u))
  chk(sprintf("dotfile not served: %s", if (nzchar(u)) u else "(folder)"), !identical(as.integer(st), 200L), as.character(st))
}
h <- headers_of(src)
chk("isolated headers: CSP sandbox, ACAO *, no-store",
    identical(h$csp, "sandbox allow-scripts allow-forms allow-popups") && identical(h$acao, "*") && identical(h$cache, "no-store"),
    paste(h$csp, h$acao, h$cache))
chk("Open in new tab uses the same URL",
    isTRUE(ev(sprintf("(()=>{const a=document.querySelector('[data-slot=aui_html_open_tab]');const f=%s;return !!a&&a.href===f.src&&a.target==='_blank'&&a.rel.includes('noopener')&&a.rel.includes('noreferrer')})()", FRAME))))
shot("01-isolated")

# ── link navigation inside the iframe ───────────────────────────────────────
clear_rep()
to_frame("nav")
r2 <- wait_rep(function(x) identical(x$page, "sub/page.html"))
chk("a link inside the iframe opens sub/page.html", !is.null(r2))
chk("sub page: ../css applies", identical(r2$color, "rgb(12, 34, 56)"), r2$color %||% "")
chk("sub page stays sandboxed", identical(r2$origin, "null"))
# Back to index.html for the bridge checks (reopen the file).
invisible(click_sel("[data-slot=aui_inspector_tab][data-tab=project]"))
clear_rep()
chk("reopen index.html", preview("index.html") && !is.null(wait_rep(function(x) grepl("/index\\.html$", x$page %||% "") && isTRUE(x$scriptRan))))

# ── postMessage bridge ──────────────────────────────────────────────────────
before <- length(probe()$sent)
to_frame("insert")
chk("aui:insert puts text into the composer", waitf(sprintf("%s.includes('FROM_HTML_INSERT')", COMPOSER), 10))
rr <- wait_rep(function(x) identical(x$reply$id, "i1"))
chk("aui:insert is answered ok", isTRUE(rr$reply$ok))
Sys.sleep(1)
chk("aui:insert does not send", length(probe()$sent) == before && !isTRUE(ev("document.body.innerText.includes('REPLY_OK')")))
# Messages from anywhere but the preview iframe are ignored.
invisible(ev("window.postMessage({type:'aui:insert',id:'top',text:'FROM_TOP_WINDOW'},'*');true"))
invisible(ev("(()=>{const f=document.createElement('iframe');f.id='other-frame';f.srcdoc=\"<script>parent.postMessage({type:'aui:insert',id:'o',text:'FROM_OTHER_FRAME'},'*')<\\/script>\";document.body.appendChild(f);return true})()"))
Sys.sleep(1.5)
chk("message from the addin window is ignored", !isTRUE(ev(sprintf("%s.includes('FROM_TOP_WINDOW')", COMPOSER))))
chk("message from another iframe is ignored", !isTRUE(ev(sprintf("%s.includes('FROM_OTHER_FRAME')", COMPOSER))))
invisible(ev("document.getElementById('other-frame')?.remove();true"))
# Send asks first.
invisible(ev("window.__frameSend=(id)=>{const f=document.querySelector('[data-slot=aui_html_frame]');f.contentWindow.postMessage({cmd:'send',id},'*')};true"))
invisible(ev("window.__frameSend('s1');true"))
chk("aui:send shows a confirm dialog", waitf("!!document.querySelector('[data-slot=aui_html_send_confirm]')", 10))
chk("the dialog shows the text", identical(ev("document.querySelector('[data-slot=aui_html_send_text]')?.textContent"), "FROM_HTML_SEND"))
shot("02-send-confirm")
invisible(click_sel("[data-html-send-cancel]"))
rc <- wait_rep(function(x) identical(x$reply$id, "s1"))
chk("Cancel answers declined and sends nothing", identical(rc$reply$ok, FALSE) && identical(rc$reply$error, "declined") &&
      length(probe()$sent) == before)
invisible(ev("window.__frameSend('s2');true"))
chk("second send asks again", waitf("!!document.querySelector('[data-slot=aui_html_send_confirm]')", 10))
invisible(click_sel("[data-html-send-confirm]"))
rs <- wait_rep(function(x) identical(x$reply$id, "s2"))
chk("Send answers ok", isTRUE(rs$reply$ok))
# The thread shows the user message and the handler's reply (the probe output can lag).
chk("the message reaches the agent", waitf("document.body.innerText.includes('REPLY_OK')", 20) &&
      isTRUE(ev("[...document.querySelectorAll('[data-role=user], .aui-user-message-root')].some(e=>e.innerText.includes('FROM_HTML_SEND'))") %||%
               ev("document.querySelector('.aui-root').innerText.split('FROM_HTML_SEND').length>2")))
chk("the composer draft is kept", isTRUE(ev(sprintf("%s.includes('FROM_HTML_INSERT')", COMPOSER))))
# open-file: project-relative only; unknown actions are refused.
to_frame("open")
ro <- wait_rep(function(x) identical(x$reply$id, "o1"))
chk("aui:open-file opens a project file", isTRUE(ro$reply$ok) && identical(probe()$opened[[length(probe()$opened)]], "R/app.R"))
n_open <- length(probe()$opened)
to_frame("open-bad")
rb <- wait_rep(function(x) identical(x$reply$id, "o2"))
chk("aui:open-file with .. is refused", identical(rb$reply$error, "invalid_path") && length(probe()$opened) == n_open)
to_frame("write")
rw <- wait_rep(function(x) identical(x$reply$id, "w1"))
chk("an unknown action is refused", identical(rw$reply$error, "unknown_action"))

# ── trusted mode ────────────────────────────────────────────────────────────
chk("Trust this folder asks first", click_sel("[data-slot=aui_html_trust]") &&
      waitf("!!document.querySelector('[data-slot=aui_html_trust_confirm]')", 5))
shot("03-trust-confirm")
clear_rep()
invisible(click_sel("[data-html-trust-confirm]"))
chk("trusted: iframe without sandbox", waitf(sprintf("(()=>{const f=%s;return !!f&&f.dataset.mode==='trusted'&&!f.hasAttribute('sandbox')&&/aui-html-t/.test(f.getAttribute('src'))})()", FRAME), 15))
chk("toolbar says Trusted", identical(ev("document.querySelector('[data-slot=aui_html_mode]')?.innerText.trim()"), "Trusted"))
rt <- wait_rep(function(x) grepl("/index\\.html$", x$page %||% "") && isTRUE(x$scriptRan))
chk("trusted page runs with the addin's origin", identical(rt$origin, ev("location.origin")), rt$origin %||% "")
chk("trusted page: dotfile still not served", !identical(as.integer(rt$secretStatus %||% 0L), 200L), as.character(rt$secretStatus %||% ""))
ht <- headers_of(ev(sprintf("%s.getAttribute('src')", FRAME)))
chk("trusted headers: no CSP sandbox, no ACAO, no-store", is.null(ht$csp) && is.null(ht$acao) && identical(ht$cache, "no-store"),
    paste(ht$csp, ht$acao, ht$cache))
trust_file <- file.path(root, ".shinyassistantui", "shared", "html-trusted.json")
chk("trust is stored R side", file.exists(trust_file) && project %in% unlist(fromJSON(trust_file)$folders))
shot("04-trusted")
chk("Revoke goes back to isolated", click_sel("[data-slot=aui_html_revoke]") &&
      waitf(sprintf("%s?.getAttribute('sandbox')==='allow-scripts allow-forms allow-popups'", FRAME), 15))
chk("revoke removes the folder", length(unlist(fromJSON(trust_file)$folders)) == 0L)
# Settings lists trusted folders and removes them.
invisible(click_sel("[data-slot=aui_html_trust]"))
invisible(waitf("!!document.querySelector('[data-slot=aui_html_trust_confirm]')", 5))
invisible(click_sel("[data-html-trust-confirm]"))
invisible(waitf(sprintf("%s?.dataset.mode==='trusted'", FRAME), 15))
chk("open Settings", click_sel(".aui-sidebar-settings button[aria-label=Settings]") &&
      waitf("!!document.querySelector('[data-settings-key=files] [data-slot=aui_html_trusted_item]')", 10))
chk("Settings lists the trusted folder", identical(ev("document.querySelector('[data-slot=aui_html_trusted_item] code')?.textContent"), project))
shot("05-settings")
invisible(click_sel("[data-slot=aui_html_trusted_remove]"))
chk("Remove in Settings empties the list", waitf("!!document.querySelector('[data-slot=aui_html_trusted_empty]')", 10) &&
      length(unlist(fromJSON(trust_file)$folders)) == 0L)
chk("no page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = " | "))

cat(sprintf("\n%d checks failed\n", length(fail)))
if (length(fail)) { cat(tail(readLines(stderr, warn = FALSE), 30), sep = "\n"); quit(status = 1) }

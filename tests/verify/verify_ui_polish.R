#!/usr/bin/env Rscript
# Plan 186 browser gate (OPT-018 / OPT-019 / OPT-020), against the INSTALLED package.
#
# Fixtures (no real AI, no credentials; isolated temporary HOME per app):
#   * Claude Code Chat shell  — fake `claude` stream-json peer (tools/screenshots/demo_claude_peer.R)
#   * Kiro Chat shell         — fake `kiro-cli` ACP peer (tools/screenshots/demo_kiro_peer.R)
#   * generic widget          — tests/verify/ui_polish_app.R: bslib host forced into Bootstrap
#                               dark mode, widgets with dark_mode = "auto" and TRUE
# The browser emulates prefers-color-scheme: dark throughout.
#
# Asserts
#   (a) dark emulation: no widget has a dark palette class; composer background is light;
#       composer text contrast >= 4.5:1; no visible text in the widget below 3:1 (dark-on-dark
#       sweep; placeholders excluded), including tool results in the generic fixture
#   (b) Kiro approval card: "Deny & tell Kiro…", placeholder names Kiro, no "Claude" anywhere
#       in the card; Deny still settles the card
#   (c) 420 px with the sidebar open: composer toolbar controls do not overlap, stay inside
#       the composer, and nothing scrolls horizontally (Claude and Kiro)
#   0 console errors / exceptions / window errors on every page.
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })

repo <- normalizePath(".", mustWork = TRUE)
tools_dir <- file.path(repo, "tools", "screenshots")
stopifnot(file.exists(file.path(repo, "tests", "verify", "verify_ui_polish.R")))
source(file.path(tools_dir, "helpers.R"))
source(file.path(repo, "tests", "verify", "window_error_capture.R"))
source(file.path(repo, "tests", "verify", "owned_process_cleanup.R"))
register_owned_process_cleanup()

pkg_path <- normalizePath(find.package("shinyAssistantUI"))
# The Home library by default, or the temporary library R_LIBS points at.
expected_lib <- strsplit(Sys.getenv("R_LIBS", ""), ":", fixed = TRUE)[[1]][1]
if (is.na(expected_lib) || !nzchar(expected_lib)) expected_lib <- path.expand("~")
stopifnot(startsWith(pkg_path, paste0(normalizePath(expected_lib), "/")))
cat("INSTALL=", pkg_path, " VERSION=", as.character(packageVersion("shinyAssistantUI")), "\n", sep = "")

root <- tempfile("aui-polish-"); dir.create(root)
log_dir <- file.path(root, "logs"); dir.create(log_dir)
on.exit({ close_chromote(); kill_all_procs(); unlink(root, recursive = TRUE) }, add = TRUE)
chromote::set_chrome_args(unique(c(chromote::default_chrome_args(),
  "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu",
  "--disable-breakpad", "--disable-crash-reporter", "--no-crash-upload")))

checks <- 0L; failures <- character()
chk <- function(label, ok, detail = NULL) {
  checks <<- checks + 1L
  cat(sprintf("[%s] %s\n", if (isTRUE(ok)) "PASS" else "FAIL", label))
  if (!isTRUE(ok)) {
    failures <<- c(failures, label)
    if (!is.null(detail)) cat("  detail: ", substr(toJSON(detail, auto_unbox = TRUE), 1, 1500), "\n", sep = "")
  }
  invisible(isTRUE(ok))
}

child_prelude <- function(secret_re) {
  secret <- grep(secret_re, names(Sys.getenv()), value = TRUE)
  if (length(secret)) Sys.unsetenv(secret)
  options(shiny.launch.browser = FALSE)
}

# ---- fixtures -----------------------------------------------------------------
setup_kiro <- function() {
  dir <- file.path(root, "kiro"); home <- file.path(dir, "u"); bin <- file.path(dir, "bin")
  sessions <- file.path(dir, "kiro-sessions"); project <- file.path(home, "projects", "demo-project")
  for (d in c(home, bin, sessions, project)) dir.create(d, recursive = TRUE, showWarnings = FALSE)
  project <- normalizePath(project)
  write_peer_wrapper(file.path(bin, "kiro-cli"), file.path(tools_dir, "demo_kiro_peer.R"))
  for (i in 1:3) {
    t <- iso_utc(Sys.time() - i * 3600)
    writeLines(toJSON(list(session_id = paste0("polish-kiro-", i), cwd = project, created_at = t,
                           updated_at = t, title = paste("A fairly long synthetic session title", i),
                           session_created_reason = "user", session_state = list(version = "v1")),
                      auto_unbox = TRUE), file.path(sessions, paste0("polish-kiro-", i, ".json")))
  }
  fun <- function(prelude, secret_re, project, port) {
    prelude(secret_re)
    suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
    app <- shinyAssistantUI:::.claude_chat_app(project, prewarm = FALSE, backend = "kiro")
    shiny::runApp(app, host = "127.0.0.1", port = port, launch.browser = FALSE)
  }
  start_app("kiro", fun, args = list(prelude = child_prelude, secret_re = SECRET_ENV_RE,
                                     project = project, port = httpuv::randomPort()),
            env = c(HOME = home, PATH = paste(bin, Sys.getenv("PATH"), sep = ":"),
                    SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"),
                    SHINYASSISTANTUI_KIRO_SESSIONS_DIR = sessions,
                    CLAUDE_CONFIG_DIR = file.path(home, ".claude")),
            wd = dir, log_dir = log_dir)
}

setup_claude <- function() {
  dir <- file.path(root, "claude"); home <- file.path(dir, "u"); bin <- file.path(dir, "bin")
  config <- file.path(home, ".claude"); project <- file.path(home, "projects", "demo-project")
  for (d in c(home, bin, config, project)) dir.create(d, recursive = TRUE, showWarnings = FALSE)
  project <- normalizePath(project)
  cli <- write_peer_wrapper(file.path(bin, "claude"), file.path(tools_dir, "demo_claude_peer.R"))
  # Stand-in claude-kiro launcher (same as tools/screenshots): local overlay, no proxy.
  overlay <- file.path(dir, "kiro-overlay.json")
  writeLines('{"env":{"ANTHROPIC_BASE_URL":"http://127.0.0.1:9"}}', overlay)
  launcher <- file.path(home, ".local", "bin", "claude-kiro")
  dir.create(dirname(launcher), recursive = TRUE)
  writeLines(c("#!/bin/bash", "case \"$1\" in", sprintf("  --ensure-proxy) echo 'PROXY|0|%s' ;;", overlay),
               "  *) exit 0 ;;", "esac"), launcher)
  Sys.chmod(launcher, "0755")
  fun <- function(prelude, secret_re, project, cli, port) {
    prelude(secret_re)
    stopifnot(identical(unname(Sys.which("claude")), cli))
    suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
    app <- shinyAssistantUI:::.claude_chat_app(project, prewarm = FALSE, backend = "claude")
    shiny::runApp(app, host = "127.0.0.1", port = port, launch.browser = FALSE)
  }
  start_app("claude", fun, args = list(prelude = child_prelude, secret_re = SECRET_ENV_RE,
                                       project = project, cli = cli, port = httpuv::randomPort()),
            env = c(HOME = home, PATH = paste(bin, Sys.getenv("PATH"), sep = ":"),
                    CLAUDE_CONFIG_DIR = config, CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
                    SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"),
                    SHINYASSISTANTUI_KIRO_SESSIONS_DIR = file.path(dir, "kiro-sessions")),
            wd = dir, log_dir = log_dir)
}

setup_generic <- function() {
  dir <- file.path(root, "generic"); home <- file.path(dir, "u")
  dir.create(home, recursive = TRUE)
  fun <- function(prelude, secret_re, app_file, port) {
    prelude(secret_re)
    shiny::runApp(app_file, host = "127.0.0.1", port = port, launch.browser = FALSE)
  }
  start_app("generic", fun, args = list(prelude = child_prelude, secret_re = SECRET_ENV_RE,
                                        app_file = file.path(repo, "tests", "verify", "ui_polish_app.R"),
                                        port = httpuv::randomPort()),
            env = c(HOME = home, SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui")),
            wd = dir, log_dir = log_dir)
}

# ---- in-page probes -------------------------------------------------------------
PROBES <- paste0(
  "window.__polish=window.__polish||(()=>{",
  "const cv=new OffscreenCanvas(1,1),x=cv.getContext('2d',{willReadFrequently:true});",
  "const rgba=c=>{x.clearRect(0,0,1,1);x.fillStyle='#000';x.fillStyle=c;x.fillRect(0,0,1,1);",
  "  const d=[...x.getImageData(0,0,1,1).data];const m=/rgba?\\(([^)]+)\\)/.exec(c);",
  "  let a=1;if(m){const p=m[1].split(/[ ,/]+/).filter(Boolean);if(p.length>3)a=parseFloat(p[3])*(p[3].includes('%')?0.01:1)}",
  "  else if(c==='transparent')a=0;return [d[0],d[1],d[2],a]};",
  "const lum=c=>{const v=c.slice(0,3).map(n=>n/255).map(n=>n<=.04045?n/12.92:((n+.055)/1.055)**2.4);",
  "  return .2126*v[0]+.7152*v[1]+.0722*v[2]};",
  "const bgOf=el=>{const layers=[];for(let e=el;e&&e.nodeType===1;e=e.parentElement){",
  "  const c=rgba(getComputedStyle(e).backgroundColor);if(c[3]>0)layers.push(c);if(c[3]>=0.99)break}",
  "  let out=[255,255,255];for(const l of layers.reverse())out=out.map((v,i)=>v*(1-l[3])+l[i]*l[3]);return out};",
  "const contrast=(fg,bg)=>{const a=lum(fg),b=lum(bg);return (Math.max(a,b)+.05)/(Math.min(a,b)+.05)};",
  "const textContrast=el=>{const bg=bgOf(el),fg=rgba(getComputedStyle(el).color);",
  "  const f=fg.slice(0,3).map((v,i)=>v*fg[3]+bg[i]*(1-fg[3]));return {ratio:contrast(f,bg),bgLum:lum(bg),fg:f,bg}};",
  "const visible=el=>{const r=el.getBoundingClientRect();if(r.width<1||r.height<1)return false;",
  "  return el.checkVisibility?el.checkVisibility({opacityProperty:true,visibilityProperty:true}):true};",
  "const sweep=root=>{const bad=[];let n=0;root.querySelectorAll('*').forEach(el=>{",
  "  if(['SCRIPT','STYLE','svg','path','IFRAME'].includes(el.tagName))return;",
  "  if(el.closest('.aui-lexical-placeholder,[aria-hidden=true],.sr-only'))return;",
  "  const own=[...el.childNodes].some(t=>t.nodeType===3&&t.textContent.trim());if(!own||!visible(el))return;",
  "  n++;const c=textContrast(el);if(c.ratio<3)bad.push({tag:el.tagName,cls:String(el.className).slice(0,60),",
  "  text:el.textContent.trim().slice(0,40),ratio:+c.ratio.toFixed(2)})});return {count:n,bad:bad.slice(0,10)}};",
  "const controls=wrap=>{const all=[...wrap.querySelectorAll('button,select,[role=combobox],a,input')].filter(visible);",
  "  return all.filter(e=>!all.some(o=>o!==e&&o.contains(e)))};",
  "const toolbar=root=>{const wrap=root.querySelector('.aui-composer-action-wrapper');if(!wrap)return null;",
  "  const shell=root.querySelector('[data-slot=aui_composer-shell]'),s=shell.getBoundingClientRect();",
  "  const cs=controls(wrap).map(e=>({e,r:e.getBoundingClientRect(),name:(e.getAttribute('aria-label')||e.textContent||e.tagName).trim().slice(0,30)}));",
  "  const overlaps=[];for(let i=0;i<cs.length;i++)for(let j=i+1;j<cs.length;j++){const a=cs[i].r,b=cs[j].r;",
  "    const w=Math.min(a.right,b.right)-Math.max(a.left,b.left),h=Math.min(a.bottom,b.bottom)-Math.max(a.top,b.top);",
  "    if(w>1&&h>1)overlaps.push([cs[i].name,cs[j].name,Math.round(w),Math.round(h)])}",
  "  const outside=cs.filter(c=>c.r.left<s.left-1||c.r.right>s.right+1).map(c=>c.name);",
  "  const se=document.scrollingElement;",
  "  return {controls:cs.map(c=>c.name),overlaps,outside,",
  "    pageScroll:se.scrollWidth-se.clientWidth,shellScroll:shell.scrollWidth-shell.clientWidth,",
  "    wrapScroll:wrap.scrollWidth-wrap.clientWidth,rows:new Set(cs.map(c=>Math.round(c.r.top))).size}};",
  "return {rgba,lum,bgOf,contrast,textContrast,sweep,toolbar}})();true")

probe <- function(page) page$val(PROBES)

check_light <- function(page, label, root_sel) {
  probe(page)
  sel <- toJSON(root_sel, auto_unbox = TRUE)
  st <- page$val(sprintf(paste0(
    "(()=>{const P=window.__polish,root=document.querySelector(%s);if(!root)return null;",
    "const shell=root.querySelector('[data-slot=aui_composer-shell]'),input=root.querySelector('.aui-lexical-input');",
    "const el=root.closest('.assistantUI')||root;",
    "return {darkClass:!!root.closest('.dark,.aui-dark')||!!root.querySelector('.aui-dark'),",
    "bsTheme:el.getAttribute('data-bs-theme'),scheme:getComputedStyle(el).colorScheme,",
    "shellBgLum:P.lum(P.bgOf(shell)),input:P.textContrast(input),sweep:P.sweep(root)}})()"), sel))
  if (is.null(st)) return(chk(paste(label, "widget present"), FALSE))
  chk(paste(label, "has no dark palette class under system dark"), !isTRUE(st$darkClass), st)
  chk(paste(label, "pins Bootstrap/native light (data-bs-theme, color-scheme)"),
      identical(st$bsTheme, "light") && identical(st$scheme, "light"), st[c("bsTheme", "scheme")])
  chk(paste(label, "composer background is light"), st$shellBgLum > 0.8, st$shellBgLum)
  chk(paste(label, "composer text contrast >= 4.5:1"), st$input$ratio >= 4.5, st$input)
  chk(paste(label, "no visible text below 3:1 (no dark-on-dark)"),
      st$sweep$count > 5 && length(st$sweep$bad) == 0L, st$sweep)
}

check_narrow <- function(page, label, root_sel) {
  page$viewport(420, 800)
  Sys.sleep(0.4)
  if (!isTRUE(page$val("!!document.querySelector('[data-slot=aui_thread_sidebar]')"))) {
    page$click("[data-slot=aui_sidebar_toggle]")
    page$waitf("!!document.querySelector('[data-slot=aui_thread_sidebar]')", 5, "sidebar open")
  }
  page$settle()
  probe(page)
  tb <- page$val(sprintf("window.__polish.toolbar(document.querySelector(%s))",
                         toJSON(root_sel, auto_unbox = TRUE)))
  cat(label, " TOOLBAR_420 ", toJSON(tb, auto_unbox = TRUE), "\n", sep = "")
  shot_dir <- Sys.getenv("AUI_POLISH_SHOTS", "")  # optional: save 420 px PNGs for review
  if (nzchar(shot_dir)) {
    dir.create(shot_dir, recursive = TRUE, showWarnings = FALSE)
    page$shoot(file.path(shot_dir, paste0(label, "-420.png")))
  }
  chk(paste(label, "420px: sidebar is open"), isTRUE(page$val("!!document.querySelector('[data-slot=aui_thread_sidebar]')")))
  chk(paste(label, "420px: toolbar has the permission control"),
      any(grepl("Permission mode", unlist(tb$controls), fixed = TRUE)), tb$controls)
  chk(paste(label, "420px: no overlapping toolbar controls"), length(tb$overlaps) == 0L, tb$overlaps)
  chk(paste(label, "420px: controls stay inside the composer"), length(tb$outside) == 0L, tb$outside)
  chk(paste(label, "420px: no horizontal scroll"),
      tb$pageScroll <= 1 && tb$shellScroll <= 1 && tb$wrapScroll <= 1, tb[c("pageScroll", "shellScroll", "wrapScroll")])
  page$viewport(1100, 900)
}

check_errors <- function(page, label) {
  errs <- page$all_errors()
  chk(paste(label, "0 console errors / exceptions / window errors"), length(errs) == 0L, errs)
}

# ---- run ------------------------------------------------------------------------
apps <- list(claude = setup_claude(), kiro = setup_kiro(), generic = setup_generic())
for (a in apps) wait_app(a, 120)

# Claude Code Chat
page <- new_page(apps$claude$port, "dark", "media", c(1100L, 900L), 1)
page$go("/")
check_light(page, "claude", "#chat")
chk("claude toolbar shows model + permission controls", isTRUE(page$val(
  "!!document.querySelector('#chat .aui-composer-action-wrapper select[aria-label=\"Permission mode\"]')")))
check_narrow(page, "claude", "#chat")
check_errors(page, "claude")
page$close()

# Kiro Chat
page <- new_page(apps$kiro$port, "dark", "media", c(1100L, 900L), 1)
page$go("/")
check_light(page, "kiro", "#chat")
page$send("run the tests")
page$waitf("!!document.querySelector('.aui-shiny-approval [data-approval-deny-with-msg]')", 40, "kiro approval card")
card <- page$val(paste0("(()=>{const c=document.querySelector('.aui-shiny-approval').closest('[data-tool-call-id]')",
                        "||document.querySelector('.aui-shiny-approval');return {text:c.innerText,html:c.innerHTML}})()"))
deny_label <- page$val("document.querySelector('[data-approval-deny-with-msg]').textContent.trim()")
chk("kiro approval: Deny & tell Kiro…", identical(deny_label, "Deny & tell Kiro…"), deny_label)
chk("kiro approval card has no 'Claude'", !grepl("Claude", card$text, fixed = TRUE), card$text)
# The card can still be moving (the thread scrolls to the new card) when it first
# appears; a coordinate click must wait until the button stops moving.
local({
  last <- NULL
  for (i in 1:25) {
    p <- page$point("[data-approval-deny-with-msg]", 0L)
    if (!is.null(p) && identical(p, last)) break
    last <- p; Sys.sleep(0.2)
  }
})
page$click("[data-approval-deny-with-msg]")
page$waitf("!!document.querySelector('[data-approval-deny-input]')", 5, "deny input")
ph <- page$val("document.querySelector('[data-approval-deny-input]').placeholder")
chk("kiro deny note placeholder names Kiro", grepl("Tell Kiro", ph, fixed = TRUE) && !grepl("Claude", ph), ph)
chk("kiro open deny form has no 'Claude'", !isTRUE(page$val(
  "document.querySelector('.aui-shiny-approval').innerText.includes('Claude')")))
page$click("[data-approval-deny-send]")
chk("kiro deny settles the card", tryCatch({
  page$waitf("!!document.querySelector('[data-approval-result=\"denied\"]')", 20, "denied"); TRUE
}, error = function(e) FALSE))
page$waitf(paste0("!(", page$running, ")"), 30, "kiro run finishes")
check_light(page, "kiro (after tool card)", "#chat")
check_narrow(page, "kiro", "#chat")
chk("kiro page shows no 'Claude' text", !isTRUE(page$val("document.body.innerText.includes('Claude')")),
    page$val("document.body.innerText.split('\\n').filter(l=>l.includes('Claude')).slice(0,5)"))
check_errors(page, "kiro")
page$close()

# Generic widgets in a bslib host forced into dark mode
page <- new_page(apps$generic$port, "dark", "media", c(1100L, 900L), 1)
page$go("/")
page$waitf("document.querySelectorAll('.aui-lexical-input[contenteditable=true]').length===2", 30, "two composers")
chk("host page is in Bootstrap dark mode", identical(page$val("document.documentElement.getAttribute('data-bs-theme')"), "dark"))
for (id in c("chat_auto", "chat_dark")) {
  q <- paste(sub("chat_", "", id), "question")
  page$val(sprintf("(()=>{const e=document.querySelector('#%s .aui-lexical-input');e.scrollIntoView({block:'center'});e.focus();return true})()", id))
  page$b$Input$insertText(text = q)
  page$key("Enter")
  page$waitf(sprintf("document.getElementById('%s').innerText.includes('Polish reply: %s')", id, q), 20, paste(id, "reply"))
  page$waitf(sprintf("!!document.querySelector('#%s [data-slot=tool-fallback-trigger]')", id), 20, paste(id, "tool card"))
  # Open the tool card so its result text is part of the readability sweep.
  for (i in 1:3) {
    if (isTRUE(page$val(sprintf("!!document.querySelector('#%s .aui-shiny-tool-result')", id)))) break
    page$val(sprintf(paste0("(()=>{const b=[...document.querySelectorAll('#%s button,#%s [role=button],#%s summary')]",
                            ".find(e=>/Used tool|Bash/.test((e.getAttribute('aria-label')||'')+' '+e.innerText)&&e.getAttribute('aria-expanded')!=='true');if(b)b.click();return !!b})()"),
                     id, id, id))
    Sys.sleep(0.5)
  }
  chk(paste("generic", id, "tool result is open for the sweep"),
      isTRUE(page$val(sprintf("!!document.querySelector('#%s .aui-shiny-tool-result')", id))))
}
page$settle()
for (id in c("chat_auto", "chat_dark")) check_light(page, paste("generic", id), paste0("#", id))
check_errors(page, "generic")
page$close()

if (length(failures)) stop("UI polish verification failed: ", paste(failures, collapse = "; "), call. = FALSE)
cat("UI_POLISH_VERIFY_DONE checks=", checks, "\n", sep = "")

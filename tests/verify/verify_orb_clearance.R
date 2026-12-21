#!/usr/bin/env Rscript
# Plan 187 browser gate (OPT-025), against the INSTALLED package: the Performance Orb never
# overlaps the composer, its toolbar or the composer footer.
#
# Fixtures (no real AI, no credentials; isolated temporary HOME per app), as verify_ui_polish.R:
#   * Claude Code Chat shell  — fake `claude` stream-json peer (tools/screenshots/demo_claude_peer.R)
#   * Kiro Chat shell         — fake `kiro-cli` ACP peer (tools/screenshots/demo_kiro_peer.R)
# For each fixture, at 1280 and 420 px wide with the sidebar open, on the empty new chat and after
# one finished turn: the orb is visible inside the widget, its rect does not intersect any visible
# control of the composer footer (composer, toolbar, send, meta footer) nor the footer box itself,
# and the scroll-to-bottom button when it is visible. 0 console errors / exceptions / window errors.
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })

repo <- normalizePath(".", mustWork = TRUE)
tools_dir <- file.path(repo, "tools", "screenshots")
stopifnot(file.exists(file.path(repo, "tests", "verify", "verify_orb_clearance.R")))
source(file.path(tools_dir, "helpers.R"))
source(file.path(repo, "tests", "verify", "window_error_capture.R"))
source(file.path(repo, "tests", "verify", "owned_process_cleanup.R"))
register_owned_process_cleanup()

pkg_path <- normalizePath(find.package("shinyAssistantUI"))
stopifnot(startsWith(pkg_path, paste0(normalizePath(Sys.getenv("AUI_VERIFY_LIB", path.expand("~"))), "/")))
cat("INSTALL=", pkg_path, " VERSION=", as.character(packageVersion("shinyAssistantUI")), "\n", sep = "")

root <- tempfile("aui-orb-"); dir.create(root)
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

setup_kiro <- function() {
  dir <- file.path(root, "kiro"); home <- file.path(dir, "u"); bin <- file.path(dir, "bin")
  sessions <- file.path(dir, "kiro-sessions"); project <- file.path(home, "projects", "demo-project")
  for (d in c(home, bin, sessions, project)) dir.create(d, recursive = TRUE, showWarnings = FALSE)
  project <- normalizePath(project)
  write_peer_wrapper(file.path(bin, "kiro-cli"), file.path(tools_dir, "demo_kiro_peer.R"))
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

# Orb rect vs every visible control in the composer footer (+ footer box, scroll button).
PROBE <- paste0(
  "(()=>{const root=document.querySelector('#chat');const orbEl=root&&root.querySelector('[data-slot=aui_performance_orb] > button');",
  "if(!orbEl)return {orb:null};const o=orbEl.getBoundingClientRect(),w=root.getBoundingClientRect();",
  "const vis=e=>{const r=e.getBoundingClientRect();return r.width>=1&&r.height>=1&&",
  "  (e.checkVisibility?e.checkVisibility({opacityProperty:true,visibilityProperty:true}):true)};",
  "const hit=r=>Math.min(o.right,r.right)-Math.max(o.left,r.left)>0&&Math.min(o.bottom,r.bottom)-Math.max(o.top,r.top)>0;",
  "const footer=root.querySelector('[data-slot=aui_thread-viewport-footer]');",
  "const items=[];if(footer){items.push({name:'footer',e:footer});",
  "  footer.querySelectorAll('button,select,input,a,[role=combobox],[contenteditable=true],[data-slot=aui_composer-shell],[data-slot=aui_composer_meta_footer]')",
  "  .forEach(e=>{if(!(e.matches('.aui-thread-scroll-to-bottom')&&e.disabled))items.push({name:(e.getAttribute('aria-label')||e.getAttribute('data-slot')||e.tagName).slice(0,40),e})})}",
  "const vi=items.filter(i=>vis(i.e));const send=root.querySelector('.aui-composer-send,.aui-composer-cancel');",
  "return {orb:{l:Math.round(o.left),t:Math.round(o.top),r:Math.round(o.right),b:Math.round(o.bottom)},",
  "  inside:o.left>=w.left-1&&o.right<=w.right+1&&o.top>=w.top-1&&o.bottom<=w.bottom+1,",
  "  bottomStyle:orbEl.parentElement.style.bottom,controls:vi.length,",
  "  send:send?(r=>({l:Math.round(r.left),t:Math.round(r.top),r:Math.round(r.right),b:Math.round(r.bottom)}))(send.getBoundingClientRect()):null,",
  "  overlaps:vi.filter(i=>hit(i.e.getBoundingClientRect())).map(i=>i.name)}})()")

sidebar_open <- function(page) {
  if (!isTRUE(page$val("!!document.querySelector('[data-slot=aui_thread_sidebar]')"))) {
    page$click("[data-slot=aui_sidebar_toggle]")
    page$waitf("!!document.querySelector('[data-slot=aui_thread_sidebar]')", 5, "sidebar open")
  }
}

check_widths <- function(page, label, stage) {
  for (w in c(1280L, 420L)) {
    page$viewport(w, 800L)
    Sys.sleep(0.4)
    sidebar_open(page)
    page$settle()
    st <- page$val(PROBE)
    cat(label, " ", stage, " ", w, " ORB ", toJSON(st, auto_unbox = TRUE), "\n", sep = "")
    shot_dir <- Sys.getenv("AUI_ORB_SHOTS", "")
    if (nzchar(shot_dir)) {
      dir.create(shot_dir, recursive = TRUE, showWarnings = FALSE)
      page$shoot(file.path(shot_dir, sprintf("%s-%s-%d.png", label, stage, w)))
    }
    tag <- sprintf("%s %s %dpx:", label, stage, w)
    if (!chk(paste(tag, "orb present"), !is.null(st$orb), st)) next
    chk(paste(tag, "orb inside the widget"), isTRUE(st$inside), st$orb)
    chk(paste(tag, "composer controls measured"), st$controls >= 3L && !is.null(st$send), st$controls)
    chk(paste(tag, "orb intersects no composer control / footer"), length(st$overlaps) == 0L, st)
  }
}

check_errors <- function(page, label) {
  errs <- page$all_errors()
  chk(paste(label, "0 console errors / exceptions / window errors"), length(errs) == 0L, errs)
}

apps <- list(claude = setup_claude(), kiro = setup_kiro())
for (a in apps) wait_app(a, 120)

for (name in names(apps)) {
  page <- new_page(apps[[name]]$port, "light", "media", c(1280L, 800L), 1)
  page$go("/")
  page$waitf("!!document.querySelector('[data-slot=aui_performance_orb]')", 20, "orb")
  chk(paste(name, "no Viewer fullscreen button outside RStudio (OPT-024)"),
      !isTRUE(page$val("!!document.querySelector('[data-slot=aui_viewer_zoom]')")))
  check_widths(page, name, "empty")
  page$viewport(1280L, 800L)
  page$send("say hello")
  page$waitf(page$running, 30, paste(name, "run starts"))
  page$waitf(paste0("!(", page$running, ")"), 60, paste(name, "run finishes"))
  check_widths(page, name, "after-turn")
  check_errors(page, name)
  page$close()
}

if (length(failures)) stop("Orb clearance verification failed: ", paste(failures, collapse = "; "), call. = FALSE)
cat("ORB_CLEARANCE_VERIFY_DONE checks=", checks, "\n", sep = "")

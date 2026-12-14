#!/usr/bin/env Rscript
# Plan 201 — inspector MCP tab with the Kiro backend: the real Kiro addin shell
# with a fake kiro-cli (tests/testthat/fixtures/fake_kiro_peer.R speaking the v3
# MCP status / resetServer protocol; no network, no credentials, temporary HOME).
# Checks: status after the first turn, failed server with a scrubbed reason,
# Reconnect (connecting -> connected), no Enable/Disable, nothing secret on the page.
#   Rscript tests/verify/verify_inspector_mcp_kiro.R
#   AUI_SHOTS=/tmp/plan201-shots Rscript tests/verify/verify_inspector_mcp_kiro.R
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
repo <- normalizePath(".", mustWork = TRUE)
peer <- file.path(repo, "tests", "testthat", "fixtures", "fake_kiro_peer.R")
if (!file.exists(peer)) stop("Run from the repository root.")
source(file.path(repo, "tests", "verify", "ide_isolation.R"))
source(file.path(repo, "tests", "verify", "owned_process_cleanup.R")); register_owned_process_cleanup()
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)

root <- tempfile("aui-kiro-mcp-")
home <- file.path(root, "home"); bin <- file.path(root, "bin")
sessions <- file.path(root, "kiro-sessions"); project <- file.path(root, "proj")
for (d in c(home, bin, sessions, project)) dir.create(d, recursive = TRUE)
project <- normalizePath(project)
rscript <- file.path(R.home("bin"), "Rscript")
writeLines(c(
  "#!/bin/sh",
  "case \"$1 $2\" in",
  "  '--version '*) echo 'kiro-cli 3.8.1'; exit 0 ;;",
  "  'acp --help') echo '      --agent-engine <ENGINE>'; exit 0 ;;",
  "  'update --check') echo 'You are on the latest version'; exit 0 ;;",
  "  update*) echo 'refusing a real update in a gate' >&2; exit 1 ;;",
  "esac",
  "FAKE_KIRO_V3_MCP=1; export FAKE_KIRO_V3_MCP",
  sprintf("R_LIBS=%s; export R_LIBS", shQuote(paste(.libPaths(), collapse = ":"))),
  sprintf("exec %s --vanilla %s", shQuote(rscript), shQuote(peer))
), file.path(bin, "kiro-cli"))
Sys.chmod(file.path(bin, "kiro-cli"), "0755")

port <- httpuv::randomPort()
out <- file.path(root, "app.out"); err <- file.path(root, "app.err")
app <- callr::r_bg(function(project, port, home, bin, sessions) {
  Sys.setenv(HOME = home, SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"),
             PATH = paste(bin, Sys.getenv("PATH"), sep = ":"),
             SHINYASSISTANTUI_KIRO_SESSIONS_DIR = sessions)
  suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
  app <- shinyAssistantUI:::.claude_chat_app(project, prewarm = FALSE, backend = "kiro")
  shiny::runApp(app, host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(project = project, port = port, home = home, bin = bin, sessions = sessions),
stdout = out, stderr = err, supervise = TRUE)
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() app)
on.exit(cleanup(), add = TRUE)
for (i in 1:200) {
  if (!app$is_alive()) break
  if (file.exists(err) && any(grepl("Listening on", readLines(err, warn = FALSE)))) break
  Sys.sleep(0.25)
}
if (!app$is_alive()) { cat(tail(readLines(err, warn = FALSE), 30), sep = "\n"); stop("app failed to boot") }

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-64s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
b <- ChromoteSession$new(width = 1300, height = 820)
errs <- character()
b$Runtime$enable()
b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, "exception"))
ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 10) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.15) }; FALSE }
shot <- function(name) if (nzchar(shots)) writeBin(
  jsonlite::base64_dec(b$Page$captureScreenshot(format = "png")$data), file.path(shots, paste0(name, ".png")))
click <- function(sel) ev(sprintf("(()=>{const e=document.querySelector(%s);if(!e)return false;e.click();return true})()", toJSON(sel, auto_unbox = TRUE)))
send <- function(text) {
  ev("(()=>{const e=document.querySelector('.aui-lexical-input[contenteditable=true]');e.focus();return 1})()"); Sys.sleep(0.2)
  b$Input$insertText(text = text); Sys.sleep(0.2)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
}
chip <- "document.querySelector('[data-slot=aui_mcp_status]')"
drawer <- "document.querySelector('[data-slot=aui_inspector]')"
row <- function(name) sprintf("document.querySelector('[data-slot=aui_inspector] [data-server=%s]')", name)

b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
waitf("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 40)
chk("the MCP entry is offered with Kiro", waitf(paste0("!!", chip), 10))
send("mcp-servers")
chk("first reply arrives", waitf("!document.querySelector('[aria-label=\"Stop generating\"]')&&document.querySelectorAll('[data-role=assistant]').length>0", 30))
chk("status after the turn counts the failed server (amber)", waitf(paste0(
  chip, "?.getAttribute('data-severity')==='warn'&&/MCP \\d+\\/\\d+/.test(", chip, ".textContent)"), 10),
  ev(paste0(chip, "?.textContent")) %||% "")
click("[data-slot=aui_mcp_status]")
chk("popover lists the broken server", waitf("!!document.querySelector('[data-slot=aui_mcp_panel] [data-server=broken][data-status=failed]')", 5))
click("[data-slot=aui_mcp_open_panel]")
chk("Open in panel opens the MCP tab", waitf(paste0(drawer, "?.getAttribute('data-tab')==='mcp'"), 5))
servers <- unlist(ev(paste0("[...", drawer, ".querySelectorAll('[data-slot=aui_mcp_server]')].map(e=>e.getAttribute('data-server'))")))
chk("the tab lists every server Kiro reported", length(servers) >= 2L && "broken" %in% servers, paste(servers, collapse = ","))
ok_server <- setdiff(servers, "broken")[1]
chk("connected servers show their tool count", isTRUE(ev(paste0(row(ok_server), "?.querySelector('[data-slot=aui_mcp_tools]')?.textContent==='2 tools'"))))
error_text <- ev(paste0(row("broken"), "?.querySelector('[data-slot=aui_mcp_error]')?.textContent")) %||% ""
chk("the failure reason is shown, URL and token scrubbed",
    grepl("ENOENT", error_text) && !grepl("example.invalid|token=gate", error_text), error_text)
chk("Kiro offers no Enable/Disable", isTRUE(ev(paste0("!", drawer, ".querySelector('[data-slot=aui_mcp_toggle]')"))))
chk("every server offers Reconnect", isTRUE(ev(paste0(drawer, ".querySelectorAll('[data-slot=aui_mcp_reconnect]').length===", length(servers)))))
shot("10-kiro-mcp-tab")
click(sprintf("[data-slot=aui_inspector] [data-server=%s] [data-slot=aui_mcp_reconnect]", ok_server))
chk("Reconnect shows progress", waitf(paste0("!!", row(ok_server), "?.querySelector('[data-slot=aui_mcp_busy]')"), 4))
chk("Reconnect settles to connected", waitf(paste0(row(ok_server), "?.getAttribute('data-status')==='connected'&&!",
                                                   row(ok_server), ".querySelector('[data-slot=aui_mcp_busy]')"), 10))
click("[data-slot=aui_inspector] [data-server=broken] [data-slot=aui_mcp_reconnect]")
chk("Reconnecting the broken server leaves it failed", waitf(paste0(row("broken"), "?.getAttribute('data-status')==='failed'&&!",
                                                                    row("broken"), ".querySelector('[data-slot=aui_mcp_busy]')"), 10))
shot("11-kiro-mcp-after-reconnect")
page_text <- ev("document.documentElement.outerHTML")
chk("nothing secret or internal reaches the page", is.character(page_text) && !grepl("token=gate|example.invalid|krn:session", page_text))
chk("the MCP actions add no chat bubbles", isTRUE(ev("!document.body.innerText.includes('MCP server')")))
chk("0 page exceptions", length(errs) == 0L, paste(head(errs, 3), collapse = ","))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("INSPECTOR_MCP_KIRO_DONE\n")

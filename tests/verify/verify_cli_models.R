# 0.5.8.9019 gate: the composer model picker shows the Claude CLI's own model
# list. Real installed package + ClaudeAgentSDK + headless Chromium against a
# local fake Claude CLI (tests/verify/fixtures/claude_cli_models.py) whose
# initialize response carries `models`; temporary HOME, no provider.
#   AUI_VERIFY_LIB=<temp library> Rscript tests/verify/verify_cli_models.R
# Phase A: before connect the picker lists the built-in tiers; after the
#   prewarmed client connects it lists the CLI's display names and descriptions
#   (Default first); choosing "Fable" and "claude-opus-5.5[1m]" sends set_model
#   with the CLI values "fable" and "opus"; the trigger shows the new name.
# Phase B: the thread starts on "sonnet" and the CLI does not offer it: the
#   picker keeps it selected, marked "(not offered by the CLI)", and no
#   set_model is sent.
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
`%||%` <- function(x, y) if (is.null(x) || !length(x)) y else x
repo <- normalizePath(".")
lib <- Sys.getenv("AUI_VERIFY_LIB", "")
if (nzchar(lib)) .libPaths(c(normalizePath(lib), .libPaths()))
cat("INSTALL=", normalizePath(find.package("shinyAssistantUI")), " VERSION=",
    as.character(packageVersion("shinyAssistantUI")), "\n", sep = "")

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok); cat(sprintf("[%s] %-66s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}
chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), "--disable-dev-shm-usage",
                                   "--no-sandbox", "--disable-gpu")))

run_phase <- function(phase, initial_model = NULL, drop = "") {
  root <- normalizePath(tempfile(paste0("cli-models-", phase, "-")), mustWork = FALSE)
  dir.create(file.path(root, ".shinyassistantui"), recursive = TRUE, mode = "0700")
  root <- normalizePath(root)
  port <- httpuv::randomPort()
  stderr <- file.path(root, "app.err")
  app <- callr::r_bg(function(repo, root, port, lib, initial_model, drop) {
    if (nzchar(lib)) .libPaths(c(lib, .libPaths()))
    Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = file.path(root, "claude-config"),
               CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1", AUI_CM_INIT_DELAY = "4",
               AUI_CM_DROP = drop, SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"))
    bin <- file.path(root, "bin"); dir.create(bin)
    stopifnot(file.copy(file.path(repo, "tests/verify/fixtures/claude_cli_models.py"),
                        file.path(bin, "claude")))
    Sys.chmod(file.path(bin, "claude"), "0755")
    Sys.setenv(PATH = paste(bin, Sys.getenv("PATH"), sep = .Platform$path.sep))
    suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI); library(ClaudeAgentSDK) })
    message("INSTALL=", normalizePath(find.package("shinyAssistantUI")))
    project <- file.path(root, "project"); dir.create(project)
    handler <- make_claude_handler(
      options = ClaudeAgentOptions(cwd = project, include_partial_messages = TRUE,
                                   permission_mode = "default", model = initial_model),
      session_map_path = file.path(root, "session-map.rds")
    )
    onStop(attr(handler, "cleanup"))
    ui <- bslib::page_fluid(tags$head(tags$link(rel = "icon", href = "data:,")),
                            assistantUIOutput("chat", height = "94vh"))
    server <- function(input, output, session) {
      assistantUIServer("chat", handler, prewarm = TRUE, working_dir = project)
    }
    runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
  }, args = list(repo = repo, root = root, port = port, lib = if (nzchar(lib)) normalizePath(lib) else "",
                 initial_model = initial_model, drop = drop),
  supervise = TRUE, stderr = stderr, stdout = file.path(root, "app.out"))
  b <- NULL
  cleanup <- make_verification_cleanup(function() b, function() app)
  on.exit({ cleanup(); unlink(root, recursive = TRUE) }, add = TRUE)
  for (i in 1:300) {
    if (!app$is_alive() || (file.exists(stderr) &&
        any(grepl("Listening on", readLines(stderr, warn = FALSE), fixed = TRUE)))) break
    Sys.sleep(0.1)
  }
  b <- ChromoteSession$new(width = 1280, height = 900)
  errs <- character()
  b$Runtime$enable()
  b$Runtime$exceptionThrown(callback_ = function(m) errs <<- c(errs, m$exceptionDetails$text %||% "exception"))
  ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
  waitf <- function(js, secs = 20) {
    t <- Sys.time() + secs
    while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(0.2) }
    FALSE
  }
  q <- function(x) as.character(toJSON(x, auto_unbox = TRUE))
  trigger <- "(document.querySelector('[data-slot=model-selector-trigger]')?.innerText||'')"
  items <- function() ev("[...document.querySelectorAll('[data-slot=model-selector-item]')].map(e=>{const s=e.querySelectorAll('span.truncate');return {name:s[0]?.innerText||'',title:s[0]?.title||'',desc:s[1]?.innerText||''}})") %||% list()
  names_of <- function(x) vapply(x, function(i) i$name %||% "", character(1))
  open_picker <- function() isTRUE(ev("(()=>{const t=document.querySelector('[data-slot=model-selector-trigger]');if(!t)return false;t.click();return true})()")) &&
    waitf("document.querySelectorAll('[data-slot=model-selector-item]').length>0", 5)
  close_picker <- function() {
    b$Input$dispatchKeyEvent(type = "keyDown", key = "Escape", code = "Escape", windowsVirtualKeyCode = 27L)
    b$Input$dispatchKeyEvent(type = "keyUp", key = "Escape", code = "Escape", windowsVirtualKeyCode = 27L)
    waitf("document.querySelectorAll('[data-slot=model-selector-item]').length===0", 5)
  }
  choose <- function(name) open_picker() &&
    isTRUE(ev(sprintf("(()=>{const e=[...document.querySelectorAll('[data-slot=model-selector-item]')].find(x=>x.querySelector('span.truncate')?.innerText===%s);if(!e)return false;e.click();return true})()", q(name))))
  controls <- function() {
    path <- file.path(root, "controls.log")
    if (!file.exists(path)) return(list())
    lapply(readLines(path, warn = FALSE), fromJSON, simplifyVector = FALSE)
  }
  set_models <- function() vapply(Filter(function(x) identical(x$subtype, "set_model"), controls()),
                                   function(x) x$model %||% "", character(1))
  cli_ready <- "[...document.querySelectorAll('[data-slot=model-selector-item]')].some(e=>e.innerText.includes('Default (recommended)'))"

  b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
  chk(paste(phase, "picker mounts"), waitf("!!document.querySelector('[data-slot=model-selector-trigger]')", 40))
  if (identical(phase, "A")) {
    chk("A: before connect the picker lists the built-in tiers",
        open_picker() && identical(names_of(items()), c("Default", "Haiku", "Sonnet", "Opus")),
        paste(names_of(items()), collapse = " | "))
    close_picker()
    seen_init <- function() any(vapply(controls(), function(x) identical(x$subtype, "initialize"), logical(1)))
    t <- Sys.time() + 30
    while (Sys.time() < t && !seen_init()) Sys.sleep(0.2)
    chk("A: the prewarmed client sent initialize to the fake CLI", seen_init())
    ok <- FALSE
    t <- Sys.time() + 40
    while (Sys.time() < t && !ok) { ok <- open_picker() && isTRUE(ev(cli_ready)); if (!ok) { close_picker(); Sys.sleep(0.5) } }
    got <- items()
    chk("A: after connect the picker lists the CLI models, Default first",
        identical(names_of(got), c("Default (recommended)", "claude-opus-5.5[1m]", "Fable",
                                   "claude-sonnet-5.5[1m]", "claude-haiku-4.5")),
        paste(names_of(got), collapse = " | "))
    opus <- Filter(function(i) identical(i$name, "claude-opus-5.5[1m]"), got)
    chk("A: description is secondary text; name has a tooltip",
        length(opus) == 1L && identical(opus[[1]]$desc, "Custom Opus model (1M context)") &&
          identical(opus[[1]]$title, "claude-opus-5.5[1m]"))
    close_picker()
    chk("A: choose Fable sends set_model fable", choose("Fable") &&
          waitf(sprintf("%s.includes('Fable')", trigger), 15) && identical(tail(set_models(), 1), "fable"),
        paste(set_models(), collapse = ","))
    chk("A: choose claude-opus-5.5[1m] sends set_model opus", choose("claude-opus-5.5[1m]") &&
          waitf(sprintf("%s.includes('claude-opus-5.5[1m]')", trigger), 15) &&
          identical(tail(set_models(), 1), "opus"),
        paste(set_models(), collapse = ","))
  } else {
    ok <- FALSE
    t <- Sys.time() + 40
    while (Sys.time() < t && !ok) { ok <- open_picker() && isTRUE(ev(cli_ready)); if (!ok) { close_picker(); Sys.sleep(0.5) } }
    got <- items()
    chk("B: CLI list arrives without sonnet", ok && !any(grepl("sonnet", names_of(got), ignore.case = TRUE) &
                                                         !grepl("not offered", names_of(got))),
        paste(names_of(got), collapse = " | "))
    chk("B: sonnet stays selected, marked not offered",
        identical(tail(names_of(got), 1), "Sonnet (not offered by the CLI)") &&
          grepl("Sonnet (not offered by the CLI)", ev(trigger) %||% "", fixed = TRUE),
        ev(trigger) %||% "")
    close_picker()
    Sys.sleep(1)
    chk("B: no set_model sent", length(set_models()) == 0L, paste(set_models(), collapse = ","))
  }
  chk(paste(phase, "no page exceptions"), !length(errs), paste(head(errs, 3), collapse = " | "))
  if (length(fail)) cat(tail(readLines(stderr, warn = FALSE), 30), sep = "\n")
}

run_phase("A")
run_phase("B", initial_model = "sonnet", drop = "sonnet")
cat(if (length(fail)) sprintf("\nFAILED %d: %s\n", length(fail), paste(fail, collapse = "; ")) else "\nALL PASS\n")
quit(status = if (length(fail)) 1L else 0L)

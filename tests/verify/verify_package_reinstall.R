#!/usr/bin/env Rscript
# Plan 210 (LOCAL-005) — the package is reinstalled while the addin's Background
# Job runs. Before: the next page load failed in addResourcePath ("Couldn't
# normalize path") and the Viewer stayed blank. Now the Job serves its page from its
# own copy of the assets, the open page shows a banner, a newly opened page still
# renders (with the banner) and Quit stops the Job.
#
# The Job runs the way RStudio runs it (`.claude_run_in_job`) from a PRIVATE copy of
# the build under test (`<work>/lib`), with a temporary HOME; the "reinstall" moves
# that copy into `00LOCK-shinyAssistantUI` (what R CMD INSTALL does), then puts a
# newer one in place. No real library is touched.
#   R_LIBS=<lib with this build> Rscript tests/verify/verify_package_reinstall.R
# AUI_SOURCE_LIB: library holding the build to copy (default: first entry of R_LIBS).
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({ library(chromote); library(callr) })
`%||%` <- function(x, y) if (is.null(x)) y else x

source_lib <- Sys.getenv("AUI_SOURCE_LIB", strsplit(Sys.getenv("R_LIBS"), ":", fixed = TRUE)[[1]][1] %||% "")
if (!nzchar(source_lib) || !dir.exists(file.path(source_lib, "shinyAssistantUI")))
  stop("Set R_LIBS (or AUI_SOURCE_LIB) to a library holding the build under test.")
home_lib <- normalizePath("~/R/x86_64-pc-linux-gnu-library/4.4", mustWork = FALSE)
if (identical(normalizePath(source_lib, mustWork = FALSE), home_lib))
  stop("Refusing to use the Home library; install the build into a temporary library.")
version <- read.dcf(file.path(source_lib, "shinyAssistantUI", "DESCRIPTION"), fields = "Version")[[1]]
cat("build under test:", version, "from", source_lib, "\n")

work <- tempfile("package-reinstall-")
lib <- file.path(work, "lib")
dir.create(lib, recursive = TRUE); dir.create(file.path(work, "home"))
stopifnot(file.copy(file.path(source_lib, "shinyAssistantUI"), lib, recursive = TRUE))
pkg <- file.path(lib, "shinyAssistantUI")
lock <- file.path(lib, "00LOCK-shinyAssistantUI")
project <- file.path(work, "project"); dir.create(project)
spec <- file.path(work, "spec.rds")
saveRDS(list(project = normalizePath(project), prewarm = FALSE, permission_mode = "default",
             .claude_bg_nonce = "nonce-reinstall", .claude_bg_mode = "chat"), spec)
port <- httpuv::randomPort()
log_path <- file.path(work, "job.log")
proc <- callr::r_bg(function(spec, port, work, log_path) {
  Sys.setenv(SHINYASSISTANTUI_HOME = file.path(work, "storage"), HOME = file.path(work, "home"))
  options(shinyAssistantUI.instance_refresh_secs = 2)
  stopifnot(startsWith(find.package("shinyAssistantUI"), file.path(work, "lib")))
  run <- getFromNamespace(".claude_run_in_job", "shinyAssistantUI")
  run(spec, port, log_path = log_path, nonce = "nonce-reinstall", mode = "chat")
}, args = list(spec = spec, port = port, work = work, log_path = log_path),
libpath = c(lib, .libPaths()), supervise = TRUE,
stdout = file.path(work, "app.out"), stderr = file.path(work, "app.err"))
for (i in 1:300) {
  if (!proc$is_alive() || tryCatch({ readLines(sprintf("http://127.0.0.1:%d/", port), warn = FALSE); TRUE },
                                   error = function(e) FALSE)) break
  Sys.sleep(0.1)
}
b <- NULL
cleanup <- make_verification_cleanup(function() b, function() proc)
on.exit({ cleanup(); unlink(work, recursive = TRUE, force = TRUE) }, add = TRUE)

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-66s %s\n", if (ok) "PASS" else "FAIL", name, paste(detail, collapse = " ")))
  if (!ok) fail <<- c(fail, name)
}
app_out <- function() paste(c(
  if (file.exists(file.path(work, "app.out"))) readLines(file.path(work, "app.out"), warn = FALSE),
  if (file.exists(file.path(work, "app.err"))) readLines(file.path(work, "app.err"), warn = FALSE)
), collapse = "\n")
shots <- Sys.getenv("AUI_SHOTS", file.path(tempdir(), "aui-package-reinstall-shots"))
dir.create(shots, recursive = TRUE, showWarnings = FALSE)

b <- ChromoteSession$new(width = 1000, height = 720)
ev <- function(js, s = b) tryCatch(s$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
waitf <- function(js, secs = 20, s = b) { t <- Sys.time() + secs; while (Sys.time() < t) { if (isTRUE(ev(js, s))) return(TRUE); Sys.sleep(0.25) }; FALSE }
mounted <- "!!document.querySelector('.aui-lexical-input[contenteditable=true]')"
banner_state <- "(()=>{const e=document.querySelector('[data-slot=aui_package_changed]');return e?e.getAttribute('data-state'):null})()"
banner_text <- "(()=>{const e=document.querySelector('[data-slot=aui_package_changed_text]');return e?e.textContent:null})()"
shot <- function(name, s = b) tryCatch(s$screenshot(file.path(shots, name), show = FALSE), error = function(e) NULL)
open_page <- function(s = b) { invisible(s$Page$navigate(sprintf("http://127.0.0.1:%d/", port))); Sys.sleep(1); waitf(mounted, 40, s) }

chk("the Job page mounts", open_page())
chk("no banner while the package is unchanged", is.null(ev(banner_state)))

# 1) R CMD INSTALL moves the installed package aside and starts writing a new one.
dir.create(lock)
stopifnot(file.rename(pkg, file.path(lock, "shinyAssistantUI")))
chk("the open page shows 'being reinstalled'", waitf(sprintf("%s==='reinstalling'", banner_state), 20), ev(banner_text))
chk("the banner names the running version and is agent-neutral",
    grepl(version, ev(banner_text) %||% "", fixed = TRUE) && !grepl("Claude", ev(banner_text) %||% ""))
shot("01-open-page-reinstalling.png")

# 2) A page opened now (Viewer restore, reopen from the Addins menu) still renders.
b2 <- b$new_session(width = 1000, height = 720)
http_status <- tryCatch({
  con <- url(sprintf("http://127.0.0.1:%d/", port)); on.exit(close(con), add = TRUE)
  length(readLines(con, warn = FALSE))
}, error = function(e) 0L)
chk("the page HTML is still served during the reinstall", http_status > 0L, http_status)
chk("a page opened during the reinstall renders (no blank Viewer)", open_page(b2), substr(ev("document.body.innerText", b2) %||% "", 1, 80))
chk("...and starts with the banner", waitf(sprintf("%s==='reinstalling'", banner_state), 15, b2), ev(banner_state, b2))
chk("no addResourcePath failure in the Job output", !grepl("Couldn't normalize path", app_out(), fixed = TRUE))
shot("02-new-page-during-reinstall.png", b2)

# 3) The new version is in place.
stopifnot(file.copy(file.path(lock, "shinyAssistantUI"), lib, recursive = TRUE))
desc <- file.path(pkg, "DESCRIPTION")
d <- readLines(desc)
d <- sub("^Version: .*", "Version: 0.5.7.9999", d)
d <- sub("^Built: .*", "Built: R 4.4.3; ; 2026-12-06 23:59:59 UTC; unix", d)
writeLines(d, desc)
unlink(lock, recursive = TRUE)
chk("the banner switches to 'updated to 0.5.7.9999'",
    waitf(sprintf("%s==='updated'", banner_state), 20) && grepl("updated to 0.5.7.9999", ev(banner_text) %||% "", fixed = TRUE),
    ev(banner_text))
chk("the second page follows too", waitf(sprintf("%s==='updated'", banner_state), 20, b2))
shot("03-updated.png")
job_log <- if (file.exists(log_path)) readLines(log_path, warn = FALSE) else character()
changes <- grep("event=package_changed", job_log, value = TRUE)
chk("the Job log records each change once",
    length(changes) == 2L && grepl("reason=reinstalling", changes[1]) && grepl("reason=updated", changes[2]),
    sub(".*(event=[a-z_]+).*(reason=[a-z]+).*", "\\1 \\2", changes))
chk("the Job output tells the user to quit and reopen", grepl("Quit the addin and reopen it", app_out(), fixed = TRUE))
try(b2$close(), silent = TRUE)

# 4) Quit from the banner stops the Job.
ev("document.querySelector('[data-slot=aui_package_changed_quit]').click()"); Sys.sleep(0.5)
ev("document.querySelector('[data-slot=aui_addin_quit_confirm_button]').click()")
t_end <- Sys.time() + 20
while (proc$is_alive() && Sys.time() < t_end) Sys.sleep(0.25)
chk("Quit in the banner stops the Job", !proc$is_alive())
job_log <- if (file.exists(log_path)) readLines(log_path, warn = FALSE) else character()
chk("the Job exit is recorded as a quit", any(grepl("reason=quit", job_log, fixed = TRUE)), tail(job_log, 1))

cat(sprintf("\nverify_package_reinstall: %d failed | build %s | shots %s\n", length(fail), version, shots))
if (length(fail)) {
  cat("--- app output tail ---\n", paste(tail(strsplit(app_out(), "\n")[[1]], 30), collapse = "\n"), "\n")
  quit(status = 1L, save = "no")
}

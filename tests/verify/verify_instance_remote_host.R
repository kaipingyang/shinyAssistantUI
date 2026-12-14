#!/usr/bin/env Rscript
# Plan 211 (0.5.7.9053): a probe from another host (Workbench session, Pod) never
# records a live Job as `vanished` or removes its instance file; a dead Job on this
# host still is. Runs addin_status() in a fresh R process of the build under test,
# with a temporary HOME and storage folder. On 0.5.7.9052 the remote Job is swept
# (2026-12-07: a release check did this to a running Job).
#   R_LIBS=<lib with this build> Rscript tests/verify/verify_instance_remote_host.R
# Keep R children away from the user's RStudio (helper sits next to this script).
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source(file.path(dirname(normalizePath(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[[1L]]))), "ide_isolation.R"))
suppressPackageStartupMessages({ library(callr); library(jsonlite) })
work <- tempfile("instance-host-"); dir.create(file.path(work, "home"), recursive = TRUE)
on.exit(unlink(work, recursive = TRUE), add = TRUE)
storage <- file.path(work, "storage")
lib <- Sys.getenv("AUI_VERIFY_LIB", Sys.getenv("R_LIBS"))

fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  cat(sprintf("[%s] %-66s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}

out <- callr::r(function(storage) {
  suppressPackageStartupMessages(library(shinyAssistantUI))
  dir <- shinyAssistantUI:::.aui_storage_path("logs")
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  utc <- function(t) format(t, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
  host <- if (exists(".aui_host_id", asNamespace("shinyAssistantUI")))
    shinyAssistantUI:::.aui_host_id() else "this-host"
  make <- function(name, host_id, updated) {
    log <- file.path(dir, paste0(name, ".log"))
    shinyAssistantUI:::.claude_bg_log_event(log, "starting", mode = "workspace", port = 5200L)
    path <- shinyAssistantUI:::.aui_instance_path(log)
    shinyAssistantUI:::.aui_instance_write_json(path, list(
      pid = 2147483000L, start_token = "other", host = "127.0.0.1", port = 5200L, mode = "workspace",
      host_id = host_id, updated_at = utc(updated), log = log))
    list(log = log, path = path)
  }
  remote <- make("claude-workspace-remote-g1-p5201", "other-pod/pid:[4026531836]", Sys.time())
  local_dead <- make("claude-workspace-local-g1-p5202", host, Sys.time() - 3600)
  printed <- utils::capture.output(status <- addin_status(probe = FALSE))
  ev <- function(log) vapply(shinyAssistantUI:::.aui_lifecycle_rows(log), function(r) r$event, "")
  list(version = as.character(utils::packageVersion("shinyAssistantUI")),
       lib = dirname(find.package("shinyAssistantUI")),
       remote_kept = file.exists(remote$path), remote_events = ev(remote$log),
       local_kept = file.exists(local_dead$path), local_events = ev(local_dead$log),
       printed = printed)
}, args = list(storage = storage), libpath = c(lib, .libPaths()),
env = c(callr::rcmd_safe_env(), HOME = file.path(work, "home"), SHINYASSISTANTUI_HOME = storage,
        R_LIBS = lib))

cat("build:", out$version, "from", out$lib, "\n")
chk("the build under test is loaded from the given library",
    nzchar(lib) && identical(normalizePath(out$lib), normalizePath(strsplit(lib, ":")[[1]][[1]])), out$lib)
chk("a live Job on another host keeps its instance file", out$remote_kept)
chk("a live Job on another host is not recorded as vanished",
    identical(out$remote_events, "starting"), paste(out$remote_events, collapse = ","))
chk("addin_status() says the Job runs on another host",
    any(grepl("another host", out$printed, fixed = TRUE)), paste(utils::tail(out$printed, 4), collapse = " | "))
chk("a dead Job on this host is still recorded as vanished and removed",
    !out$local_kept && identical(out$local_events, c("starting", "vanished")),
    paste(out$local_events, collapse = ","))
if (length(fail)) stop("FAILED: ", paste(fail, collapse = ", "))
cat("INSTANCE_REMOTE_HOST_DONE\n")

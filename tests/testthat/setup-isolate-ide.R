# No test may reach the developer's real RStudio. Run from an RStudio terminal (or by
# an agent started there), R inherits the session's IPC variables, so
# rstudioapi::isAvailable(child_ok = TRUE) is TRUE and calls such as navigateToFile()
# or filesPaneNavigate() go to the real IDE ("Error navigating to /tmp/Rtmp...").
# Clear every variable rstudioapi (0.19.0) uses to find the IDE: the background-job
# IPC files and secret (isBackgroundJob(), callRemote()), the Workbench job flag
# (isWorkbenchJob()), the Workbench RPC address and cookie (callWorkbenchRPC(),
# getRPCCookie()), and RStudio's session/postback markers. callr/processx children
# inherit the cleared environment. Tests that need an IDE mock rstudioapi or set
# their own fake IPC files. Keep in step with tests/verify/ide_isolation.R.
aui_test_ide_vars <- c(
  "RSTUDIO", "RS_RPOSTBACK_PATH", "RSTUDIO_SESSION_STREAM",
  "RSTUDIOAPI_IPC_REQUESTS_FILE", "RSTUDIOAPI_IPC_RESPONSE_FILE", "RSTUDIOAPI_IPC_SHARED_SECRET",
  "RSTUDIO_WORKBENCH_JOB",
  "RS_SERVER_ADDRESS", "RS_SESSION_RPC_COOKIE", "PWB_SESSION_RUNTIME_DIR"
)
withr::local_envvar(
  stats::setNames(rep(NA_character_, length(aui_test_ide_vars)), aui_test_ide_vars),
  .local_envir = testthat::teardown_env()
)

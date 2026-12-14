# Keep verification scripts and every R process they start away from the user's
# RStudio. A script run from an RStudio terminal or by an agent inherits the session's
# IPC variables; rstudioapi::isAvailable(child_ok = TRUE) is then TRUE and calls such as
# navigateToFile() or filesPaneNavigate() reach the real IDE ("Error navigating to
# /tmp/Rtmp..."). callr, processx and system2 children inherit this process's
# environment, so clearing it here covers them too. Workbench pods do not set these
# variables, so behaviour there is unchanged. Keep the list in step with
# tests/testthat/setup-isolate-ide.R. Safe to source more than once.
#
# rstudioapi 0.19.0 reads:
#   RSTUDIOAPI_IPC_REQUESTS_FILE   isBackgroundJob() -> isJob() -> callRemote()
#   RSTUDIOAPI_IPC_RESPONSE_FILE   callRemote()
#   RSTUDIOAPI_IPC_SHARED_SECRET   callRemote()
#   RSTUDIO_WORKBENCH_JOB          isWorkbenchJob() -> isJob() -> callRemote()
#   RS_SERVER_ADDRESS              callWorkbenchRPC()
#   RS_SESSION_RPC_COOKIE          getRPCCookie() (Workbench RPC)
#   PWB_SESSION_RUNTIME_DIR        getRPCCookie() (Workbench RPC)
# RStudio's own helpers and other packages read:
#   RSTUDIO, RS_RPOSTBACK_PATH, RSTUDIO_SESSION_STREAM (rpostback to the session)
.aui_ide_ipc_vars <- c(
  "RSTUDIO", "RS_RPOSTBACK_PATH", "RSTUDIO_SESSION_STREAM",
  "RSTUDIOAPI_IPC_REQUESTS_FILE", "RSTUDIOAPI_IPC_RESPONSE_FILE", "RSTUDIOAPI_IPC_SHARED_SECRET",
  "RSTUDIO_WORKBENCH_JOB",
  "RS_SERVER_ADDRESS", "RS_SESSION_RPC_COOKIE", "PWB_SESSION_RUNTIME_DIR"
)
Sys.unsetenv(.aui_ide_ipc_vars)

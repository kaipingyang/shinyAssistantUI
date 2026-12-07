# Plan 195: no test may read or write the developer's real home folders
# (~/.shinyassistantui, ~/.claude_addin, the R user cache). Tests that need a
# particular layout still set their own temporary HOME on top of this one.
isolated_home <- tempfile("aui-test-home-")
dir.create(isolated_home, recursive = TRUE)
withr::local_envvar(
  HOME = isolated_home,
  SHINYASSISTANTUI_HOME = file.path(isolated_home, ".shinyassistantui"),
  R_USER_CACHE_DIR = file.path(isolated_home, ".cache"),
  R_USER_DATA_DIR = file.path(isolated_home, ".local", "share"),
  R_USER_CONFIG_DIR = file.path(isolated_home, ".config"),
  .local_envir = testthat::teardown_env()
)
withr::defer(unlink(isolated_home, recursive = TRUE, force = TRUE), envir = testthat::teardown_env())

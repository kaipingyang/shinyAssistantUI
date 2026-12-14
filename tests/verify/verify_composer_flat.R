# Plan 77: legacy Plan 45 flat/single-row contract was intentionally replaced.
# Keep this entry point for callers, but run the canonical compact two-row gate.
# Run it as its own process: source() made the gate's top-level on.exit() fire right
# after it was registered, killing the fixture app before it booted (9056).
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")  # keep R children away from the user's RStudio
status <- system2(file.path(R.home("bin"), "Rscript"), "tests/verify/verify_compact_controls.R")
quit(save = "no", status = status)

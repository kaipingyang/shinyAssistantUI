# Plan 77: legacy Plan 45 flat/single-row contract was intentionally replaced.
# Keep this entry point for callers, but run the canonical compact two-row gate.
# Run it as its own process: source() made the gate's top-level on.exit() fire right
# after it was registered, killing the fixture app before it booted (9056).
source("tests/verify/ide_isolation.R")  # keep R children away from the user's RStudio
status <- system2(file.path(R.home("bin"), "Rscript"), "tests/verify/verify_compact_controls.R")
quit(save = "no", status = status)

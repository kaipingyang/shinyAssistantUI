# OPT-022: fake `kiro-cli` shell script (version, acp --help, update --check, update).
# Never the real CLI; never a real `kiro-cli update`.

# engine: TRUE / FALSE, or "auto" (listed only while the version is >= 3, so an
# upgrade from 2.x gains it).
fake_kiro_cli <- function(version = "3.7.1", engine = TRUE, check = "latest",
                          update = "ok:3.8.0", dir = tempfile("fake-kiro-cli-")) {
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  writeLines(version, file.path(dir, "version"))
  flag <- "echo '      --agent-engine <ENGINE>   Agent engine to use: \"v2\" or \"v3\"'"
  engine_line <- if (identical(engine, "auto")) {
    sprintf("case \"$(cat \"$D/version\")\" in [3-9].*) %s ;; esac", flag)
  } else if (isTRUE(engine)) flag else "true"
  check_lines <- switch(
    sub(":.*$", "", check),
    latest = c("echo 'Checking for updates...'", "echo 'You are already on the latest version'"),
    available = c("echo 'Checking for updates...'",
                  sprintf("echo \"Update available: $(cat \"$D/version\") → %s\"",
                          sub("^available:", "", check))),
    fail = c("echo 'network unreachable' >&2", "exit 3")
  )
  update_lines <- switch(
    sub(":.*$", "", update),
    ok = c("sleep 0.2", sprintf("echo %s > \"$D/version\"", sub("^ok:", "", update)),
           "touch \"$0\"", "echo 'Updated kiro-cli'"),
    fail = c("echo 'Updating...'", "echo 'permission denied: /opt/kiro' >&2", "exit 1"),
    hang = c("sleep 30")
  )
  script <- c(
    "#!/bin/sh",
    sprintf("D=%s", shQuote(dir)),
    "echo \"$*\" >> \"$D/calls.log\"",
    "case \"$1\" in",
    "  --version) echo \"kiro-cli $(cat \"$D/version\")\" ;;",
    "  acp)",
    "    echo 'Start Agent Client Protocol (ACP) agent'",
    "    echo '      --model <MODEL>'",
    paste0("    ", engine_line),
    "    ;;",
    "  update)",
    "    if [ \"$2\" = \"--check\" ]; then",
    paste0("      ", check_lines),
    "    else",
    paste0("      ", update_lines),
    "    fi ;;",
    "esac"
  )
  path <- file.path(dir, "kiro-cli")
  writeLines(script, path)
  Sys.chmod(path, "0755")
  path
}

fake_kiro_calls <- function(path) {
  log <- file.path(dirname(path), "calls.log")
  if (file.exists(log)) readLines(log) else character()
}


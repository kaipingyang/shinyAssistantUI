# Shared settings for the release-check scripts. Sourced, not executed.
# Everything a run writes lives under its run directory ($RUN); nothing goes into the repository.

# No machine-specific path is written here (the repository is public). Every location comes
# from the environment or is derived from where this file sits; release-check.sh resolves them
# once and saves them to $RUN/state/config.sh, which the pod jobs read back (pod jobs do not
# inherit this session's environment). Overrides:
#   RELCHECK_REPO          checkout whose commits are exported (default: the one holding this file)
#   RELCHECK_NODE_MODULES  node_modules to link into the export (default: the checkout's, else the
#                          main worktree's)
#   RELCHECK_SIBLINGS_DIR  directory holding the sibling trees in $SIBLINGS (default: the main
#                          worktree's parent)
#   RELCHECK_DEP_LIB       library the dependencies are linked from, read only (default: the
#                          first entry of R_LIBS_USER)
#   RELCHECK_RUNS_DIR      where run directories go (default ~/pwb_runs)
#   RELCHECK_NODE          node binary, >= 24 (default: newest ~/.nvm/versions/node/v24.*)
#   RELCHECK_CHROME        Chrome for chromote (default /usr/bin/google-chrome)
#   PWB_RUN                Workbench job runner (default: the user-level workbench-jobs skill)
#   CLAUDE_KIRO_SOURCE     team copy of setup-claude-kiro for test-claude-kiro-copy.R (unset: skipped)
RELCHECK_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if [ -n "${RUN:-}" ] && [ -f "$RUN/state/config.sh" ]; then
  # shellcheck disable=SC1091
  source "$RUN/state/config.sh"
else
  REPO=${RELCHECK_REPO:-$(git -C "$RELCHECK_DIR" rev-parse --show-toplevel 2>/dev/null)}
  MAIN_REPO=$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
  MAIN_REPO=$(dirname "${MAIN_REPO:-$REPO/.git}")
  if [ -n "${RELCHECK_NODE_MODULES:-}" ]; then NODE_MODULES=$RELCHECK_NODE_MODULES
  elif [ -d "$REPO/node_modules" ]; then NODE_MODULES=$REPO/node_modules
  else NODE_MODULES=$MAIN_REPO/node_modules; fi
  SIBLINGS_DIR=${RELCHECK_SIBLINGS_DIR:-$(dirname "$MAIN_REPO")}
  HOME_LIB=${RELCHECK_DEP_LIB:-$(env -u RSTUDIO -u RS_RPOSTBACK_PATH -u RSTUDIOAPI_IPC_REQUESTS_FILE \
    -u RSTUDIOAPI_IPC_RESPONSE_FILE -u RSTUDIOAPI_IPC_SHARED_SECRET -u RSTUDIO_SESSION_STREAM \
    -u RSTUDIO_WORKBENCH_JOB -u RS_SERVER_ADDRESS -u RS_SESSION_RPC_COOKIE -u PWB_SESSION_RUNTIME_DIR \
    Rscript --vanilla -e 'cat(path.expand(strsplit(Sys.getenv("R_LIBS_USER"), ":")[[1L]][1L]))' 2>/dev/null)}
  RUNS_DIR=${RELCHECK_RUNS_DIR:-$HOME/pwb_runs}
  # Newest installed Node 24 (minor versions change on upgrade; do not pin one). NODE_BIN goes
  # first on PATH: a pod's system node may be far older and cannot run vitest/vite.
  NODE=${RELCHECK_NODE:-$(ls -d "$HOME"/.nvm/versions/node/v24.*/bin/node 2>/dev/null | sort -V | tail -1)}
  CHROME=${RELCHECK_CHROME:-/usr/bin/google-chrome}
  PWB_RUN=${PWB_RUN:-$HOME/.claude/skills/workbench-jobs/scripts/pwb_run.sh}
  CLAUDE_KIRO_SOURCE=${CLAUDE_KIRO_SOURCE:-}
  RUN_USER=${USER:-$(id -un)}
fi
NODE_BIN=$(dirname "${NODE:-/nonexistent/node}")

# save_config <file>: the resolved settings, for the pod jobs.
save_config() {
  local v
  for v in REPO MAIN_REPO NODE_MODULES SIBLINGS_DIR HOME_LIB RUNS_DIR NODE CHROME PWB_RUN \
           CLAUDE_KIRO_SOURCE RUN_USER; do
    printf '%s=%q\n' "$v" "${!v}"
  done > "$1"
}

# check_node: prints the version; non-zero (with a message) when Node 24+ is missing.
check_node() {
  local v major
  [ -n "$NODE" ] && [ -x "$NODE" ] || { echo "NODE_ERROR no Node 24 (set RELCHECK_NODE or install under ~/.nvm/versions/node/v24.*)"; return 1; }
  v=$("$NODE" --version 2>/dev/null); major=${v#v}; major=${major%%.*}
  case "$major" in ''|*[!0-9]*) echo "NODE_ERROR cannot read version of $NODE"; return 1;; esac
  [ "$major" -ge 24 ] || { echo "NODE_ERROR $NODE is $v; need >= 24"; return 1; }
  echo "NODE_OK $NODE $v"
}
SYS_PATH=/usr/local/bin:/usr/bin:/bin
# Sibling source trees that gates reach with "../<name>" from the package root.
SIBLINGS="ClaudeAgentSDK codeagent"
# Gates find the tree under test through AUI_SOURCE_ROOT (tests/verify/verify_root.R); isolated_env
# points it at the exported source.

# isolated_env <home-dir> <shots-dir> -- command...
# Runs a command with a clean environment: temporary HOME and storage, the run's private
# library only, no user .Renviron/.Rprofile, PATH without ~/.local/bin.
isolated_env() {
  local h=$1 shots=$2 t; shift 2
  mkdir -p "$h" "$shots"
  # TMPDIR must be short: Chrome puts its SingletonSocket under TMPDIR and aborts when the
  # Unix socket path passes 107 bytes ("Socket path too long"), which a TMPDIR under
  # $POD_TMP/<lane>/gate-home/<long gate name>/tmp did. $h/tmp links to the short directory.
  if [ -L "$h/tmp" ] && [ -d "$h/tmp" ]; then t=$(readlink "$h/tmp")
  else t=$(mktemp -d /tmp/rcXXXXXX) && ln -sfn "$t" "$h/tmp"; fi
  env -i \
    PATH="$NODE_BIN:$SYS_PATH" HOME="$h" USER="$RUN_USER" LOGNAME="$RUN_USER" \
    LANG=en_US.UTF-8 TZ=UTC TMPDIR="$t" \
    SHINYASSISTANTUI_HOME="$h/.shinyassistantui" \
    R_LIBS="$RUN/lib" AUI_VERIFY_LIB="$RUN/lib" AUI_SHOTS="$shots" \
    R_ENVIRON_USER="$RUN/empty.Renviron" R_PROFILE_USER="$RUN/relcheck.Rprofile" \
    CHROMOTE_CHROME="$CHROME" OPENBLAS_NUM_THREADS=1 NOT_CRAN=true \
    RELCHECK_RUN="$RUN" AUI_SOURCE_ROOT="$RUN/src/shinyAssistantUI" \
    ${CLAUDE_KIRO_SOURCE:+CLAUDE_KIRO_SOURCE="$CLAUDE_KIRO_SOURCE"} \
    "$@"
}

# preflight <label>: stop the job when the isolation does not hold. Writes $RUN/state/preflight-<label>.txt.
preflight() {
  local label=$1 out="$RUN/state/preflight-$1.txt" h="$POD_TMP/preflight-$1"
  mkdir -p "$h"
  {
    echo "cwd: $(pwd)"
    case "$(pwd)/" in "$REPO"/*) echo "FAIL cwd is inside the repository"; return 1;; esac
    isolated_env "$h" "$h/shots" bash -c '
      echo "HOME=$HOME"; echo "PATH=$PATH"
      case ":$PATH:" in *"/.local/bin"*) echo "FAIL PATH contains ~/.local/bin"; exit 1;; esac
      echo "node: $(command -v node) $(node --version)"
      case "$(node --version)" in v2[4-9].*|v[3-9][0-9].*) ;; *) echo "FAIL node on PATH is not >= 24"; exit 1;; esac
      echo "TMPDIR=$TMPDIR"; [ ${#TMPDIR} -le 40 ] || { echo "FAIL TMPDIR too long for Chrome sockets"; exit 1; }
      case "$HOME" in /home/*) echo "FAIL HOME is a real home"; exit 1;; esac
      Rscript --vanilla -e "p <- find.package(\"shinyAssistantUI\"); cat(\"package:\", p, as.character(packageVersion(\"shinyAssistantUI\")), \"\n\"); stopifnot(startsWith(normalizePath(p), normalizePath(Sys.getenv(\"R_LIBS\"))))"
    ' || { echo "FAIL isolated environment check"; return 1; }
    echo "PREFLIGHT_OK"
  } > "$out" 2>&1
  grep -q PREFLIGHT_OK "$out"
}

# wait_for <file> <timeout-secs>: 0 when the file appears, 1 on timeout.
wait_for() {
  local f=$1 t=$2 start; start=$(date +%s)
  until [ -e "$f" ]; do
    [ $(( $(date +%s) - start )) -ge "$t" ] && return 1
    sleep 5
  done
}

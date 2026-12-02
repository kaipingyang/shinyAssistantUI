#!/usr/bin/env bash
# setup.sh — guided installer for Claude Code on Kiro models (claude-kiro).
#
# Thin CLI front-end over lib/steps.sh; app.R drives the same engine.
#
# Usage:
#   ./setup.sh                 # interactive: show status, then fix what's missing
#   ./setup.sh check           # print status of every step
#   ./setup.sh install         # run all non-interactive steps (idempotent)
#   ./setup.sh <step>          # run one step: claude|onboarding|prereq|
#                              #   claude_kiro|kiro_rs|api_key|smoke
#   ./setup.sh api_key         # save your Kiro API key (asked without echo)
#   ./setup.sh smoke           # end-to-end test: one short request via claude-kiro
#
# After setup: run `claude-kiro` (plain `claude` is unchanged).

set -o pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/steps.sh
. "$HERE/lib/steps.sh"

C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_RED=$'\033[31m'; C_DIM=$'\033[2m'; C_OFF=$'\033[0m'

_render() {
  while IFS='|' read -r tag id state msg; do
    [ "$tag" = "STATUS" ] || { printf '%s\n' "$tag${id:+|$id}"; continue; }
    case "$state" in
      DONE)  printf '  %s✓%s %-12s %s\n' "$C_GREEN"  "$C_OFF" "$id" "$msg" ;;
      TODO)  printf '  %s○%s %-12s %s\n' "$C_DIM"    "$C_OFF" "$id" "$msg" ;;
      WARN)  printf '  %s!%s %-12s %s%s%s\n' "$C_YELLOW" "$C_OFF" "$id" "$C_YELLOW" "$msg" "$C_OFF" ;;
      ERROR) printf '  %s✗%s %-12s %s%s%s\n' "$C_RED"  "$C_OFF" "$id" "$C_RED" "$msg" "$C_OFF" ;;
    esac
  done
}

cmd_check() {
  echo "── Claude Code + Kiro setup status ──"
  check_all | _render
  echo "─────────────────────────────────────"
}

_run_step() {
  case "$1" in
    claude|onboarding|prereq|claude_kiro|kiro_rs|smoke) "do_$1" ;;
    api_key) _ask_key ;;
    *) echo "unknown step: $1" >&2; return 1 ;;
  esac
}

# api_key from a terminal: ask without echo. From a pipe (the GUI): stdin.
_ask_key() {
  if [ -t 0 ]; then
    local key
    cat >&2 <<'EOF'
Create a key at https://app.kiro.dev/settings/api-keys (sign in, create, copy
it: starts with ksk_, shown only once). Needs Kiro Pro/Pro+/Pro Max/Power.
Docs: https://kiro.dev/docs/getting-started/authentication/#api-key-authentication-cli
The key is saved as the  export KIRO_API_KEY=...  line of ~/.bashrc.
EOF
    printf 'Kiro API key (input hidden): ' >&2
    IFS= read -rs key; echo >&2
    printf '%s\n' "$key" | do_api_key
  else
    do_api_key
  fi
}

cmd_install() {
  echo "── Running setup (idempotent) ──"
  local step rc failed=""
  # A failed step does not stop the others: e.g. a Claude Code download that
  # fails must not leave an old claude-kiro in place (it looked like the
  # claude-kiro step itself never worked).
  for step in $INSTALL_STEPS; do
    printf '\n▶ %s\n' "$step"
    "do_$step" | _render
    rc=${PIPESTATUS[0]}
    # raw STATUS line right after each step, so the GUI can update step by step
    "check_$step" 2>/dev/null || true
    if [ "$rc" != 0 ]; then
      echo "${C_RED}✗ Step '$step' did not complete${C_OFF} — continuing with the other steps."
      failed="$failed $step"
    fi
  done
  echo ""
  cmd_check
  if [ -n "$failed" ]; then
    echo "${C_RED}✗ Not completed:${failed}.${C_OFF} Fix the errors above, then re-run:"
    echo "  ./setup.sh install     (completed steps are skipped)"
    return 1
  fi
}

cmd_interactive() {
  cmd_check
  echo ""
  if check_all | grep -E '^STATUS\|(claude|onboarding|prereq|claude_kiro|kiro_rs)\|' | grep -qE '\|(TODO|WARN|ERROR)\|'; then
    printf 'Run setup for missing steps now? [Y/n] '
    read -r ans
    case "$ans" in n|N) echo "aborted."; return 0 ;; *) cmd_install || return 1 ;; esac
  fi
  if ! check_api_key >/dev/null; then
    echo ""
    _ask_key | _render
  fi
  if ! check_smoke >/dev/null; then
    printf '\nRun the end-to-end test now (one short request)? [Y/n] '
    read -r ans
    case "$ans" in n|N) ;; *) do_smoke | _render ;; esac
  fi
  echo ""
  cmd_check
  echo "Next: open a new terminal and run 'claude-kiro'."
}

case "${1:-}" in
  ''|menu)      cmd_interactive ;;
  check|status) cmd_check ;;
  raw)          check_all ;;                        # STATUS lines only (GUI)
  check1)       "check_${2:?need a step id}" ;;      # one STATUS line (GUI)
  install|all)  cmd_install ;;
  claude|onboarding|prereq|claude_kiro|kiro_rs|api_key|smoke)
                _run_step "$1" | _render
                rc=${PIPESTATUS[0]}
                "check_$1" | _render
                exit "$rc" ;;
  models)       models_list "${2:-}" ;;              # SOURCE|… and MODEL|… lines; --refresh
  models-current) models_current ;;                  # CURRENT|role|id lines
  models-set)   shift; models_set "$@" ;;            # MAIN OPUS SONNET HAIKU
  model-test)   model_test "${2:?need a model id}" ;;
  models-test-all) models_test_all ;;                # TESTING|… / TEST|… per model
  settings-data) settings_data "${2:-}" ;;           # all the Settings dialog shows; --refresh
  -h|--help|help)
    sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) echo "unknown command: $1 (try: check | install | api_key | smoke)" >&2; exit 1 ;;
esac

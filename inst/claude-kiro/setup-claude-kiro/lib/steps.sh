#!/usr/bin/env bash
# steps.sh — idempotent step library for Claude Code + Kiro (kiro.rs) setup.
#
# Shared engine for the CLI (setup.sh) and the Shiny GUI (app.R).
# Every step exposes two functions:
#   check_<step>   -> prints one status line, returns 0 if DONE
#   do_<step>      -> performs the step idempotently, returns 0 on success
#
# Status line format (stdout, one line):
#   STATUS|<step_id>|<state>|<human message>
# where <state> is one of: DONE | TODO | WARN | ERROR
#
# Unlike the Copilot setup, nothing here touches ~/.claude/settings.json:
# `claude-kiro` points Claude Code at the local proxy only for its own run,
# so plain `claude` keeps whatever backend it had.
#
# The Kiro API key is never printed, logged or passed on a command line:
# do_api_key reads it from stdin and writes it as the
# `export KIRO_API_KEY=...` line of ~/.bashrc (kiro-cli's documented setup).

set -o pipefail

# ---- constants -------------------------------------------------------------
STEPS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHARED_CLAUDE_KIRO="$(cd "$STEPS_DIR/.." && pwd)/bin/claude-kiro"
LOCAL_BIN="$HOME/.local/bin"
# R/RStudio sessions often lack ~/.local/bin (claude, claude-kiro, kiro-cli) on PATH
case ":$PATH:" in *":$LOCAL_BIN:"*) ;; *) export PATH="$LOCAL_BIN:$PATH" ;; esac
CLAUDE_KIRO="$LOCAL_BIN/claude-kiro"
KIRO_HOME="${KIRO_RS_HOME:-$HOME/.local/opt/kiro-rs}"
KIRO_REPO="https://github.com/ZyphrZero/kiro.rs"
CLAUDE_JSON="$HOME/.claude.json"
STATE_DIR="$HOME/.local/share/claude-kiro-setup"
SMOKE_FILE="$STATE_DIR/smoke"

# ---- tiny helpers ----------------------------------------------------------
_status() { printf 'STATUS|%s|%s|%s\n' "$1" "$2" "$3"; }
_have()   { command -v "$1" >/dev/null 2>&1; }
_log()    { printf '%s\n' "$*" >&2; }

_kiro_version() {
  [ -x "$KIRO_HOME/kiro-rs" ] && "$KIRO_HOME/kiro-rs" --version 2>/dev/null | awk '{print $NF}'
}

# latest kiro.rs release tag without the leading v; empty when offline
_kiro_latest() {
  local url
  url="$(curl -fsSIL -m 5 -o /dev/null -w '%{url_effective}' "$KIRO_REPO/releases/latest" 2>/dev/null)" || return 0
  url="${url##*/}"
  case "$url" in v*) printf '%s' "${url#v}" ;; esac
}

# Where the Kiro key comes from, as claude-kiro sees it (~/.bashrc, then
# ~/.Renviron, then the environment). Asks the shared claude-kiro so the
# installer and the launcher always agree; prints KEY|... lines, never a key.
_key_status() { bash "$SHARED_CLAUDE_KIRO" --key-status 2>/dev/null; }

# 0 when claude-kiro would find a key (value not shown)
_key_present() { _key_status | grep -q '^KEY|used|'; }

# ============================================================================
# STEP 1: Claude Code CLI installed
# ============================================================================
check_claude() {
  if _have claude || [ -x "$LOCAL_BIN/claude" ]; then
    local v; v="$("$LOCAL_BIN/claude" --version 2>/dev/null || claude --version 2>/dev/null)"
    _status claude DONE "claude installed: ${v:-unknown}"
    return 0
  fi
  _status claude TODO "claude not found"
  return 1
}

do_claude() {
  if check_claude >/dev/null; then _log "claude already installed"; return 0; fi
  _log "installing Claude Code..."
  curl -fsSL https://claude.ai/install.sh | bash >&2 || { _log "install script failed"; return 1; }
  _ensure_path
  check_claude >/dev/null
}

# ============================================================================
# STEP 2: onboarding flag (skip the first-run login screen)
# ============================================================================
check_onboarding() {
  if [ -f "$CLAUDE_JSON" ] && grep -q '"hasCompletedOnboarding"[[:space:]]*:[[:space:]]*true' "$CLAUDE_JSON" 2>/dev/null; then
    _status onboarding DONE "onboarding flag set"
    return 0
  fi
  _status onboarding TODO "onboarding flag missing"
  return 1
}

do_onboarding() {
  if check_onboarding >/dev/null; then return 0; fi
  _have python3 || { _log "python3 is required"; return 1; }
  # Merge into the existing file; never replace other settings in it.
  python3 - "$CLAUDE_JSON" <<'PY' >&2 || return 1
import json, os, sys
p = sys.argv[1]
d = {}
if os.path.exists(p) and os.path.getsize(p) > 0:
    with open(p) as f:
        d = json.load(f)          # invalid JSON: stop rather than overwrite
d["hasCompletedOnboarding"] = True
tmp = p + ".tmp"
with open(tmp, "w") as f:
    json.dump(d, f, indent=2)
os.replace(tmp, p)
PY
  check_onboarding >/dev/null
}

# ============================================================================
# STEP 3: prerequisites claude-kiro needs (checked only, nothing installed)
# ============================================================================
check_prereq() {
  local miss="" t
  for t in python3 curl flock sha256sum tar; do _have "$t" || miss="$miss $t"; done
  if [ -z "$miss" ]; then
    _status prereq DONE "python3, curl, flock, sha256sum, tar available"
    return 0
  fi
  _status prereq ERROR "missing:$miss — ask IT to add them to the session image"
  return 1
}

do_prereq() { check_prereq >/dev/null; }

# ============================================================================
# STEP 4: claude-kiro command installed and same as the shared copy
# ============================================================================
check_claude_kiro() {
  if [ ! -f "$SHARED_CLAUDE_KIRO" ]; then
    _status claude_kiro ERROR "shared copy not found: $SHARED_CLAUDE_KIRO"
    return 1
  fi
  if [ ! -x "$CLAUDE_KIRO" ]; then
    _status claude_kiro TODO "claude-kiro not installed in $LOCAL_BIN"
    return 1
  fi
  # sha256sum is one of the checked prerequisites; cmp is not always installed.
  if [ "$(sha256sum < "$SHARED_CLAUDE_KIRO")" = "$(sha256sum < "$CLAUDE_KIRO")" ]; then
    _status claude_kiro DONE "claude-kiro installed and up to date"
    return 0
  fi
  _status claude_kiro WARN "your claude-kiro is older than (or edited apart from) the shared version — install replaces it"
  return 1
}

do_claude_kiro() {
  [ -f "$SHARED_CLAUDE_KIRO" ] || { _log "shared copy not found: $SHARED_CLAUDE_KIRO"; return 1; }
  mkdir -p "$LOCAL_BIN"
  # write a new file and rename it over the old one: a claude-kiro that is
  # running right now keeps reading its own (old) file
  install -m 755 "$SHARED_CLAUDE_KIRO" "$CLAUDE_KIRO.new" || return 1
  mv -f "$CLAUDE_KIRO.new" "$CLAUDE_KIRO" || return 1
  _ensure_path
  _log "installed $CLAUDE_KIRO"
  check_claude_kiro >/dev/null
}

_ensure_path() {
  if ! grep -q '.local/bin' "$HOME/.bashrc" 2>/dev/null; then
    printf '\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "$HOME/.bashrc"
    _log "added ~/.local/bin to PATH in ~/.bashrc (new terminals pick it up)"
  fi
  case ":$PATH:" in *":$LOCAL_BIN:"*) ;; *) export PATH="$LOCAL_BIN:$PATH" ;; esac
}

# ============================================================================
# STEP 5: kiro.rs proxy program installed (WARN when a newer release exists)
# ============================================================================
check_kiro_rs() {
  local cur latest
  cur="$(_kiro_version)"
  if [ -z "$cur" ]; then
    _status kiro_rs TODO "kiro.rs not installed"
    return 1
  fi
  latest="$(_kiro_latest)"
  if [ -n "$latest" ] && [ "$latest" != "$cur" ] &&
     [ "$(printf '%s\n%s\n' "$cur" "$latest" | sort -V | tail -n 1)" = "$latest" ]; then
    _status kiro_rs WARN "kiro.rs $cur installed; $latest is available — install upgrades it"
    return 1
  fi
  _status kiro_rs DONE "kiro.rs $cur${latest:+ (latest)}"
  return 0
}

do_kiro_rs() {
  [ -x "$CLAUDE_KIRO" ] || { _log "claude-kiro not installed — run the claude_kiro step first"; return 1; }
  "$CLAUDE_KIRO" update >&2 || return 1
  check_kiro_rs >/dev/null
}

# ============================================================================
# STEP 6: Kiro API key found (~/.bashrc, ~/.Renviron or the environment)
# ============================================================================
check_api_key() {
  local st used where msg extra
  st="$(_key_status)"
  used="$(printf '%s\n' "$st" | sed -n 's/^KEY|used|//p')"
  case "$used" in
    bashrc)   where="~/.bashrc" ;;
    renviron) where="~/.Renviron" ;;
    env)      where="the environment" ;;
  esac
  if [ -z "$used" ]; then
    msg="no Kiro API key found"
    printf '%s\n' "$st" | grep -q '^KEY|unreadable|bashrc' &&
      msg="$msg (~/.bashrc sets KIRO_API_KEY from another value, which cannot be read here)"
    _status api_key TODO "$msg"
    return 1
  fi
  extra="$(printf '%s\n' "$st" | sed -n 's/^KEY|other|\([a-z]*\)|different$/\1/p' |
           sed 's/^bashrc$/~\/.bashrc/; s/^renviron$/~\/.Renviron/; s/^env$/the environment/' | paste -sd, -)"
  if [ -n "$extra" ]; then
    _status api_key WARN "using the key from $where; a different key in $extra is not used"
    return 0
  fi
  _status api_key DONE "using the key from $where"
  return 0
}

# Reads the key from stdin (first line) and stores it as the
# `export KIRO_API_KEY='...'` line of ~/.bashrc: an existing KIRO_API_KEY line
# is replaced in place, else one is added at the end. Every other line, the
# file's mode and a symlinked ~/.bashrc are kept. claude-kiro reads the line
# straight from the file; new terminals also hand it to kiro-cli. Other places
# (~/.Renviron) are left alone — that is the user's call.
do_api_key() {
  local key
  IFS= read -r key || true
  key="$(printf '%s' "$key" | tr -d '[:space:]"'"'"'')"
  if [ -z "$key" ]; then
    _log "no key given (pass it on stdin)"
    return 1
  fi
  # the value goes into a shell file: letters, digits, _ and - only
  case "$key" in
    *[!A-Za-z0-9_-]*) _log "that does not look like a Kiro API key (letters, digits, _ and - only); nothing saved"; return 1 ;;
  esac
  _have python3 || { _log "python3 is required"; return 1; }
  KIRO_NEW_KEY="$key" python3 - "$HOME/.bashrc" <<'PY' || return 1
import os, re, stat, sys
path = os.path.realpath(sys.argv[1])           # write through a symlinked ~/.bashrc
line = "export KIRO_API_KEY='%s'" % os.environ["KIRO_NEW_KEY"]
pat = re.compile(r"\s*(?:export\s+)?KIRO_API_KEY=")
lines, mode = [], 0o600            # a new file holding a key: only the user reads it
if os.path.exists(path):
    mode = stat.S_IMODE(os.stat(path).st_mode)
    with open(path, errors="surrogateescape") as f:
        lines = f.read().splitlines()
hits = [i for i, l in enumerate(lines) if pat.match(l)]
if hits:
    for i in hits:
        lines[i] = line
else:
    lines += ["", "# Kiro API key (read by claude-kiro; new terminals pass it to kiro-cli)", line]
tmp = path + ".claude-kiro.tmp"
fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
with os.fdopen(fd, "w", errors="surrogateescape") as f:
    f.write("\n".join(lines) + "\n")
os.chmod(tmp, mode)
os.replace(tmp, path)
PY
  _log "saved the key to ~/.bashrc (export KIRO_API_KEY=...); claude-kiro uses it now, kiro-cli in newly opened terminals"
  rm -f "$SMOKE_FILE"      # a new key needs a new end-to-end test
  check_api_key >/dev/null
}

# ============================================================================
# STEP 7: end-to-end test — claude-kiro gets a non-empty reply
# ============================================================================
# Not run by check_all: it costs a request and ~30s. check_smoke only reports
# the last recorded result, and asks for a re-run after kiro.rs changed.
check_smoke() {
  local when ver cur
  if [ -r "$SMOKE_FILE" ]; then
    read -r when ver < "$SMOKE_FILE" || true
    cur="$(_kiro_version)"
    if [ -n "$ver" ] && [ "$ver" = "$cur" ]; then
      _status smoke DONE "test reply received $when (kiro.rs $ver)"
      return 0
    fi
    _status smoke TODO "kiro.rs changed since the last test — run the test again"
    return 1
  fi
  _status smoke TODO "not tested yet"
  return 1
}

do_smoke() {
  [ -x "$CLAUDE_KIRO" ] || { _log "claude-kiro not installed"; return 1; }
  _key_present || { _log "KIRO_API_KEY not set"; return 1; }
  local dir out
  dir="$(mktemp -d)"
  _log "asking Claude through claude-kiro for a one-word reply (up to 2 minutes)..."
  out="$(cd "$dir" && CLAUDE_KIRO_NO_UPDATE_CHECK=1 timeout 120 "$CLAUDE_KIRO" -p "Reply with exactly one word: OK" 2>&1 < /dev/null)"
  rm -rf "$dir"
  printf '%s\n' "$out" | tail -n 5 >&2
  if printf '%s\n' "$out" | grep -qiE '^[[:space:]]*OK[.!]?[[:space:]]*$'; then
    mkdir -p "$STATE_DIR"
    printf '%s %s\n' "$(date '+%Y-%m-%d_%H:%M')" "$(_kiro_version)" > "$SMOKE_FILE"
    check_smoke >/dev/null
    return 0
  fi
  _log "no usable reply — see the lines above and ${KIRO_HOME}/hosts/$(hostname -s 2>/dev/null || hostname)/kiro-rs.log"
  return 1
}

# ============================================================================
# MODEL SETTINGS (not a setup step; used by the Settings dialog / CLI)
# ============================================================================
# The model choice lives in claude-kiro's overlay, $KIRO_HOME/claude-settings.json
# (only claude-kiro reads it). Only the *_MODEL entries are changed here.
OVERLAY="$KIRO_HOME/claude-settings.json"

# Claude models offered when kiro-cli is not installed, as id|credit multiplier.
# Checked against `kiro-cli chat --list-models` on 2026-11-17.
BUILTIN_MODELS="claude-opus-5.5|2.0
claude-sonnet-5.5|1.3
claude-sonnet-5|1.3
claude-opus-4.8|2.2
claude-opus-4.7|2.2
claude-opus-4.6|2.2
claude-sonnet-4.6|1.3
claude-opus-4.5|2.2
claude-sonnet-4.5|1.3
claude-haiku-4.5|0.4"

_kiro_cli() {
  if _have kiro-cli; then command -v kiro-cli
  elif [ -x "$LOCAL_BIN/kiro-cli" ]; then printf '%s' "$LOCAL_BIN/kiro-cli"
  fi
}

# Remembered per user in $KIRO_HOME/models-cache.json (mode 600), kept until
# the user refreshes: the model list as read with kiro-cli (the built-in list
# is never cached, so a newer installer's list always shows) and the latest
# test result of each model.
MODELS_CACHE="$KIRO_HOME/models-cache.json"

# _cache get-list | put-list ($MODEL_LINES) | tests | put-test ID STATE INFO
_cache() {
  python3 - "$MODELS_CACHE" "$@" <<'PY'
import json, os, sys, time
path, cmd, args = sys.argv[1], sys.argv[2], sys.argv[3:]
try:
    d = json.load(open(path))
except Exception:
    d = {}
def save():
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(d, f, indent=2)
    os.replace(tmp, path)
if cmd == "get-list":
    l = d.get("list")
    if l and l.get("models"):
        print("SOURCE|%s|%s|cached" % (l.get("source", ""), l.get("read_at", "")))
        for m in l["models"]:
            print("MODEL|%s|%s|%s" % (m["id"], m.get("credits", ""), m.get("desc", "")))
elif cmd == "put-list":
    models = []
    for line in os.environ.get("MODEL_LINES", "").splitlines():
        f = line.split("|")
        if f[0] == "MODEL" and len(f) >= 4:
            models.append({"id": f[1], "credits": f[2], "desc": f[3]})
    if models:
        d["list"] = {"source": "kiro-cli", "read_at": time.strftime("%Y-%m-%d"), "models": models}
        save()
elif cmd == "tests":
    for mid, t in sorted(d.get("tests", {}).items()):
        print("TESTED|%s|%s|%s|%s" % (mid, t.get("state", ""), t.get("at", ""), t.get("info", "")))
elif cmd == "put-test":
    mid, state, info = (args + ["", "", ""])[:3]
    d.setdefault("tests", {})[mid] = {"state": state, "info": info,
                                      "at": time.strftime("%Y-%m-%d %H:%M")}
    save()
PY
}

_builtin_models() {
  echo "SOURCE|builtin||"
  printf '%s\n' "$BUILTIN_MODELS" | while IFS='|' read -r id rate; do
    printf 'MODEL|%s|%s|\n' "$id" "$rate"
  done
}

# Lines: SOURCE|<kiro-cli|builtin>|<read date>|<cached|fresh>, then
# MODEL|<id>|<credits>|<description> for the Claude models.
# models_list [--refresh]: the remembered list unless --refresh; otherwise ask
# kiro-cli (only when installed; claude-kiro --with-key hands it the key, as
# without one it would wait for a browser login, hence the timeout and the
# closed stdin) and remember the answer; else the built-in list.
models_list() {
  local cli out fresh
  if [ "${1:-}" != "--refresh" ]; then
    out="$(_cache get-list)"
    if [ -n "$out" ]; then printf '%s\n' "$out"; return 0; fi
  fi
  cli="$(_kiro_cli)"
  if [ -n "$cli" ] && _key_present; then
    out="$(timeout 30 bash "$SHARED_CLAUDE_KIRO" --with-key "$cli" chat --list-models --format json 2>/dev/null < /dev/null)"
    fresh="$(printf '%s' "$out" | python3 -c '
import json, sys
models = [m for m in json.load(sys.stdin).get("models", [])
          if str(m.get("model_id", "")).startswith("claude-")]
for m in models:
    print("MODEL|%s|%s|%s" % (m["model_id"], m.get("rate_multiplier", ""),
                              str(m.get("description", "")).replace("|", "/")))
' 2>/dev/null)"
    if [ -n "$fresh" ]; then
      MODEL_LINES="$fresh" _cache put-list
      echo "SOURCE|kiro-cli|$(date +%F)|fresh"
      printf '%s\n' "$fresh"
      return 0
    fi
  fi
  _builtin_models
}

models_defaults() { bash "$SHARED_CLAUDE_KIRO" --default-models; }
models_tests() { _cache tests; }

# Lines: CURRENT|<role>|<model id> for main, opus, sonnet, haiku; nothing
# when the overlay does not exist yet (claude-kiro writes it on first run).
models_current() {
  [ -r "$OVERLAY" ] || return 1
  python3 - "$OVERLAY" <<'PY'
import json, sys
env = json.load(open(sys.argv[1])).get("env", {})
for role, key in (("main", "ANTHROPIC_MODEL"), ("opus", "ANTHROPIC_DEFAULT_OPUS_MODEL"),
                  ("sonnet", "ANTHROPIC_DEFAULT_SONNET_MODEL"), ("haiku", "ANTHROPIC_DEFAULT_HAIKU_MODEL")):
    print("CURRENT|%s|%s" % (role, env.get(key, "")))
PY
}

# models_set MAIN OPUS SONNET HAIKU — haiku is also the small/fast model.
models_set() {
  local m
  [ $# -eq 4 ] || { _log "usage: models_set MAIN OPUS SONNET HAIKU"; return 1; }
  for m in "$@"; do
    case "$m" in
      claude-[a-z0-9.-]*) ;;
      *) _log "not a Claude model id: $m"; return 1 ;;
    esac
  done
  [ -f "$OVERLAY" ] || { _log "$OVERLAY not found — run the end-to-end test (or claude-kiro) once first"; return 1; }
  python3 - "$OVERLAY" "$@" <<'PY' || return 1
import json, os, sys
p, main, opus, sonnet, haiku = sys.argv[1:6]
d = json.load(open(p))
env = d.setdefault("env", {})
env.update({"ANTHROPIC_MODEL": main, "ANTHROPIC_DEFAULT_OPUS_MODEL": opus,
            "ANTHROPIC_DEFAULT_SONNET_MODEL": sonnet, "ANTHROPIC_DEFAULT_HAIKU_MODEL": haiku,
            "ANTHROPIC_SMALL_FAST_MODEL": haiku})
tmp = p + ".tmp"
fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w") as f:
    json.dump(d, f, indent=2)
os.replace(tmp, p)
PY
  _log "saved models (main=$1 opus=$2 sonnet=$3 haiku=$4); new claude-kiro sessions use them"
}

# model_test ID — one tiny request through the proxy (`claude-kiro --probe`,
# a second or two); prints TEST|<id>|OK|<ms> or TEST|<id>|FAIL|<reason> and
# remembers the result.
model_test() {
  local id="$1" out line state info
  case "$id" in claude-[a-z0-9.-]*) ;; *) _log "not a Claude model id: $id"; return 1 ;; esac
  [ -x "$CLAUDE_KIRO" ] || { _log "claude-kiro not installed"; return 1; }
  out="$(CLAUDE_KIRO_NO_UPDATE_CHECK=1 "$CLAUDE_KIRO" --probe "$id" 2>&1 < /dev/null)"
  line="$(printf '%s\n' "$out" | grep '^PROBE|' | tail -n 1)"
  if [ -z "$line" ]; then
    printf '%s\n' "$out" | tail -n 3 >&2
    line="PROBE|$id|FAIL|claude-kiro gave no result"
  fi
  state="$(printf '%s' "$line" | cut -d'|' -f3)"
  info="$(printf '%s' "$line" | cut -d'|' -f4-)"
  _cache put-test "$id" "$state" "$info"
  echo "TEST|$id|$state|$info"
  [ "$state" = OK ]
}

# models_test_all — test every model of the current list, one after another;
# prints TESTING|<id> before each and TEST|... after it.
models_test_all() {
  local id rc=0
  for id in $(models_list | sed -n 's/^MODEL|\([^|]*\)|.*/\1/p'); do
    echo "TESTING|$id"
    model_test "$id" || rc=1
  done
  return "$rc"
}

# Everything the Settings dialog shows, with STAGE|<n>|<text> lines as it
# goes (n of 3) so the dialog can show progress:
#   CURRENT|role|id  DEFAULT|role|id  SOURCE|...  MODEL|...  TESTED|...
# settings_data [--refresh]
settings_data() {
  echo "STAGE|1|Reading your current settings"
  models_current
  models_defaults
  if [ "${1:-}" = "--refresh" ] || [ -z "$(_cache get-list)" ]; then
    if [ -n "$(_kiro_cli)" ]; then
      echo "STAGE|2|Reading the model list from your Kiro account (kiro-cli)"
    else
      echo "STAGE|2|kiro-cli is not installed — using the built-in model list"
    fi
  else
    echo "STAGE|2|Using the remembered model list"
  fi
  models_list "${1:-}"
  echo "STAGE|3|Loading earlier test results"
  models_tests
  echo "STAGE|4|Done"
}

# ============================================================================
# ORCHESTRATION
# ============================================================================
ALL_STEPS="claude onboarding prereq claude_kiro kiro_rs api_key smoke"
INSTALL_STEPS="claude onboarding prereq claude_kiro kiro_rs"

check_all() {
  local s
  for s in $ALL_STEPS; do "check_$s"; done
}

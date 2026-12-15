#!/usr/bin/env bash
# Keep inst/claude-kiro/setup-claude-kiro in step with the team's installer.
#
#   export CLAUDE_KIRO_SOURCE=<team checkout>/Rspace/setup-claude-kiro
#   bash tools/sync-claude-kiro.sh check   # exit 1 and list files if the team copy changed
#   bash tools/sync-claude-kiro.sh sync    # copy the team folder in and rewrite SOURCE.json
#
# The team folder is not readable by every user, so the package ships this copy;
# tests/testthat/test-claude-kiro-copy.R fails while the two differ. Its location is
# internal and is not written in this repository: set CLAUDE_KIRO_SOURCE.
set -euo pipefail

source_dir=${CLAUDE_KIRO_SOURCE:-}
if [[ -z $source_dir ]]; then
  echo "CLAUDE_KIRO_SOURCE is not set. Point it at the team's setup-claude-kiro folder, e.g." >&2
  echo "  CLAUDE_KIRO_SOURCE=<team checkout>/Rspace/setup-claude-kiro bash tools/sync-claude-kiro.sh ${1:-check}" >&2
  exit 2
fi
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
dest_root=$repo_root/inst/claude-kiro
dest=$dest_root/setup-claude-kiro

[[ -d $source_dir ]] || { echo "team folder not reachable: $source_dir" >&2; exit 2; }

# Team-internal documents (they name internal hosts) are not shipped in the
# public package; the installer does not read them.
excluded='^(QUICKSTART_zh\.md)$'
hashes() { (cd "$1" && find . -type f -printf '%P\n' | grep -vE "$excluded" | LC_ALL=C sort | while read -r f; do printf '%s  %s\n' "$(sha256sum "$f" | cut -d' ' -f1)" "$f"; done); }

case "${1:-check}" in
  check)
    if [[ -d $dest ]] && diff <(hashes "$source_dir") <(hashes "$dest") > /dev/null; then
      echo "claude-kiro copy is up to date"
      exit 0
    fi
    echo "claude-kiro copy differs from $source_dir:"
    if [[ -d $dest ]]; then diff <(hashes "$source_dir") <(hashes "$dest") | grep -E '^[<>]' | sed 's/^</  team: /; s/^>/  copy: /'; fi
    echo "run: bash tools/sync-claude-kiro.sh sync"
    exit 1
    ;;
  sync)
    git_root=$(git -C "$source_dir" rev-parse --show-toplevel)
    commit=$(git -C "$git_root" log -1 --format=%H -- "$source_dir")
    dirty=false
    [[ -z $(git -C "$git_root" status --porcelain -- "$source_dir") ]] || dirty=true
    # sha256 of every earlier committed bin/claude-kiro: the addin calls a user's
    # copy "outdated" only when it is one of these, never when it is unknown
    # (edited by hand, or newer than this package).
    rel=${source_dir#"$git_root"/}/bin/claude-kiro
    history=$(git -C "$git_root" log --follow --format=%H -- "$rel" | while read -r c; do
      git -C "$git_root" show "$c:$(git -C "$git_root" log -1 --follow --name-only --format= "$c" -- "$rel" | head -1)" 2>/dev/null | sha256sum | cut -d' ' -f1
    done | sort -u)
    tmp=$(mktemp -d "$dest_root.tmp.XXXXXX")
    cp -a "$source_dir" "$tmp/setup-claude-kiro"
    (cd "$tmp/setup-claude-kiro" && find . -type f -printf '%P\n' | grep -E "$excluded" | while read -r f; do rm -f -- "$f"; done)
    python3 - "$tmp/setup-claude-kiro" "$(basename "$git_root")/${source_dir#"$git_root"/}" "$commit" "$dirty" "$history" > "$tmp/SOURCE.json" <<'PY'
import hashlib, json, os, sys
root, source, commit, dirty, history = sys.argv[1:6]
files = {}
for d, _, names in os.walk(root):
    for n in names:
        p = os.path.join(d, n)
        files[os.path.relpath(p, root)] = hashlib.sha256(open(p, "rb").read()).hexdigest()
current = files.get("bin/claude-kiro")
previous = sorted(h for h in history.split() if h and h != current)
print(json.dumps({"source": source, "commit": commit, "dirty": dirty == "true",
                  "files": dict(sorted(files.items())),
                  "previous_launchers": previous}, indent=2))
PY
    rm -rf "$dest_root.old"
    [[ -d $dest_root ]] && mv "$dest_root" "$dest_root.old"
    mv "$tmp" "$dest_root"
    rm -rf "$dest_root.old"
    echo "synced from $source_dir (commit ${commit:0:12}$([[ $dirty == true ]] && echo ', with uncommitted changes'))"
    git -C "$repo_root" status --short -- inst/claude-kiro
    ;;
  *) echo "usage: $0 check | sync" >&2; exit 1 ;;
esac

#!/bin/bash
# prep-src.sh <run-dir> <sha>: export the commit (never the working tree) with the sibling trees
# that gates reach as ../<name>, and build the private library: every dependency is a link into
# the home library (read only), the package under test is a real install. Exit 0 on success.
set -u
RUN=$1; SHA=$2
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"
POD_TMP=${POD_TMP:-/tmp/relcheck-src-$$}
mkdir -p "$POD_TMP" "$RUN/logs" "$RUN/src/shinyAssistantUI" "$RUN/lib"
git -C "$REPO" archive "$SHA" | tar -x -C "$RUN/src/shinyAssistantUI" || { echo "git archive failed"; exit 1; }
for s in $SIBLINGS; do [ -d "$SIBLINGS_DIR/$s" ] && ln -s "$SIBLINGS_DIR/$s" "$RUN/src/$s"; done
ln -s "$NODE_MODULES" "$RUN/src/shinyAssistantUI/node_modules" || exit 1
[ -n "$HOME_LIB" ] && [ -d "$HOME_LIB" ] || { echo "dependency library not found: $HOME_LIB"; exit 1; }
for p in "$HOME_LIB"/*; do
  b=$(basename "$p")
  case "$b" in shinyAssistantUI|00LOCK*) continue;; esac
  ln -s "$p" "$RUN/lib/$b"
done
: > "$RUN/empty.Renviron"
# Chrome on a busy pod can take longer than chromote's 10 s default to open its debugging port.
echo 'options(chromote.timeout = 30)' > "$RUN/relcheck.Rprofile"
( cd "$RUN/src/shinyAssistantUI" && \
  isolated_env "$POD_TMP/install" "$POD_TMP/x" timeout 1800 R CMD INSTALL --no-multiarch --with-keep.source \
    --library="$RUN/lib" . ) > "$RUN/logs/install.log" 2>&1 || { echo "R CMD INSTALL failed (logs/install.log)"; exit 1; }
[ -d "$RUN/lib/shinyAssistantUI" ] && [ ! -L "$RUN/lib/shinyAssistantUI" ] || { echo "package missing from private library"; exit 1; }
echo "SRC_OK $(grep '^Version' "$RUN/src/shinyAssistantUI/DESCRIPTION")"

#!/bin/bash
# job-gates.sh <run-dir> <tag> <lane-file>...: pod job that runs several lanes side by side.
# Waits for job A's READY (the exported source and the library), then one run-lane.sh per lane.
set -u
RUN=$1; TAG=$2; shift 2
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"
export POD_TMP=/tmp/relcheck-$TAG-$$
mkdir -p "$POD_TMP"
wait_for "$RUN/state/READY" 2400 || { echo "READY never came"; exit 3; }
[ -e "$RUN/state/PREP_FAILED" ] && { echo "prep failed"; exit 3; }
cd "$RUN" || exit 2
preflight "$TAG" || { echo "preflight failed (state/preflight-$TAG.txt)"; exit 4; }
pids=()
for lane in "$@"; do
  id=$(basename "$lane" .txt); id=${id#lane-}
  POD_TMP="$POD_TMP/$id" bash "$RELCHECK_DIR/run-lane.sh" "$RUN" "$lane" "$RUN/gates/$TAG/$id" &
  pids+=($!)
done
wait "${pids[@]}"
echo "$TAG done" > "$RUN/state/GATES_$TAG.done"

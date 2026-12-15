#!/bin/bash
# run-lane.sh <run-dir> <lane-file> <out-dir>: run the gates listed in <lane-file> one after another,
# each in a clean environment (temporary HOME and storage, the run's library), from the exported source.
set -u
RUN=$1; LANE=$2; OUT=$3
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"
POD_TMP=${POD_TMP:-/tmp/relcheck-lane-$$}
mkdir -p "$OUT"
cd "$RUN/src/shinyAssistantUI" || { echo "no exported source" >> "$OUT/RESULTS.txt"; exit 2; }
while read -r g; do
  [ -n "$g" ] || continue
  # The HOME path names itself a gate HOME: gates that create large synthetic data refuse any
  # HOME without "gate-home" in it (verify_main_loop_nonblocking.R).
  h="$POD_TMP/gate-home/${g%.R}"
  start=$(date +%s)
  isolated_env "$h" "$RUN/shots/${g%.R}" timeout -k 30 900 Rscript "tests/verify/$g" > "$OUT/$g.log" 2>&1
  rc=$?
  printf '%s\trc=%s\tsecs=%s\n' "$g" "$rc" "$(( $(date +%s) - start ))" >> "$OUT/RESULTS.txt"
done < "$LANE"
echo LANE_DONE >> "$OUT/RESULTS.txt"

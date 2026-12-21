#!/bin/bash
# release-check.sh <git-ref> [options]   — one-command release check for shinyAssistantUI.
#
#   --quick              unit tests + the smoke gates (smoke-gates.txt); no R CMD check (~15 min)
#   --changed            intermediate check: unit tests + the core gates (smoke-gates.txt) + the gates
#                        gate-map.tsv lists for the files changed since --base; no R CMD check. Falls
#                        back to the full check when a changed file is unmapped or maps to ALL.
#                        Not a substitute for the full check of a release candidate.
#   --base <ref>         base for --changed (default: the newest PASSed full check in the runs
#                        directory whose commit is an ancestor of <git-ref>, else origin/dev)
#   --gates "a.R b.R"    run only these gates (implies the quick layout; for trials)
#   --baseline <run-dir> list gates that pass there and fail here
#   --build-check        also rebuild the JS bundle and compare it with the committed one
#   --gate-pods <n>      gate pod jobs in a full run (default 4, or $RELCHECK_GATE_PODS); quick and
#                        --gates runs use 1, --changed sizes itself up to this number
#   --lanes <n>          gate lanes per pod (default 2; a large pod has 4 CPUs)
#   --single-job         everything in one pod job (slow; for trials when pods are busy)
#   --profile <name>     Workbench profile (default large)
#   --allow-renviron     also run gates that read the main checkout's .Renviron (real credentials);
#                        without it they are listed as skip-reads-renviron
#
# Gates are spread over the lanes by the median time of the last 3 full runs (plan-gates.R).
# All heavy work runs in Workbench pods: job A (export, install, unit tests, R CMD check), the gate
# pods (they start the gates once job A signals READY) and one short wave of reruns that starts
# as soon as the gate pods end (it does not wait for R CMD check). A full run uses 1 + 4 pods
# at once, then up to 4 for the reruns. The run directory
# $RELCHECK_RUNS_DIR (default ~/pwb_runs)/relcheck-<sha>-<UTC> holds the source export, the private library, logs, the pwb job
# files (PWB_RUN_DIR) and summary.md. Nothing is written to the repository, the home library or
# a shared library. Run it detached:  setsid nohup bash tools/release-check/release-check.sh dev > /dev/null 2>&1 &
# Paths come from the environment (see common.sh); the Workbench part goes through $PWB_RUN.
set -u
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

REF=${1:?usage: release-check.sh <git-ref> [--quick | --changed [--base ref]] [--gates "a.R b.R"] [--baseline dir] [--build-check] [--gate-pods n] [--lanes n] [--single-job]}
shift
MODE=full; GATES=""; BASELINE=""; BUILD_CHECK=0; PER_JOB=2; SINGLE=0; PROFILE=large; ALLOW_RENVIRON=0
CHANGED=0; BASE=""; GATE_PODS=${RELCHECK_GATE_PODS:-4}; PODS_SET=0
while [ $# -gt 0 ]; do
  case "$1" in
    --quick) MODE=quick;;
    --changed) CHANGED=1;;
    --base) BASE=$2; shift;;
    --gate-pods) GATE_PODS=$2; PODS_SET=1; shift;;
    --gates) GATES=$2; MODE=quick; shift;;
    --baseline) BASELINE=$2; shift;;
    --build-check) BUILD_CHECK=1;;
    --lanes) PER_JOB=$2; shift;;
    --single-job) SINGLE=1;;
    --profile) PROFILE=$2; shift;;
    --allow-renviron) ALLOW_RENVIRON=1;;
    *) echo "unknown option $1"; exit 2;;
  esac
  shift
done

# JS tests and the bundle build need Node 24; stop before any pod job when it is missing.
check_node || exit 2
SHA=$(git -C "$REPO" rev-parse --verify "$REF^{commit}") || { echo "unknown ref $REF"; exit 2; }
SHORT=${SHA:0:7}
RUN=$RUNS_DIR/relcheck-$SHORT-$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p "$RUN/state" "$RUN/logs" "$RUN/plan" "$RUN/pwb" "$RUN/gates" "$RUN/shots" || exit 2
[ -n "$HOME_LIB" ] && [ -d "$HOME_LIB" ] || { echo "dependency library not found (set RELCHECK_DEP_LIB)"; exit 2; }
[ -d "$NODE_MODULES" ] || { echo "node_modules not found at $NODE_MODULES (set RELCHECK_NODE_MODULES)"; exit 2; }
save_config "$RUN/state/config.sh"
[ -x "$PWB_RUN" ] || [ -f "$PWB_RUN" ] || { echo "no Workbench job runner at $PWB_RUN (set PWB_RUN)"; exit 2; }
case "$GATE_PODS$PER_JOB" in ''|*[!0-9]*) echo "--gate-pods and --lanes take a number"; exit 2;; esac
[ "$GATE_PODS" -ge 1 ] && [ "$PER_JOB" -ge 1 ] || { echo "--gate-pods and --lanes must be >= 1"; exit 2; }
[ "$ALLOW_RENVIRON" = 1 ] && : > "$RUN/state/allow-renviron"
cp "$RELCHECK_DIR/gates-manifest.tsv" "$RUN/gates-manifest.tsv"
if [ -n "$GATES" ]; then printf '%s\n' $GATES > "$RUN/smoke-gates.txt"; else cp "$RELCHECK_DIR/smoke-gates.txt" "$RUN/smoke-gates.txt"; fi

# Gate times for the lane plan: gates-results.tsv of the 3 newest full runs that got a verdict.
mkdir -p "$RUN/plan/timings"
n_t=0
for d in $(ls -dt "$RUNS_DIR"/relcheck-*/ 2>/dev/null); do
  d=${d%/}
  [ "$d" = "$RUN" ] && continue
  [ "$(cat "$d/state/mode" 2>/dev/null)" = full ] && [ -s "$d/gates-results.tsv" ] && [ ! -e "$d/state/PREP_FAILED" ] || continue
  n_t=$((n_t + 1)); cp "$d/gates-results.tsv" "$RUN/plan/timings/$n_t-$(basename "$d").tsv"
  [ "$n_t" -ge 3 ] && break
done

# --changed: pick the gates locally (git only), before any pod job.
if [ "$CHANGED" = 1 ] && [ -z "$GATES" ]; then
  if [ -z "$BASE" ]; then
    for d in $(ls -dt "$RUNS_DIR"/relcheck-*/ 2>/dev/null); do
      d=${d%/}
      [ "$(cat "$d/state/mode" 2>/dev/null)" = full ] && [ "$(cat "$d/state/overall" 2>/dev/null)" = PASS ] || continue
      b=$(cat "$d/state/sha" 2>/dev/null)
      [ -n "$b" ] && git -C "$REPO" merge-base --is-ancestor "$b" "$SHA" 2>/dev/null && { BASE=$b; BASE_FROM=$(basename "$d"); break; }
    done
    [ -n "$BASE" ] || { BASE=origin/dev; BASE_FROM="origin/dev (no PASSed full check is an ancestor)"; }
  else
    BASE_FROM="--base $BASE"
  fi
  BASE_SHA=$(git -C "$REPO" rev-parse --verify "$BASE^{commit}") || { echo "unknown base $BASE"; exit 2; }
  {
    echo "base: $BASE_SHA ($BASE_FROM)"
    env -u RSTUDIO -u RS_RPOSTBACK_PATH -u RSTUDIOAPI_IPC_REQUESTS_FILE -u RSTUDIOAPI_IPC_RESPONSE_FILE \
      -u RSTUDIOAPI_IPC_SHARED_SECRET -u RSTUDIO_SESSION_STREAM -u RSTUDIO_WORKBENCH_JOB \
      -u RS_SERVER_ADDRESS -u RS_SESSION_RPC_COOKIE -u PWB_SESSION_RUNTIME_DIR \
      timeout 300 Rscript --vanilla "$RELCHECK_DIR/select-gates.R" "$REPO" "$BASE_SHA" "$SHA" \
        "$RELCHECK_DIR/gate-map.tsv" "$RELCHECK_DIR/smoke-gates.txt" "$RUN/plan/changed-gates.txt" 2>&1
  } > "$RUN/state/changed.txt"
  [ -s "$RUN/plan/changed-gates.txt" ] || { echo "gate selection failed ($RUN/state/changed.txt)"; exit 2; }
  if [ "$(cat "$RUN/plan/changed-gates.txt")" = ALL ]; then
    MODE=full; echo "--changed: a changed file needs the full check (state/changed.txt)"
  else
    MODE=quick; cp "$RUN/plan/changed-gates.txt" "$RUN/smoke-gates.txt"
  fi
  tail -1 "$RUN/state/changed.txt"
fi
echo "$SHA" > "$RUN/state/sha"
if [ "$CHANGED" = 1 ] && [ "$MODE" = quick ]; then echo changed > "$RUN/state/mode"; else echo "$MODE" > "$RUN/state/mode"; fi
echo "run: $RUN"

user_snapshot() {
  local root=${SHINYASSISTANTUI_HOME:-$HOME/.shinyassistantui}
  for d in logs/jobs diagnostics; do
    [ -d "$root/$d" ] || continue
    find "$root/$d" -maxdepth 1 -type f -printf "$d/%P\t%s\n"
  done | LC_ALL=C sort
}
user_snapshot > "$RUN/state/user-before.txt"
printf 'job\tstart_utc\tend_utc\tminutes\texit\n' > "$RUN/state/timing.tsv"

# pwb <name> <command>: one pod job, blocking; job files go to $RUN/pwb, not ~/pwb_runs.
pwb() {
  local name=$1 cmd=$2 s e rc
  s=$(date -u +%s)
  PWB_RUN_DIR="$RUN/pwb" PWB_PENDING_MAX=0 PWB_PASS_ENV='^RELCHECK_NOTHING$' \
    timeout 14400 bash "$PWB_RUN" "$name" "$RUN" "$cmd" "$PROFILE" > "$RUN/logs/pwb-$name.out" 2>&1
  rc=$?; e=$(date -u +%s)
  printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$(date -u -d @$s +%H:%M)" "$(date -u -d @$e +%H:%M)" "$(( (e - s) / 60 ))" "$rc" >> "$RUN/state/timing.tsv"
}

J="rc$SHORT"
t0=$(date +%s)
# Gate pods: full runs use $GATE_PODS; quick and --gates use 1 (unless --gate-pods is given);
# --changed uses one pod per ~12 minutes of lane time (90 s a gate on average), at most $GATE_PODS.
if [ "$MODE" = full ]; then JOBS=$GATE_PODS
elif [ "$CHANGED" = 1 ] && [ -z "$GATES" ]; then
  n=$(grep -c . "$RUN/smoke-gates.txt")
  JOBS=$(( (n * 90 + PER_JOB * 750 - 1) / (PER_JOB * 750) ))
  [ "$JOBS" -lt 1 ] && JOBS=1; [ "$JOBS" -gt "$GATE_PODS" ] && JOBS=$GATE_PODS
elif [ "$PODS_SET" = 1 ]; then JOBS=$GATE_PODS
else JOBS=1; fi
echo "$JOBS" > "$RUN/state/gate-pods"
GATE_TAGS=""
if [ "$SINGLE" = 1 ]; then
  # Plan for one gate job so the lane files exist; job-gates.sh waits for READY inside the same pod.
  lanes=""; for l in $(seq 1 "$PER_JOB"); do lanes="$lanes $RUN/plan/lane-g1-$l.txt"; done
  pwb "$J-all" "bash $RELCHECK_DIR/job-prep.sh $RUN $SHA $MODE $BUILD_CHECK 1 $PER_JOB & bash $RELCHECK_DIR/job-gates.sh $RUN g1$lanes; wait"
  GATE_TAGS="g1"
else
  pwb "$J-a" "bash $RELCHECK_DIR/job-prep.sh $RUN $SHA $MODE $BUILD_CHECK $JOBS $PER_JOB" &
  pid_a=$!
  pids=()
  for j in $(seq 1 "$JOBS"); do
    lanes=""; for l in $(seq 1 "$PER_JOB"); do lanes="$lanes $RUN/plan/lane-g$j-$l.txt"; done
    pwb "$J-g$j" "bash $RELCHECK_DIR/job-gates.sh $RUN g$j$lanes" &
    pids+=($!); GATE_TAGS="$GATE_TAGS g$j"
  done
  # Only the gate pods: the reruns below start while job A may still run R CMD check.
  wait "${pids[@]}"
fi

# One parallel wave of reruns for every gate that failed or never reported (skips excluded).
if [ ! -e "$RUN/state/PREP_FAILED" ]; then
  cat "$RUN"/plan/lane-*.txt 2>/dev/null | LC_ALL=C sort > "$RUN/plan/planned.txt"
  find "$RUN/gates" -name RESULTS.txt -print0 | xargs -0 -r cat | awk -F'\t' '/\trc=/ && $2 == "rc=0" {print $1}' \
    | LC_ALL=C sort -u > "$RUN/plan/passed.txt"
  LC_ALL=C comm -23 "$RUN/plan/planned.txt" "$RUN/plan/passed.txt" > "$RUN/plan/rerun-all.txt"
  n=$(grep -c . "$RUN/plan/rerun-all.txt")
  if [ "$n" -gt 0 ]; then
    k=$JOBS; [ "$k" -lt 3 ] && k=3; [ "$SINGLE" = 1 ] && k=1; [ "$n" -lt "$k" ] && k=$n
    awk -v k="$k" -v d="$RUN/plan" '{ print > (d "/rerun-" ((NR - 1) % k + 1) ".txt") }' "$RUN/plan/rerun-all.txt"
    pids=()
    for r in $(seq 1 "$k"); do
      pwb "$J-r$r" "bash $RELCHECK_DIR/job-gates.sh $RUN rerun-$r $RUN/plan/rerun-$r.txt" &
      pids+=($!)
    done
    wait "${pids[@]}"
  fi
fi

[ -n "${pid_a:-}" ] && wait "$pid_a"
user_snapshot > "$RUN/state/user-after.txt"
diff "$RUN/state/user-before.txt" "$RUN/state/user-after.txt" | grep -E '^[<>]' > "$RUN/state/user-diff.txt"
printf 'total\t-\t-\t%s\t-\n' "$(( ($(date +%s) - t0) / 60 ))" >> "$RUN/state/timing.tsv"
# Local R: drop the RStudio IPC variables so nothing reaches the user's IDE (the pod jobs above
# need the Workbench variables, so they are not cleared for the whole script).
env -u RSTUDIO -u RS_RPOSTBACK_PATH -u RSTUDIOAPI_IPC_REQUESTS_FILE -u RSTUDIOAPI_IPC_RESPONSE_FILE \
  -u RSTUDIOAPI_IPC_SHARED_SECRET -u RSTUDIO_SESSION_STREAM -u RSTUDIO_WORKBENCH_JOB \
  -u RS_SESSION_RPC_COOKIE -u PWB_SESSION_RUNTIME_DIR \
  Rscript --vanilla "$RELCHECK_DIR/summarize.R" "$RUN" "$BASELINE" > "$RUN/logs/summarize.log" 2>&1
echo "summary: $RUN/summary.md"
# Exit status (summarize.R writes state/overall): 0 all passed, 1 a test, check or gate failed,
# 3 only infrastructure problems (Chrome could not start), 4 no verdict.
overall=$(cat "$RUN/state/overall" 2>/dev/null)
echo "overall: ${overall:-unknown}"
case "$overall" in PASS) exit 0;; FAIL) exit 1;; INFRA) exit 3;; *) exit 4;; esac

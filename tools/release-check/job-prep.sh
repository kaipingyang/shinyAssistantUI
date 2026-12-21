#!/bin/bash
# job-prep.sh <run-dir> <sha> <full|quick> <build-check 0|1> <gate-jobs> <lanes-per-job>
# Pod job A. Exports the commit, builds the private library, plans the gate lanes and signals READY;
# then runs the unit tests (and, in full mode, R CMD build + check) in parallel.
set -u
RUN=$1; SHA=$2; MODE=$3; BUILD_CHECK=$4; JOBS=$5; PER_JOB=$6
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"
POD_TMP=/tmp/relcheck-prep-$$
mkdir -p "$POD_TMP" "$RUN/logs" "$RUN/state"
fail() { echo "$1" > "$RUN/state/PREP_FAILED"; echo "PREP FAILED: $1"; exit 1; }
t0=$(date +%s)

# 1. Exported source (never the working tree), with the sibling trees gates reach as ../<name>.
mkdir -p "$RUN/src/shinyAssistantUI"
git -C "$REPO" archive "$SHA" | tar -x -C "$RUN/src/shinyAssistantUI" || fail "git archive"
for s in $SIBLINGS; do [ -d "$SIBLINGS_DIR/$s" ] && ln -s "$SIBLINGS_DIR/$s" "$RUN/src/$s"; done
ln -s "$NODE_MODULES" "$RUN/src/shinyAssistantUI/node_modules" || fail "node_modules link"

# 2. Private library: every dependency is a link into the home library (read only), the package
#    under test is a real install. The home library itself is never written.
mkdir -p "$RUN/lib"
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
    --library="$RUN/lib" . ) > "$RUN/logs/install.log" 2>&1 || fail "R CMD INSTALL (logs/install.log)"
[ -d "$RUN/lib/shinyAssistantUI" ] && [ ! -L "$RUN/lib/shinyAssistantUI" ] || fail "package missing from private library"

# 3. Isolation check, then the gate plan.
cd "$RUN" || fail "cd run"
preflight prep || fail "preflight (state/preflight-prep.txt)"
Rscript --vanilla "$RELCHECK_DIR/plan-gates.R" "$RUN/gates-manifest.tsv" "$RUN/src/shinyAssistantUI" \
  "$RUN/plan" "$MODE" "$RUN/smoke-gates.txt" "$JOBS" "$PER_JOB" "$RUN/plan/timings" > "$RUN/logs/plan.log" 2>&1 || fail "plan-gates (logs/plan.log)"
echo "prep_secs=$(( $(date +%s) - t0 ))" > "$RUN/state/READY"

# 4. Unit tests (R and JS) and, in full mode, the package check, side by side.
(
  cd "$RUN/src/shinyAssistantUI"
  isolated_env "$POD_TMP/rtests" "$POD_TMP/x" timeout 3600 Rscript -e '
    options(testthat.progress.max_fails = 10000)
    r <- testthat::test_dir("tests/testthat", package = "shinyAssistantUI", load_package = "installed",
                            reporter = testthat::SummaryReporter$new(show_praise = FALSE), stop_on_failure = FALSE)
    df <- as.data.frame(r)
    cat("\nRTESTS files", length(unique(df$file)), "tests", nrow(df), "failed", sum(df$failed > 0),
        "errors", sum(df$error), "skipped", sum(df$skipped), "\n")
    bad <- df[df$failed > 0 | df$error, c("file", "test")]; if (nrow(bad)) print(bad, row.names = FALSE)'
  echo "RTESTS_EXIT $?"
) > "$RUN/logs/rtests.log" 2>&1 &
p_r=$!
(
  cd "$RUN/src/shinyAssistantUI"
  if check_node; then
    isolated_env "$POD_TMP/jstests" "$POD_TMP/x" timeout 1800 "$NODE" ./node_modules/.bin/vitest run
    echo "JSTESTS_EXIT $?"
  else
    echo "JSTESTS_EXIT 2"
  fi
) > "$RUN/logs/jstests.log" 2>&1 &
p_js=$!
if [ "$MODE" = full ]; then
  (
    mkdir -p "$RUN/check" && cd "$RUN/check"
    isolated_env "$POD_TMP/check" "$POD_TMP/x" env _R_CHECK_CRAN_INCOMING_REMOTE_=false _R_CHECK_FORCE_SUGGESTS_=false NOT_CRAN=false \
      bash -c 'timeout 1200 R CMD build --no-manual "$0" && timeout 3600 R CMD check --as-cran --no-manual shinyAssistantUI_*.tar.gz' \
      "$RUN/src/shinyAssistantUI"
    echo "CHECK_EXIT $?"
  ) > "$RUN/logs/check.log" 2>&1 &
  p_c=$!
fi
wait $p_r $p_js
if [ "$BUILD_CHECK" = 1 ]; then
  (
    cd "$RUN/src/shinyAssistantUI"
    cp inst/www/shinyAssistantUI.js "$POD_TMP/committed.js"; cp inst/www/style.css "$POD_TMP/committed.css"
    isolated_env "$POD_TMP/build" "$POD_TMP/x" timeout 1200 "$NODE" ./node_modules/.bin/vite build > /dev/null 2>&1
    echo "BUILD_EXIT $?"
    cmp -s "$POD_TMP/committed.js" inst/www/shinyAssistantUI.js && cmp -s "$POD_TMP/committed.css" inst/www/style.css \
      && echo "BUILD_CONSISTENT yes" || echo "BUILD_CONSISTENT no"
  ) > "$RUN/logs/build-consistency.log" 2>&1
fi
[ "$MODE" = full ] && wait $p_c
echo "job_a_secs=$(( $(date +%s) - t0 ))" > "$RUN/state/JOB_A_DONE"

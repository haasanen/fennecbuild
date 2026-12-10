#!/bin/bash
# run_p3_stage.sh "<stage names>" <tag>
#
# Runs one Phase-3 slice of build-rest.sh (STAGES filter, see that file).
# All output goes to STDOUT/STDERR and is captured by the console as usual.
# The exit code is the build's, so a real compile error fails the step
# (and the job) exactly like the old single Phase-3 step did.
set -o pipefail
STAGES="$1"
TAG="$2"
export STAGES
WS="$GITHUB_WORKSPACE"
echo "== [$TAG] start $(date -u +%H:%M:%S) UTC stages='$STAGES' df: $(df -h / | tail -1) =="

# Resource sampling (opt-in: P3_RESOURCE_WATCH=1). The APK build is proven
# (run 36367262862), so the 30s per-stage polling is off by default — it
# was the debugging instrument for the memory-starvation failures. The
# on-SIGTERM / on-failure snapshots below stay always-on: they print only
# at the moment something is already wrong, which is exactly when they're
# needed.
WATCH=""
if [ "${P3_RESOURCE_WATCH:-0}" = "1" ]; then
  bash "$(dirname "$0")/resource_watch.sh" 30 &
  WATCH=$!
fi

# If the runner (or anything else) signals us, say so on STDERR (captured by
# the console), then re-raise with default disposition so the exit code stays
# the true one (143 for TERM).
on_signal() {
    local sig="$1"
    echo "== [$TAG] KILLED by SIG${sig} at $(date -u +%H:%M:%S) UTC (stages='$STAGES') — no build error above this line means the job was interrupted, not failed ==" >&2
    # Snapshot the resource state AT the moment of death to the console
    # (local only, no network — the runner is shutting down). The res_watch
    # 30s samples show the trajectory; this is the final frame.
    bash -c '
      echo "== [$TAG] memory at signal: $(free -h | awk "/Mem:/{print \$3\" used, \"\$7\" free\"}") | swap: $(free -h | awk "/Swap:/{print \$3\" used\"}")"
      echo "== [$TAG] top5 RSS at signal: $(ps -eo rss=,comm= | sort -rn | head -5 | awk "{printf \"%s(%dMiB) \", \$2, \$1/1024}")"
    ' 2>/dev/null >&2 || true
    kill "$WATCH" 2>/dev/null || true
    trap - "$sig"
    kill -s "$sig" $$
}
trap 'on_signal TERM' TERM
trap 'on_signal INT'  INT
trap 'on_signal HUP'  HUP

# Output goes straight to the console (STDOUT/STDERR), captured normally.
#
# Transient third-party Maven-metadata 404 guard (opt-in, P3_RETRY_RESOLVE=1).
# Run 48470407331's export tier died (2026-12-10) when Gradle's plugin-marker
# resolution for the 162-era AGP lint plugin (com.android.lint 9.5.1) came
# back 404 from Google maven — the exact same tree resolved that marker from
# Google 22h earlier in run 48238655772 (a different runner region: run 1's
# apt mirror was azure.archive (east), run 2's us-west-2) and the POM serves
# 200 today: a dl.google.com edge with a cached negative answer. Google-maven
# edges converge on their own, so retry the tier ONCE when, and only when,
# the log shows exactly this class ("could not resolve plugin artifact" or
# Gradle's "Could not GET" fetch error, which only Gradle maven emits).
# A genuine compile/test failure never matches, so its cost stays exactly one
# tier; a transient costs one extra short tier instead of one lost day.
ATTEMPT=1
while : ; do
    if [ "$ATTEMPT" = "1" ] && [ "${P3_RETRY_RESOLVE:-0}" = "1" ]; then
        LOGF="${RUNNER_TEMP:-/tmp}/p3-$TAG-resolve.log"
        bash "$(dirname "$0")/build-rest.sh" 2>&1 | tee "$LOGF"
        rc=${PIPESTATUS[0]}
    else
        bash "$(dirname "$0")/build-rest.sh"
        rc=$?
    fi
    if [ "$rc" -ne 0 ] && [ "$ATTEMPT" = "1" ] && [ "${P3_RETRY_RESOLVE:-0}" = "1" ] \
       && grep -qiE "could not resolve plugin artifact|Could not GET " "$LOGF"; then
        echo "== [$TAG] transient gradle maven-resolution failure on attempt 1 (plugin artifact not found / Could not GET) — retrying once after 30s ==" >&2
        sleep 30
        ATTEMPT=2
        continue
    fi
    break
done
kill "$WATCH" 2>/dev/null || true
echo "== [$TAG] rc=$rc $(date -u +%H:%M:%S) UTC df: $(df -h / | tail -1) =="
if [ "$rc" -ne 0 ]; then
    # Surface GitHub's own failure record for this job on the console.
    # Runner-level failures (lost communication / CPU-mem starvation) are
    # recorded in the job's check-run annotations, not the step log — and a
    # run whose runner died can lose the log blob entirely. Print both the
    # annotations and the job's memory state right now, while the runner
    # still has network.
    bash "$(dirname "$0")/ci_annotations.sh" || true
    echo "== [$TAG] final memory state (rc=$rc): =="
    bash -c '
      echo "  mem: $(free -h | awk "/Mem:/{print \$3\" used, \"\$7\" free\"}")"
      echo "  swap: $(free -h | awk "/Swap:/{print \$3\" used / \"\$2\" total\"}")"
      echo "  top5 by RSS: $(ps -eo rss=,comm= | sort -rn | head -5 | awk "{printf \"%s(%dMiB) \", \$2, \$1/1024}")"
    ' 2>/dev/null || true
fi
exit "$rc"

#!/usr/bin/env bash
# Runs a profile-mode perf benchmark on macOS N times (default 1) and, for
# N >= 2, reports run-to-run spread. Gate: scroll frame p90 spread <= 10%.
#
#   tool/perf/run_benchmark.sh          # single pass
#   tool/perf/run_benchmark.sh 3        # three passes + spread gate
#   TARGET=integration_test/real_library_benchmark_test.dart tool/perf/run_benchmark.sh
#   ACTIVATE=1 tool/perf/run_benchmark.sh 3   # app brings itself to the front
#
# Every pass opens the app window (flutter drive cannot run it hidden), so run
# this only when nobody is using the Mac. Keep the window frontmost and
# unoccluded: macOS throttles or stops frames for hidden windows, which shows
# up as run-to-run spread. ACTIVATE=1 forces that but steals focus.
set -euo pipefail
cd "$(dirname "$0")/../.."

# Refuse to pop windows while someone is at the Mac: require 5 min of no
# keyboard/mouse input unless FORCE=1.
idle_s=$(( $(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print $NF; exit}') / 1000000000 ))
if [[ "${FORCE:-0}" != 1 && $idle_s -lt 300 ]]; then
  echo "Mac in use (idle ${idle_s}s < 300s); not launching the app. FORCE=1 to override." >&2
  exit 2
fi

runs="${1:-1}"
target="${TARGET:-integration_test/scroll_benchmark_test.dart}"
export GD_PERF_REV="${GD_PERF_REV:-$(git rev-parse --short HEAD 2>/dev/null || echo unknown)}"
defines=()
[[ "${ACTIVATE:-0}" == 1 ]] && defines+=(--dart-define=GD_PERF_ACTIVATE=1)

files=()
for i in $(seq 1 "$runs"); do
  echo "--- run $i/$runs: $target @ $GD_PERF_REV"
  log="$(mktemp)"
  flutter drive --profile -d macos ${defines[@]+"${defines[@]}"} \
    --driver=test_driver/perf_driver.dart --target="$target" | tee "$log"
  file="$(sed -n 's/^PERF_JSON=//p' "$log" | tail -1)"
  rm -f "$log"
  [[ -n "$file" ]] || { echo "run $i produced no PERF_JSON" >&2; exit 1; }
  files+=("$file")
done

if (( ${#files[@]} >= 2 )); then
  dart run tool/perf/spread.dart "${files[@]}"
fi

#!/usr/bin/env bash
# One batched idle-Mac Phase 3 perf session (opens the app window repeatedly):
#   1. run_benchmark.sh 3                      synthetic scroll/slider/back + spread gate
#   2. three variant passes                    GD_PERF_NO_SHADOW / _NO_FROST / _NO_SHIMMER
#   3. one real-library pass                   integration_test/real_library_benchmark_test.dart
# then writes build/perf/phase3_session_<rev>.json (per pass: report path,
# scroll/slider under_budget_sum_pct, scroll frame p90). Exits 2 without
# launching anything when the Mac is in use (< 5 min idle); no FORCE override.
#
#   tool/perf/run_phase3_session.sh
#   ACTIVATE=1 tool/perf/run_phase3_session.sh   # app brings itself to the front
set -euo pipefail
cd "$(dirname "$0")/../.."

idle_gate() {
  local idle_s
  idle_s=$(( $(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print $NF; exit}') / 1000000000 ))
  if (( idle_s < 300 )); then
    echo "Mac in use (idle ${idle_s}s < 300s); not launching the app." >&2
    exit 2
  fi
}
idle_gate

export GD_PERF_REV="${GD_PERF_REV:-$(git rev-parse --short HEAD 2>/dev/null || echo unknown)}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
: > "$tmp/passes.tsv"   # pass <TAB> report json path

# record <pass> <log>: keep the last PERF_JSON path(s) of a log.
record() {
  local n=0 f
  while IFS= read -r f; do
    n=$((n + 1)); printf '%s\t%s\n' "$1" "$f" >> "$tmp/passes.tsv"
  done < <(sed -n 's/^PERF_JSON=//p' "$2")
  (( n > 0 )) || { echo "pass $1 produced no PERF_JSON" >&2; exit 1; }
}

# 1. Synthetic acceptance run (applies its own idle gate; spread gate is exit 1).
spread_rc=0
# TARGET set here: an exported one would run (and label) another benchmark.
TARGET=integration_test/scroll_benchmark_test.dart tool/perf/run_benchmark.sh 3 2>&1 |
  tee "$tmp/synthetic.log" || spread_rc=$?
[[ -s "$tmp/synthetic.log" ]] && record synthetic "$tmp/synthetic.log"

# flutter drive pass with extra dart-defines.
drive() { # drive <pass> <target> [--dart-define=...]
  local pass=$1 target=$2; shift 2
  idle_gate
  local defines=("$@")
  [[ "${ACTIVATE:-0}" == 1 ]] && defines+=(--dart-define=GD_PERF_ACTIVATE=1)
  echo "--- pass $pass: $target"
  flutter drive --profile -d macos ${defines[@]+"${defines[@]}"} \
    --driver=test_driver/perf_driver.dart --target="$target" 2>&1 | tee "$tmp/$pass.log"
  record "$pass" "$tmp/$pass.log"
}

synthetic=integration_test/scroll_benchmark_test.dart
drive no_shadow  "$synthetic" --dart-define=GD_PERF_NO_SHADOW=true
drive no_frost   "$synthetic" --dart-define=GD_PERF_NO_FROST=true
drive no_shimmer "$synthetic" --dart-define=GD_PERF_NO_SHIMMER=true
drive real_library integration_test/real_library_benchmark_test.dart

out="build/perf/phase3_session_${GD_PERF_REV}.json"
python3 -I - "$tmp/passes.tsv" "$out" "$GD_PERF_REV" "$spread_rc" <<'PY'
import json, sys
tsv, out, rev, spread_rc = sys.argv[1:5]
passes = {}
for line in open(tsv):
    name, path = line.rstrip("\n").split("\t")
    d = json.load(open(path))
    sc = d.get("scenarios", {})
    passes.setdefault(name, []).append({
        "report": path,
        "scroll_under_budget_sum_pct": sc.get("scroll", {}).get("under_budget_sum_pct"),
        "slider_under_budget_sum_pct": sc.get("slider", {}).get("under_budget_sum_pct"),
        "scroll_frame_p90": sc.get("scroll", {}).get("frame", {}).get("p90"),
        "scroll_frame_sum_p90": sc.get("scroll", {}).get("frame_sum", {}).get("p90"),
    })
syn = [r["scroll_under_budget_sum_pct"] or 0 for r in passes.get("synthetic", [])]
summary = {
    "revision": rev,
    "spread_gate_passed": spread_rc == "0",
    "scroll_under_budget_sum_gate_99": bool(syn) and min(syn) >= 99,
    "passes": passes,
}
json.dump(summary, open(out, "w"), indent=2)
print("SUMMARY_JSON=" + out)
PY
echo "Manual step left: Reduce Motion check with the system setting on."
exit "$spread_rc"
